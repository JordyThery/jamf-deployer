import Foundation
import JTKit

/// One Day 0 step with its detected state.
nonisolated struct Day0Step: Identifiable, Sendable {
    enum State: Sendable, Equatable {
        case done(detail: String)
        case pending(detail: String)
        case info(detail: String)
        case skipped
        case unknown(detail: String)
    }

    /// An expired token, renewed on its own instance or location in Jamf
    /// Pro: uploading a new token here would add a second one.
    struct Renewal: Sendable, Equatable {
        var name: String
        /// The instance's or location's page in Jamf Pro, when its address is known.
        var page: URL?
    }

    var id: String
    var title: String
    var state: State
    /// The expired tokens of a token step; empty otherwise.
    var renewals: [Renewal] = []

    /// Uploading a token adds an instance or location (POST), so it's only
    /// offered while the tenant has none; an expired one is renewed in Jamf Pro.
    var offersTokenUpload: Bool { renewals.isEmpty }
}

/// Day 0 setup: the tenant groundwork that lives outside the deployment
/// engine because it carries Apple tokens and secrets that renew yearly
/// (they would otherwise show up as constant drift). All direct API.
@Observable
final class Day0Service {
    private let activityLog: ActivityLog

    init(activityLog: ActivityLog) {
        self.activityLog = activityLog
    }

    private(set) var steps: [Day0Step] = []
    private(set) var jamfProURL: URL?
    private(set) var isDetecting = false

    private func client(for tenant: Tenant) throws -> JamfPlatformClient {
        guard try TenantSecrets(tenantID: tenant.id).platformClientSecret.read() != nil else {
            throw TenantDeployService.DeployError.missingCredentials(usesPassword: tenant.usesPassword)
        }
        return TenantClients.shared.client(for: tenant, activityLog: activityLog)
    }

    // MARK: Detection

    static let adeRenewal = "Renew it on the existing instance in Jamf Pro, under Settings › Global › Automated Device Enrollment: download a new server token from Apple Business or Apple School Manager and upload it there, so the instance keeps its PreStages and devices."
    static let vppRenewal = "Renew it on the existing location in Jamf Pro, under Settings › Global › Volume Purchasing: download a new location token (.vpptoken) from Apple Business or Apple School Manager › Payments and Billing and upload it there, so the location keeps its apps and licenses."

    /// A Jamf Pro ID, which the API sends as a string; a number is accepted too.
    nonisolated struct JamfID: Decodable, Sendable {
        let value: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                value = text
            } else {
                value = String(try container.decode(Int.self))
            }
        }
    }

    /// One instance's or location's token, as Jamf lists it.
    struct Token: Sendable {
        var id: String?
        var name: String
        var expiration: String?

        init(id: String? = nil, name: String, expiration: String?) {
            self.id = id
            self.name = name
            self.expiration = expiration
        }
    }

    /// Jamf Pro's page for an Automated Device Enrollment instance
    /// (`/deviceEnrollmentProgramInstances.html?id=<id>&o=r`).
    static func adePage(jamfProURL: URL?, id: String?) -> URL? {
        guard let base = jamfProURL, let id = plainID(id) else { return nil }
        return base.appending(path: "deviceEnrollmentProgramInstances.html").appending(queryItems: [
            URLQueryItem(name: "id", value: id), URLQueryItem(name: "o", value: "r"),
        ])
    }

    /// Jamf Pro's page for an Apps and Books (volume purchasing) location;
    /// its ID is part of the path
    /// (`/view/settings/global-management/volume-purchasing/locations/<id>`).
    static func vppPage(jamfProURL: URL?, id: String?) -> URL? {
        guard let base = jamfProURL, let id = plainID(id) else { return nil }
        return base.appending(path: "view/settings/global-management/volume-purchasing/locations/\(id)")
    }

    /// The ID when it holds only the digits 0 to 9, so nothing else can
    /// reach the address.
    private static func plainID(_ id: String?) -> String? {
        guard let id, !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    /// The tokens that have expired. Dates are Jamf's `yyyy-MM-dd…`; a
    /// token expires at the end of its day, in UTC.
    static func expired(_ tokens: [Token], now: Date = .now) -> [Token] {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        return tokens.filter { token in
            guard let day = token.expiration.map({ String($0.prefix(10)) }), let date = parser.date(from: day) else { return false }
            return date.addingTimeInterval(86_400) <= now
        }
    }

    /// The state of a step with tokens, from every instance or location:
    /// done when none has expired, to do when one has (each expired one
    /// named), nil when there are none.
    static func tokenState(_ tokens: [Token], renewal: String, now: Date = .now) -> Day0Step.State? {
        guard !tokens.isEmpty else { return nil }
        func day(_ raw: String?) -> String? { raw.map { String($0.prefix(10)) } }
        let expired = expired(tokens, now: now)
        if !expired.isEmpty {
            let names = expired.map { "“\($0.name)” on \(day($0.expiration) ?? "")" }
            let lead = names.count == 1 ? "The token of \(names[0].replacingOccurrences(of: "” on ", with: "” expired on "))."
                : "Tokens expired: \(names.joined(separator: ", "))."
            return .pending(detail: "\(lead) \(renewal)")
        }
        let connected = tokens.map { token in
            "“\(token.name)” connected\(day(token.expiration).map { ", token expires \($0)" } ?? "")"
        }
        return .done(detail: connected.joined(separator: "; ") + ".")
    }

    func detect(tenant: Tenant) async {
        isDetecting = true
        defer { isDetecting = false }
        // Read again for this tenant: a link must never point at another one.
        jamfProURL = nil
        guard let client = try? client(for: tenant) else {
            steps = [Day0Step(
                id: "credentials", title: "Stored credentials",
                state: .pending(detail: JamfAPIError.missingSecret(usesPassword: tenant.usesPassword))
            )]
            return
        }

        var detected: [Day0Step] = []

        func add(_ id: String, _ title: String, _ state: Day0Step.State) {
            if tenant.day0.skippedSteps.contains(id), case .pending = state {
                detected.append(Day0Step(id: id, title: title, state: .skipped))
            } else {
                detected.append(Day0Step(id: id, title: title, state: state))
            }
        }

        // An expired token needs attention even in a step skipped earlier.
        func addTokenStep(_ id: String, _ title: String, _ state: Day0Step.State, renewals: [Day0Step.Renewal]) {
            if case .pending = state {
                detected.append(Day0Step(id: id, title: title, state: state, renewals: renewals))
            } else {
                add(id, title, state)
            }
        }

        // Jamf Pro URL for deep links.
        nonisolated struct ServerURL: Decodable, Sendable { let url: String? }
        if let server = try? await client.getDecoded(ServerURL.self, path: "/pro/v1/jamf-pro-server-url",
                                                     privileges: [.readJSSURL]),
           let raw = server.url, let url = URL(string: raw) {
            jamfProURL = url
        }

        // APNs: no public read endpoint — manually confirmed.
        if let date = tenant.day0.apnsConfirmedDate {
            add("apns", "Apple Push Notification certificate",
                .done(detail: "Confirmed \(date.formatted(date: .abbreviated, time: .omitted)). Renew it yearly with the same Apple Account."))
        } else {
            add("apns", "Apple Push Notification certificate",
                .pending(detail: "Required before any device can enroll. Set it up in Jamf Pro with an organization Apple Account, then mark it done here."))
        }

        // ADE.
        nonisolated struct ADEInstance: Decodable, Sendable {
            let id: JamfID?
            let name: String
            let tokenExpirationDate: String?
        }
        do {
            let instances = try await client.allPages("/pro/v1/device-enrollments", as: ADEInstance.self,
                                                      privileges: [.readDeviceEnrollmentProgramInstances])
            let tokens = instances.map { Token(id: $0.id?.value, name: $0.name, expiration: $0.tokenExpirationDate) }
            if let state = Self.tokenState(tokens, renewal: Self.adeRenewal) {
                let renewals = Self.expired(tokens).map {
                    Day0Step.Renewal(name: $0.name, page: Self.adePage(jamfProURL: jamfProURL, id: $0.id))
                }
                addTokenStep("ade", "Automated Device Enrollment", state, renewals: renewals)
            } else {
                add("ade", "Automated Device Enrollment",
                    .pending(detail: "Connect Apple Business or Apple School Manager so new devices enroll automatically: download the public key, create the MDM server there, upload its token here."))
            }
        } catch {
            add("ade", "Automated Device Enrollment", Self.couldNotCheck(error))
        }

        // VPP.
        nonisolated struct VPPLocation: Decodable, Sendable {
            let id: JamfID?
            let name: String?
            let tokenExpiration: String?
        }
        do {
            let locations = try await client.allPages("/pro/v1/volume-purchasing-locations", as: VPPLocation.self,
                                                      privileges: [.readVolumePurchasingLocations])
            let tokens = locations.map { Token(id: $0.id?.value, name: $0.name ?? "Location", expiration: $0.tokenExpiration) }
            if let state = Self.tokenState(tokens, renewal: Self.vppRenewal) {
                let renewals = Self.expired(tokens).map {
                    Day0Step.Renewal(name: $0.name, page: Self.vppPage(jamfProURL: jamfProURL, id: $0.id))
                }
                addTokenStep("vpp", "Apps and Books", state, renewals: renewals)
            } else {
                add("vpp", "Apps and Books",
                    .pending(detail: "Upload the location token (.vpptoken) from Apple Business or Apple School Manager › Payments and Billing."))
            }
        } catch {
            add("vpp", "Apps and Books", Self.couldNotCheck(error))
        }

        // Self Service branding.
        do {
            let page = try await client.page("/pro/v1/self-service/branding/macos", pageSize: 1,
                                             privileges: [.readSelfServiceBrandingConfiguration], item: { _ in () })
            add("branding", "Self Service branding",
                (page.totalCount ?? page.results.count + page.unreadableCount) > 0
                    ? .done(detail: "Branding is configured.")
                    : .pending(detail: "Give Self Service your organization’s name before users first see it."))
        } catch {
            add("branding", "Self Service branding", Self.couldNotCheck(error))
        }

        // SSO.
        let ssoState: Day0Step.State
        do {
            let (data, status) = try await client.get("/pro/v3/sso", privileges: [.readSSOSettings])
            if let refused = Self.refused(status) {
                ssoState = refused
            } else if status == 200,
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let enabled = (object["ssoEnabled"] as? Bool) ?? (object["enabled"] as? Bool)
                switch enabled {
                case true: ssoState = .done(detail: "Single sign-on is enabled.")
                case false: ssoState = .info(detail: "Not enabled. Optional — configure it in Jamf Pro’s SSO settings when your identity provider is ready.")
                default: ssoState = .info(detail: "Configured state couldn’t be read. Review it in Jamf Pro’s SSO settings.")
                }
            } else {
                ssoState = .unknown(detail: "Couldn’t check (HTTP \(status)).")
            }
        } catch {
            ssoState = Self.couldNotCheck(error)
        }
        add("sso", "Single sign-on", ssoState)

        // Jamf Protect link.
        do {
            let (data, status) = try await client.get(
                "/pro/v1/jamf-protect", privileges: [.readJamfProtectSettings, .readJamfProtectDeployments])
            if let refused = Self.refused(status) {
                add("protect", "Jamf Protect link", refused)
            } else if status == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["registrationId"] != nil {
                add("protect", "Jamf Protect link",
                    .done(detail: "Registered with \(object["protectUrl"] as? String ?? "Jamf Protect")."))
            } else {
                add("protect", "Jamf Protect link",
                    .pending(detail: "Optional. Link Jamf Protect so its deployment and plans sync with Jamf Pro."))
            }
        } catch {
            add("protect", "Jamf Protect link", Self.couldNotCheck(error))
        }

        // Cloud Services Connection (status only).
        do {
            let (_, status) = try await client.get(
                "/pro/v1/app-installers/titles",
                query: [URLQueryItem(name: "page", value: "0"), URLQueryItem(name: "page-size", value: "1")],
                privileges: [] // Platform API only
            )
            add("csc", "Cloud Services Connection",
                Self.refused(status)
                    ?? (status == 200
                        ? .done(detail: "Established — the App Catalog works.")
                        : .pending(detail: "Connect it in Jamf Pro under Settings › Jamf apps; the App Catalog block needs it.")))
        } catch {
            add("csc", "Cloud Services Connection", Self.couldNotCheck(error))
        }

        steps = detected
    }

    /// "Couldn’t check" with the short reason, instead of a bare "Couldn’t check."
    static func couldNotCheck(_ error: Error) -> Day0Step.State {
        .unknown(detail: "Couldn’t check: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
    }

    /// A refused read says nothing about whether the step is set up.
    static func refused(_ status: Int) -> Day0Step.State? {
        guard status == 401 || status == 403 else { return nil }
        return .unknown(detail: "Couldn’t check: the API role can’t read this (HTTP \(status)). Check its privileges in Jamf Pro.")
    }

    // MARK: Actions

    /// The ADE public key the user uploads to Apple Business.
    func downloadADEPublicKey(tenant: Tenant) async throws -> Data {
        let client = try client(for: tenant)
        return try await client.getRaw("/pro/v1/device-enrollments/public-key", accept: "application/x-pem-file",
                                        privileges: [.readDeviceEnrollmentProgramInstances])
    }

    /// Uploads the .p7m server token downloaded from Apple Business.
    func uploadADEToken(tenant: Tenant, tokenFile: Data, name: String) async throws {
        let client = try client(for: tenant)
        _ = try await client.post("/pro/v1/device-enrollments/upload-token", json: [
            "tokenFileName": name,
            "encodedToken": tokenFile.base64EncodedString(),
        ], privileges: [.createDeviceEnrollmentProgramInstances])
    }

    /// Uploads the .vpptoken from Apple Business. The file content
    /// is already the base64 service token.
    func uploadVPPToken(tenant: Tenant, tokenFile: Data, name: String) async throws {
        let client = try client(for: tenant)
        let serviceToken = String(decoding: tokenFile, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await client.post("/pro/v1/volume-purchasing-locations", json: [
            "name": name,
            "serviceToken": serviceToken,
        ], privileges: [.createVolumePurchasingLocations])
    }

    /// Creates a minimal macOS Self Service branding configuration.
    func createBranding(tenant: Tenant, brandingName: String) async throws {
        let client = try client(for: tenant)
        _ = try await client.post("/pro/v1/self-service/branding/macos", json: [
            "applicationName": brandingName,
            "brandingName": brandingName,
            "homeHeading": "Welcome to \(brandingName)",
        ], privileges: [.createSelfServiceBrandingConfiguration])
    }

    /// Links Jamf Pro to a Jamf Protect tenant.
    func registerProtect(tenant: Tenant, protectURL: String, clientID: String, password: String) async throws {
        let client = try client(for: tenant)
        var graphqlURL = protectURL
        if !graphqlURL.hasSuffix("/graphql") {
            graphqlURL = graphqlURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/graphql"
        }
        _ = try await client.post("/pro/v1/jamf-protect/register", json: [
            "protectUrl": graphqlURL,
            "clientId": clientID,
            "password": password,
        ], privileges: [.updateJamfProtectSettings])
    }
}
