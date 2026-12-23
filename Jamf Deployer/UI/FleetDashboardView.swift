import SwiftUI
import JTKit
import JamfDeployerCore

/// The home screen: one table with every tenant and its health at a glance.
struct FleetDashboardView: View {
    @Environment(TenantStore.self) private var tenantStore
    @Environment(TenantDeployService.self) private var deployService
    @Environment(AppState.self) private var appState
    @State private var catalog: LoadedCatalog?
    /// Why the catalog couldn't be loaded: newer block versions can't be shown.
    @State private var catalogError: String?
    @Binding var selection: SidebarSelection?
    @Binding var isConnectingTenant: Bool
    @State private var searchText = ""
    @State private var sortOrder: [KeyPathComparator<Tenant>] = []
    @State private var isRollingOut = false
    @State private var isExporting = false
    @State private var isSyncing = false
    /// Rows chosen with the keyboard or a click; Return opens the tenant.
    @State private var tableSelection = Set<Tenant.ID>()

    private var showsOnlyNeedsAttention: Bool {
        appState.showsOnlyNeedsAttention
    }

    /// Filtered, then sorted by the clicked column; unsorted keeps the
    /// store's order, as before.
    private var rows: [Tenant] {
        let filtered = tenantStore.tenants.filter { tenant in
            if showsOnlyNeedsAttention {
                let needsAttention = tenant.preflight?.allGreen == false
                    || !tenant.outstandingDrift.isEmpty
                    || (tenant.lastDeploy?.failed ?? 0) > 0
                    || deployService.fleetCheckFailure(for: tenant.id) != nil
                    || [tenant.preflight?.adeTokenExpiration, tenant.preflight?.vppTokenExpiration]
                        .contains { daysUntil($0).map { $0 < 30 } ?? false }
                guard needsAttention else { return false }
            }
            guard !searchText.isEmpty else { return true }
            return tenant.name.localizedCaseInsensitiveContains(searchText)
        }
        return sortOrder.isEmpty ? filtered : filtered.sorted(using: sortOrder)
    }

    var body: some View {
        Group {
            if tenantStore.tenants.isEmpty {
                ContentUnavailableView {
                    Label("No Tenants Yet", systemImage: "building.2")
                } description: {
                    Text("Connect your first Jamf tenant to see the whole fleet here.")
                } actions: {
                    Button("Connect a Tenant…") {
                        isConnectingTenant = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Table(rows, selection: $tableSelection, sortOrder: $sortOrder) {
                    TableColumn("Tenant", value: \.name) { tenant in
                        HStack(spacing: 6) {
                            Text(tenant.name)
                                .font(.body.weight(.medium))
                            StatusBadge(
                                tenant.isProduction ? "Production" : "Test",
                                style: tenant.isProduction ? .tinted : .neutral
                            )
                        }
                    }
                    TableColumn("Status") { tenant in
                        if let lock = deployService.lock(for: tenant.id) {
                            Label("Being \(lock.activity) by \(lock.engineer)", systemImage: "lock.fill")
                                .labelStyle(.tintedIcon(.orange))
                                .help(lock.created.map { "Since \($0.formatted(.relative(presentation: .named)))" } ?? "Locked in the team space")
                        } else {
                            statusLabel(for: tenant)
                        }
                    }
                    TableColumn("Jamf Pro", value: \.sortableJamfProVersion) { tenant in
                        Text(tenant.preflight.flatMap(\.jamfProVersion).map(PreflightService.displayVersion) ?? "—")
                            .font(.body.monospaced())
                    }
                    .width(80)
                    TableColumn("Baseline") { tenant in
                        baselineCell(for: tenant)
                    }
                    .width(110)
                    TableColumn("Last Deploy", value: \.sortableLastDeploy) { tenant in
                        if let deploy = tenant.lastDeploy {
                            Text(deploy.date, format: .dateTime.day().month().hour().minute())
                        } else {
                            Text("Never")
                                .foregroundStyle(.secondary)
                        }
                    }
                    TableColumn("ADE Token", value: \.sortableADEExpiry) { tenant in
                        expiryText(tenant.preflight?.adeTokenExpiration)
                    }
                    TableColumn("Apps and Books Token", value: \.sortableVPPExpiry) { tenant in
                        expiryText(tenant.preflight?.vppTokenExpiration)
                    }
                }
                .overlay {
                    if rows.isEmpty {
                        if !searchText.isEmpty {
                            ContentUnavailableView.search(text: searchText)
                        } else if showsOnlyNeedsAttention {
                            ContentUnavailableView {
                                Label("Nothing Needs Attention", systemImage: "checkmark.circle")
                            } description: {
                                Text("No tenant has failed checks, changes made in Jamf or tokens about to expire.")
                            } actions: {
                                Button("Show All Tenants") { appState.showsOnlyNeedsAttention = false }
                            }
                        }
                    }
                }
                .contextMenu(forSelectionType: Tenant.ID.self) { ids in
                    if let id = ids.first {
                        Button("Open Tenant") { selection = .tenant(id) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first {
                        selection = .tenant(id)
                    }
                }
                .searchable(text: $searchText, placement: .toolbar, prompt: "Search tenants")
            }
        }
        .navigationTitle("Dashboard")
        .task {
            do {
                catalog = try deployService.loadCatalog()
                catalogError = nil
            } catch {
                catalog = nil
                catalogError = error.localizedDescription
            }
        }
        .toolbar {
            Toggle(isOn: Bindable(appState).showsOnlyNeedsAttention) {
                Label("Needs Attention", systemImage: "exclamationmark.triangle")
            }
            .help("Show only tenants that need attention")
            Button {
                isConnectingTenant = true
            } label: {
                Label("Connect a Tenant…", systemImage: "plus")
            }
            .help("Add a Jamf tenant to the fleet")
            if deployService.isTeamMode {
                Button {
                    isSyncing = true
                    Task {
                        await deployService.syncTeamState()
                        isSyncing = false
                    }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSyncing)
                .help("Pull the latest tenant records and locks from the team space")
            }
            Button {
                Task { await deployService.checkAllTenants() }
            } label: {
                if let progress = deployService.fleetCheckProgress {
                    Label("Checking \(progress.done)/\(progress.total)…", systemImage: "arrow.clockwise")
                } else {
                    Label("Check All Tenants", systemImage: "arrow.clockwise")
                }
            }
            .disabled(deployService.fleetCheckProgress != nil || !tenantStore.tenants.contains { deployService.isManaged($0) })
            .help("Compare every managed tenant against its record (a few at a time) and flag changes made in Jamf")
            Button {
                isRollingOut = true
            } label: {
                Label("Roll Out…", systemImage: "square.stack.3d.forward.dottedline")
            }
            .disabled(!canRollOut)
            .help("Deploy to several tenants one at a time, test tenants first, previewing each one")
            .unavailableInDemoMode(deployService.isDemo)
            Button {
                isExporting = true
            } label: {
                Label("Export as Terraform…", systemImage: "shippingbox")
            }
            .disabled(!canExport)
            .help("Write tenants as a plain Terraform repository with GitHub workflows, to review or to move them there")
            .unavailableInDemoMode(deployService.isDemo)
        }
        // File › Export as Terraform… and Tenant › Roll Out…: the same
        // checks as the toolbar buttons
        .onChange(of: appState.menuRequest, initial: true) {
            switch appState.take([.exportTerraform, .rollOut]) {
            case .exportTerraform?:
                if canExport, !isRollingOut { isExporting = true }
            case .rollOut?:
                if canRollOut, !isExporting { isRollingOut = true }
            default:
                break
            }
        }
        .onChange(of: deployService.fleetCheckProgress == nil) { _, finished in
            guard finished else { return }
            let changed = tenantStore.tenants.filter { !$0.outstandingDrift.isEmpty }.count
            let failed = tenantStore.tenants.filter { deployService.fleetCheckFailure(for: $0.id) != nil }.count
            var message = changed == 0 ? "Fleet check finished. No changes made in Jamf." : "Fleet check finished. \(changed) tenant\(changed == 1 ? " has" : "s have") changes made in Jamf."
            if failed > 0 { message += " \(failed) check\(failed == 1 ? "" : "s") failed." }
            AccessibilityNotification.Announcement(message).post()
        }
        .reportsSheet("fleet", isOpen: isRollingOut || isExporting)
        .sheet(isPresented: $isRollingOut) {
            RolloutView()
        }
        .sheet(isPresented: $isExporting) {
            RepositoryExportSheet()
        }
    }

    private var canRollOut: Bool {
        !deployService.isDemo && !deployService.isBusy && tenantStore.tenants.filter(deployService.canRollOut).count >= 2
    }

    private var canExport: Bool {
        !deployService.isDemo && !deployService.isBusy && tenantStore.tenants.contains { !$0.isHandedOver }
    }

    @ViewBuilder
    private func statusLabel(for tenant: Tenant) -> some View {
        if tenant.isHandedOver {
            Label("Handed over", systemImage: "archivebox")
                .foregroundStyle(.secondary)
        } else if let failure = deployService.fleetCheckFailure(for: tenant.id) {
            Label("Check failed", systemImage: "xmark.circle.fill")
                .labelStyle(.tintedIcon(.orange))
                .help(failure)
        } else if tenant.lastDeploy == nil {
            if tenant.preflight?.allGreen == false {
                Label("Check preflight", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.tintedIcon(.yellow))
            } else {
                Label("Never deployed", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary)
            }
        } else if !tenant.outstandingDrift.isEmpty {
            Label("\(tenant.outstandingDrift.count) change\(tenant.outstandingDrift.count == 1 ? "" : "s") made in Jamf", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.tintedIcon(.yellow))
        } else if let checked = tenant.lastDriftCheck {
            // "In sync" only with a recent check; otherwise show the age.
            if Date.now.timeIntervalSince(checked) < 24 * 60 * 60 {
                Label("In sync", systemImage: "checkmark.circle.fill")
                    .labelStyle(.tintedIcon(.green))
            } else {
                Label("Last checked \(checked.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        } else {
            Label("Not checked yet", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func baselineCell(for tenant: Tenant) -> some View {
        if tenant.deployedBlockVersions.isEmpty {
            Text(deployService.hasAdoptedConfig(for: tenant) && deployService.isManaged(tenant) ? "Adopted only" : "—").foregroundStyle(.secondary)
        } else {
            let updates = catalog.map { catalog in
                tenant.deployedBlockVersions.filter { id, version in
                    catalog.block(id: id).map { $0.version != version } ?? false
                }.count
            } ?? 0
            HStack(spacing: 5) {
                Text("\(tenant.deployedBlockVersions.count) block\(tenant.deployedBlockVersions.count == 1 ? "" : "s")")
                if updates > 0 {
                    StatusBadge("Update available", style: .warning)
                }
            }
            .help(catalogError.map { "The catalog couldn’t be loaded, so newer block versions aren’t shown: \($0)" }
                ?? (updates > 0
                    ? "\(updates) block\(updates == 1 ? " has" : "s have") a newer version in the catalog — preview the tenant to apply it"
                    : "Deployed blocks match the catalog"))
        }
    }

    @ViewBuilder
    private func expiryText(_ raw: String?) -> some View {
        if let raw, let date = parseExpiry(raw), let days = daysUntil(raw) {
            // Soon or already expired: a warning symbol, not just a color.
            if days < 30 {
                Label {
                    Text(date, format: .dateTime.day().month().year())
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .labelStyle(.tintedIcon(.yellow))
                .help(expiryHelp(days))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(date.formatted(.dateTime.day().month().year())). \(expiryHelp(days))")
            } else {
                Text(date, format: .dateTime.day().month().year())
                    .help(expiryHelp(days))
            }
        } else {
            Text("—")
                .foregroundStyle(.secondary)
                .help("Run a preflight on the tenant to read token expiry")
        }
    }

    private func daysUntil(_ raw: String?) -> Int? {
        guard let raw, let date = parseExpiry(raw) else { return nil }
        return Calendar.current.dateComponents([.day], from: .now, to: date).day
    }

    private func expiryHelp(_ days: Int) -> String {
        let plural = abs(days) == 1 ? "" : "s"
        if days < 0 { return "Expired \(-days) day\(plural) ago — renew it in Jamf Pro" }
        if days < 30 { return "Expires in \(days) day\(plural) — renew it soon" }
        return "Expires in \(days) day\(plural)"
    }

    private func parseExpiry(_ raw: String) -> Date? {
        Tenant.parseExpiry(raw)
    }
}

/// Values the Dashboard's columns sort by; a missing value sorts first.
extension Tenant {
    var sortableJamfProVersion: String {
        preflight.flatMap(\.jamfProVersion).map(PreflightService.displayVersion) ?? ""
    }

    var sortableLastDeploy: Date {
        lastDeploy?.date ?? .distantPast
    }

    var sortableADEExpiry: Date {
        preflight?.adeTokenExpiration.flatMap(Tenant.parseExpiry) ?? .distantPast
    }

    var sortableVPPExpiry: Date {
        preflight?.vppTokenExpiration.flatMap(Tenant.parseExpiry) ?? .distantPast
    }

    static func parseExpiry(_ raw: String) -> Date? {
        if let date = try? Date(raw, strategy: .iso8601) {
            return date
        }
        // Some fields come as plain "YYYY-MM-DD".
        var strategy = Date.ISO8601FormatStyle()
        strategy.timeZone = .current
        return try? Date(raw, strategy: strategy.year().month().day())
    }
}
