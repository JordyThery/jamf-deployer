import SwiftUI
import JTKit
import JamfDeployerCore

/// Picks App Store apps the tenant holds Apps and Books licenses for, for
/// the Mac or the iPad and iPhone App Store block.
struct AppStorePickerView: View {
    enum Platform {
        case mac
        case mobile

        var title: String {
            switch self {
            case .mac: "Mac App Store Apps"
            case .mobile: "iPad and iPhone Apps"
            }
        }

        /// Apps and Books content types listed for this platform.
        func includes(_ contentType: String) -> Bool {
            switch self {
            case .mac: contentType.contains("MAC")
            case .mobile: contentType.contains("IOS")
            }
        }
    }

    @Environment(ActivityLog.self) private var activityLog
    @Environment(\.dismiss) private var dismiss

    let tenant: Tenant
    let platform: Platform
    @Binding var apps: [AppStoreApp]
    @Binding var locationName: String

    nonisolated private struct Location: Decodable, Identifiable, Sendable, Hashable {
        var id: String
        var name: String
    }

    nonisolated private struct Content: Decodable, Identifiable, Sendable {
        var adamId: String
        var name: String
        var contentType: String
        var iconUrl: String?
        var licenseCountTotal: Int?
        var licenseCountInUse: Int?
        var id: String { adamId }
    }

    @State private var locations: [Location] = []
    @State private var content: [Content] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var categories: [ExistingObjectRef] = []
    /// The location listed now. It reaches the block's settings only when
    /// picked, or when an app is added from it, never just by opening.
    @State private var shownLocation = ""
    /// The adam IDs of the listed location's content, once it loaded.
    @State private var loadedContentIDs: Set<String>?

    /// Chosen apps the listed location has no licenses for.
    private var unlicensedIDs: Set<String> {
        guard let loadedContentIDs else { return [] }
        return AppStoreLicenses.unlicensed(apps, contentIDs: loadedContentIDs)
    }

    private var visibleContent: [Content] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return content
            .filter { platform.includes($0.contentType) }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        SheetFrame(
            title: "\(platform.title) — \(tenant.name)",
            systemImage: platform == .mac ? "app.badge" : "ipad.and.iphone",
            isBusy: isLoading
        ) {
            HStack(spacing: 0) {
                contentColumn
                    .frame(width: 350)
                    .frame(maxHeight: .infinity, alignment: .top)
                Divider()
                selectionColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            Text("\(apps.count) app\(apps.count == 1 ? "" : "s") selected")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
        .frame(minWidth: 760, idealWidth: 760, maxWidth: .infinity,
               minHeight: 540, idealHeight: 540, maxHeight: .infinity)
        .task { await loadLocations() }
        .task {
            categories = (try? await ExistingObjectService.categories(tenant: tenant, activityLog: activityLog)) ?? []
        }
    }

    // MARK: Licensed apps

    private var contentColumn: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if locations.count > 1 {
                    Picker("Apps and Books location", selection: Binding(
                        get: { shownLocation },
                        set: { name in
                            // an explicit pick: the block uses this location
                            shownLocation = name
                            locationName = name
                            Task { await loadContent(locationNamed: name) }
                        }
                    )) {
                        ForEach(locations) { location in
                            Text(location.name).tag(location.name)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Filter licensed apps", text: $searchText)
                        .textFieldStyle(.plain)
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(10)

            Divider()

            if let loadError {
                ContentUnavailableView(
                    "Apps and Books Unavailable",
                    systemImage: "exclamationmark.icloud",
                    description: Text(loadError)
                )
                .frame(maxHeight: .infinity)
            } else if !isLoading && visibleContent.isEmpty {
                ContentUnavailableView(
                    "No Licensed Apps",
                    systemImage: "bag",
                    description: Text(locations.isEmpty
                        ? "This tenant has no Apps and Books location. Connect one in Jamf Pro (Settings › Global › Volume purchasing) first."
                        : "Get apps for this location in Apple Business or Apple School Manager, free apps too, and Jamf lists them here after its next sync.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(visibleContent) { item in
                    contentRow(item)
                }
                .listStyle(.inset)
                .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func contentRow(_ item: Content) -> some View {
        let isSelected = apps.contains { $0.adamID == item.adamId }
        HStack(spacing: 8) {
            AsyncImage(url: item.iconUrl.flatMap(URL.init)) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                Image(systemName: "app.dashed")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 28, height: 28)
            // the app's name follows
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                if let total = item.licenseCountTotal {
                    Text("\(item.licenseCountInUse ?? 0) of \(total) licenses in use")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(isSelected ? "Remove" : "Add") {
                if isSelected {
                    apps.removeAll { $0.adamID == item.adamId }
                } else {
                    // adding from the listed location chooses it for the block
                    if locationName != shownLocation { locationName = shownLocation }
                    apps.append(AppStoreApp(adamID: item.adamId, name: item.name))
                }
            }
            .controlSize(.small)
            .accessibilityLabel(isSelected ? "Remove \(item.name)" : "Add \(item.name)")
            .accessibilityIdentifier(isSelected ? "Remove" : "Add")
        }
        .padding(.vertical, 2)
    }

    // MARK: Selection

    private var selectionColumn: some View {
        Group {
            if apps.isEmpty {
                ContentUnavailableView(
                    "No Apps Selected",
                    systemImage: "app.badge.checkmark",
                    description: Text("Add licensed apps on the left, then choose how each one is delivered. Every tenant this block deploys to needs licenses for the same apps.")
                )
            } else {
                List {
                    ForEach($apps) { $app in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(app.name)
                                    .font(.body.weight(.medium))
                                Spacer()
                                Button {
                                    apps.removeAll { $0.adamID == app.adamID }
                                } label: {
                                    Label("Remove", systemImage: "xmark.circle")
                                        .labelStyle(.iconOnly)
                                        .smallIconHitArea()
                                }
                                .accessibilityLabel("Remove \(app.name)")
                                .help("Remove \(app.name)")
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                            if unlicensedIDs.contains(app.adamID) {
                                Label("No licenses in “\(shownLocation)”. Remove it, or pick the location that has them.",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .labelStyle(.tintedIcon(.orange))
                            }
                            Picker("Delivery", selection: $app.deploymentType) {
                                ForEach(AppStoreApp.DeploymentType.allCases, id: \.self) { type in
                                    Text(type.label).tag(type)
                                }
                            }
                            Picker("Category", selection: categoryBinding($app)) {
                                Text("Same as the block").tag("")
                                if let id = app.categoryID, !categories.contains(where: { $0.id == id }) {
                                    Text(app.categoryName ?? id).tag(id)
                                }
                                ForEach(categories, id: \.id) { category in
                                    Text(category.name).tag(category.id)
                                }
                            }
                        }
                        .controlSize(.small)
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func categoryBinding(_ app: Binding<AppStoreApp>) -> Binding<String> {
        Binding(
            get: { app.wrappedValue.categoryID ?? "" },
            set: { id in
                app.wrappedValue.categoryID = id.isEmpty ? nil : id
                app.wrappedValue.categoryName = id.isEmpty ? nil : categories.first { $0.id == id }?.name ?? app.wrappedValue.categoryName
            }
        )
    }

    // MARK: Loading

    private func client() -> JamfPlatformClient? {
        do {
            _ = try TenantSecrets(tenantID: tenant.id).platformClientSecret
                .required(missing: JamfAPIError.missingSecret(usesPassword: tenant.usesPassword))
        } catch {
            loadError = error.localizedDescription
            return nil
        }
        return TenantClients.shared.client(for: tenant, activityLog: activityLog)
    }

    private func loadLocations() async {
        guard let client = client() else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            locations = try await client.allPages("/pro/v1/volume-purchasing-locations", as: Location.self,
                                                  privileges: [.readVolumePurchasingLocations])
            // Shown only: the block's setting changes on an explicit pick.
            let chosen = locations.contains(where: { $0.name == locationName }) ? locationName : (locations.first?.name ?? "")
            shownLocation = chosen
            await loadContent(locationNamed: chosen)
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func loadContent(locationNamed name: String) async {
        loadedContentIDs = nil
        guard let location = locations.first(where: { $0.name == name }), let client = client() else {
            content = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await client.allPages(
                "/pro/v1/volume-purchasing-locations/\(location.id)/content", as: Content.self,
                pageSize: 2000, privileges: [.readVolumePurchasingLocations]
            )
            // a quicker pick may have replaced this one
            guard name == shownLocation else { return }
            content = loaded
            loadedContentIDs = Set(loaded.map(\.adamId))
            loadError = nil
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Which chosen App Store apps an Apps and Books location can't license.
nonisolated enum AppStoreLicenses {
    static func unlicensed(_ apps: [AppStoreApp], contentIDs: Set<String>) -> Set<String> {
        Set(apps.map(\.adamID).filter { !contentIDs.contains($0) })
    }
}
