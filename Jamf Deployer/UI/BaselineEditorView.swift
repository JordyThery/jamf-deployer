import SwiftUI
import JTKit
import JamfDeployerCore

/// The tenant's baseline: pick a preset or individual blocks, fill in each
/// block's settings and scope, then preview.
struct BaselineEditorView: View {
    @Environment(TenantStore.self) private var tenantStore
    @Environment(TenantDeployService.self) private var deployService
    @Environment(AppState.self) private var appState
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.undoManager) private var undoManager

    let tenant: Tenant
    let catalog: LoadedCatalog
    /// Called after something on disk changed (a saved preset), so the
    /// owner reloads the catalog.
    var onCatalogChanged: () -> Void = {}

    @State private var expandedBlockID: String?
    @State private var isSavingPreset = false
    @State private var blockPendingRemoval: BlockMetadata?
    @State private var isCheckingUpdates = false
    @State private var presetPendingApply: Preset?
    /// Preset blocks left out because they cannot deploy through this
    /// tenant's connection.
    @State private var presetSkippedNames: [String] = []
    /// Why the last unchecking was refused, shown until the next change.
    @State private var dependencyNotice: String?
    /// "blockID/key" of the selected blocks' required secret settings that
    /// have a value in the Keychain: read when the selection changes or a
    /// secret is saved, not on every redraw. Nil until read.
    @State private var filledSecrets: Set<String>?

    private var selectionIndex: [String: BlockSelection] {
        Dictionary(uniqueKeysWithValues: tenant.blockSelections.map { ($0.blockID, $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu("Apply a Preset", systemImage: "square.stack.3d.up") {
                    ForEach(catalog.presets) { preset in
                        Button(preset.name) {
                            if tenant.blockSelections.isEmpty { apply(preset) } else { presetPendingApply = preset }
                        }
                            .help(preset.summary)
                    }
                    if !catalog.presets.isEmpty { Divider() }
                    Button("Save Current Baseline as Preset…") { isSavingPreset = true }
                        .disabled(tenant.blockSelections.isEmpty)
                }
                .fixedSize()
                .help("Replaces the current block selection with a preset, or saves this baseline as one")
                .sheet(isPresented: $isSavingPreset) {
                    SavePresetSheet(tenant: tenant, catalog: catalog, onSaved: onCatalogChanged)
                }

                Button("Baseline Updates…", systemImage: "square.and.arrow.down.badge.clock") {
                    isCheckingUpdates = true
                }
                .unavailableInDemoMode(deployService.isDemo)
                .help("Checks the tenant’s catalog sources for newer releases, block by block")
                Spacer()
                Text("\(availableSelectionCount) of \(supportedBlockCount) blocks selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if !presetSkippedNames.isEmpty {
                Label("Left out of the preset: \(presetSkippedNames.joined(separator: ", ")). These blocks need \(otherConnectionName).", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let dependencyNotice {
                Label(dependencyNotice, systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(catalog.blocks) { block in
                blockRow(block)
            }

            // Selections whose block is in no followed catalog (a removed
            // source, a block deleted on disk, or a catalog not added on
            // this Mac) would fail generation — surface them with a way out.
            ForEach(missingSelections, id: \.blockID) { selection in
                HStack(alignment: .firstTextBaseline) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selection.blockID)
                                .font(.callout.monospaced())
                            Text("Selected on this tenant, but not in any catalog this Mac follows. Add the catalog it comes from, or remove it from the baseline.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "questionmark.square.dashed")
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    // A deployed block's configuration is gone with its
                    // catalog, so it can only be released, never deleted.
                    let isDeployed = tenant.deployedBlockVersions[selection.blockID] != nil
                    Button(isDeployed ? "Stop Managing" : "Remove from Baseline", role: isDeployed ? nil : .destructive) {
                        updateBaseline(isDeployed ? "Stop Managing \(selection.blockID)" : "Remove \(selection.blockID) from Baseline") {
                            BaselineRules.droppingMissing(selection.blockID, in: $0)
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel(isDeployed ? "Stop Managing \(selection.blockID)" : "Remove \(selection.blockID) from Baseline")
                    .help(isDeployed
                        ? "Its objects stay in Jamf; the next deploy stops tracking them"
                        : "Removes the selection; nothing was deployed for it")
                }
                .padding(10)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .reportsSheet("baseline", isOpen: isCheckingUpdates || isSavingPreset)
        .sheet(isPresented: $isCheckingUpdates) {
            BaselineUpdateSheet(tenant: tenant)
        }
        // Tenant › Baseline Updates…, dimmed as the button is
        .onChange(of: appState.menuRequest, initial: true) {
            guard appState.take([.baselineUpdates], for: tenant.id) != nil else { return }
            if isEnabled, !deployService.isDemo, !isSavingPreset { isCheckingUpdates = true }
        }
        .task(id: "\(tenant.id)|\(tenant.blockSelections.map(\.blockID).joined(separator: ","))") {
            readFilledSecrets()
        }
        .confirmationDialog(
            "Apply “\(presetPendingApply?.name ?? "")”?",
            isPresented: Binding(
                get: { presetPendingApply != nil },
                set: { if !$0 { presetPendingApply = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Apply Preset") {
                if let preset = presetPendingApply { apply(preset) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The preset replaces the current block selection. Deployed blocks it leaves out stop being managed; their objects stay in Jamf.")
        }
        .confirmationDialog(
            "Remove “\(blockPendingRemoval?.name ?? "")” from the baseline?",
            isPresented: Binding(
                get: { blockPendingRemoval != nil },
                set: { if !$0 { blockPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove from Tenant", role: .destructive) {
                if let block = blockPendingRemoval { confirmRemoval(block, keepInJamf: false) }
            }
            Button("Stop Managing") {
                if let block = blockPendingRemoval { confirmRemoval(block, keepInJamf: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove from Tenant deletes the block’s objects from Jamf on the next deploy; tenant-wide settings keep their current values. Stop Managing leaves everything in Jamf untouched — the app stops tracking it. The preview shows exactly what happens either way.")
        }
    }

    /// The first required setting that has no value yet — the same condition
    /// the generator enforces, caught here before a preview is attempted.
    private func firstMissingRequiredSetting(_ block: BlockMetadata, selection: BlockSelection?) -> BlockSetting? {
        block.settings.first { setting in
            guard setting.required, setting.type != .bool else { return false }
            if setting.type == .secret {
                // not read yet: no warning rather than a flash of one
                guard let filledSecrets else { return false }
                return !filledSecrets.contains("\(block.id)/\(setting.key)")
            }
            let value = selection?.settings[setting.key] ?? setting.default
            return value.isEmpty
        }
    }

    /// Another selected block this one conflicts with — the same check the
    /// generator enforces, surfaced before a preview is attempted.
    private func conflictingSelection(for block: BlockMetadata) -> BlockMetadata? {
        let selected = tenant.blockSelections.compactMap { catalog.block(id: $0.blockID) }
        return WorkspaceGenerator.conflictingPairs(selected).compactMap { pair in
            pair.0.id == block.id ? pair.1 : pair.1.id == block.id ? pair.0 : nil
        }.first
    }

    /// Needed object names no other selected block creates — the same
    /// check the generator enforces, surfaced before a preview is attempted.
    private func unmetDependencies(for block: BlockMetadata) -> [String] {
        block.needs.sorted(by: { $0.key < $1.key }).compactMap { depKey, names in
            let covered = Set(tenant.blockSelections
                .compactMap { catalog.block(id: $0.blockID) }
                .filter { $0.id != block.id }
                .flatMap { $0.provides[depKey] ?? [] })
            let missing = names.filter { !covered.contains($0) }
            guard !missing.isEmpty else { return nil }
            let plurals = [
                "category": "categories", "script": "scripts", "package": "packages",
                "device_group": "device groups", "extension_attribute": "extension attributes",
            ]
            let kind = plurals[depKey] ?? depKey.replacingOccurrences(of: "_", with: " ") + "s"
            return "Needs \(kind) no selected block creates: \(missing.joined(separator: ", ")). Select the block that creates them."
        }
    }

    private func supports(_ blockID: String) -> Bool {
        catalog.supports(blockID: blockID, connection: tenant.connection)
    }

    /// What blocks this tenant cannot deploy need instead.
    private var otherConnectionName: String {
        tenant.isJamfPro ? "a Jamf Platform API connection" : "a Jamf Pro API connection"
    }

    private var supportedBlockCount: Int {
        catalog.blocks.filter { supports($0.id) }.count
    }

    /// Selections that resolve to a catalog block on this Mac.
    private var availableSelectionCount: Int {
        tenant.blockSelections.filter { selection in
            catalog.blocks.contains { $0.id == selection.blockID }
        }.count
    }

    /// Selections whose block is absent from every followed catalog.
    private var missingSelections: [BlockSelection] {
        tenant.blockSelections.filter { selection in
            !catalog.blocks.contains { $0.id == selection.blockID }
        }
    }

    @ViewBuilder
    private func blockRow(_ block: BlockMetadata) -> some View {
        let selection = selectionIndex[block.id]
        let isSelected = selection != nil || block.alwaysOn
        let prerequisitesMissing = block.requires.filter { selectionIndex[$0] == nil && catalog.block(id: $0) != nil }
        let prerequisitesUnavailable = block.requires.filter { catalog.block(id: $0) == nil }
        let isSupported = supports(block.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Toggle(isOn: Binding(
                    get: { isSelected },
                    set: { toggle(block, on: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(block.name)
                                .font(.body.weight(.medium))
                            if block.alwaysOn {
                                StatusBadge("Always on", style: .neutral)
                            }
                            if block.risk == "high" && isSelected {
                                StatusBadge("High impact", style: .warning)
                            }
                        }
                        Text(block.summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(block.alwaysOn || (!isSupported && !isSelected))

                Spacer()

                if isSelected && (block.scope.kind != .none || !block.settings.isEmpty) {
                    Button(expandedBlockID == block.id ? "Hide Settings" : "Show Settings") {
                        expandedBlockID = expandedBlockID == block.id ? nil : block.id
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(expandedBlockID == block.id ? "Hide Settings for \(block.name)" : "Show Settings for \(block.name)")
                    .accessibilityIdentifier(expandedBlockID == block.id ? "Hide Settings" : "Show Settings")
                }
            }

            if !isSupported {
                Label(
                    isSelected
                        ? "Needs \(otherConnectionName), and this tenant is connected through the \(tenant.isJamfPro ? "Jamf Pro API" : "Jamf Platform API"). Remove it from the baseline."
                        : "Needs \(otherConnectionName).",
                    systemImage: isSelected ? "exclamationmark.circle.fill" : "info.circle"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(isSelected ? .orange : .secondary))
                .foregroundStyle(isSelected ? .primary : .secondary)
            }

            if let removal = tenant.pendingRemovals.first(where: { $0.blockID == block.id }) {
                Label(
                    removal.keepInJamf
                        ? "Will stop managing on the next deploy — objects stay in Jamf."
                        : "Will be removed from the tenant on the next deploy.",
                    systemImage: removal.keepInJamf ? "hand.raised" : "trash"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            }

            if isSelected, let missing = prerequisitesMissing.first {
                Label("Also selects \(catalog.block(id: missing)?.name ?? missing) — this block needs it.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isSelected, let missing = prerequisitesUnavailable.first {
                Label(
                    "Needs “\(missing)”, which no catalog on this Mac provides. Add the catalog it comes from, or remove this block.",
                    systemImage: "exclamationmark.circle.fill"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            }

            if isSelected, let selection, let message = scopeProblem(block, selection: selection) {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .labelStyle(.tintedIcon(.orange))
            }

            if isSelected, let missing = firstMissingRequiredSetting(block, selection: selection) {
                Label(
                    "“\(missing.title)” needs a value before this block can deploy — open Settings.",
                    systemImage: "exclamationmark.circle.fill"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            }

            if isSelected, let other = conflictingSelection(for: block) {
                Label(
                    "Can’t be used together with “\(other.name)”: both do the same job in different ways. Deselect one of them.",
                    systemImage: "exclamationmark.circle.fill"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            }

            if isSelected {
                ForEach(unmetDependencies(for: block), id: \.self) { message in
                    Label(message, systemImage: "link.badge.plus")
                        .font(.caption)
                        .labelStyle(.tintedIcon(.orange))
                }
            }

            if isSelected, block.wasCaptured(fromTenantScopeID: tenant.scopeID) {
                Label(
                    "Captured from this tenant — its objects already exist here and deploying would create duplicates. Use Adopt Existing Configuration to manage the originals instead.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            }

            if expandedBlockID == block.id, isSelected {
                BlockSettingsForm(
                    tenant: tenant,
                    block: block,
                    selection: selection ?? defaultSelection(for: block, selectedIDs: selectedIDs),
                    providers: providerChoices(excluding: block.id),
                    onSecretSaved: readFilledSecrets
                )
                .padding(.leading, 22)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(isSelected ? 0.5 : 0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The tenant as the store has it now: a drift check, preflight or team
    /// sync may have changed it since this screen was drawn.
    private var currentTenant: Tenant {
        tenantStore.tenant(id: tenant.id) ?? tenant
    }

    /// Changes the baseline of the stored record, leaving the rest of it as
    /// the store has it.
    private func updateBaseline(_ actionName: String, _ change: (Tenant) -> Tenant?) {
        guard let updated = change(currentTenant) else { return }
        tenantStore.updateBaseline(updated, undoManager: undoManager, actionName: actionName)
    }

    private func readFilledSecrets() {
        let secrets = TenantSecrets(tenantID: tenant.id)
        var filled = Set<String>()
        for selection in tenant.blockSelections {
            guard let block = catalog.block(id: selection.blockID) else { continue }
            for setting in block.settings where setting.type == .secret && setting.required {
                if !(secrets.blockSetting(blockID: block.id, key: setting.key).load() ?? "").isEmpty {
                    filled.insert("\(block.id)/\(setting.key)")
                }
            }
        }
        filledSecrets = filled
    }

    private func toggle(_ block: BlockMetadata, on: Bool) {
        dependencyNotice = nil
        if on {
            guard let updated = BaselineRules.selecting(block, in: currentTenant, catalog: catalog) else { return }
            tenantStore.updateBaseline(updated, undoManager: undoManager, actionName: "Select \(block.name)")
            if let selection = updated.blockSelections.last(where: { $0.blockID == block.id }),
               scopeProblem(block, selection: selection) != nil {
                expandedBlockID = block.id
            }
        } else {
            switch BaselineRules.unselecting(block, in: currentTenant, catalog: catalog) {
            case .refused(let notice):
                dependencyNotice = notice
            case .asksHowToRemove:
                // Deployed blocks get the Remove / Stop managing choice.
                blockPendingRemoval = block
            case .removed(let updated):
                tenantStore.updateBaseline(updated, undoManager: undoManager, actionName: "Unselect \(block.name)")
            }
        }
    }

    private func confirmRemoval(_ block: BlockMetadata, keepInJamf: Bool) {
        updateBaseline(keepInJamf ? "Stop Managing \(block.name)" : "Remove \(block.name)") {
            BaselineRules.removing(block.id, keepInJamf: keepInJamf, in: $0)
        }
    }

    private var selectedIDs: Set<String> {
        Set(tenant.blockSelections.map(\.blockID))
    }

    /// A block's starting selection. Scope and category follow the block's
    /// declared defaults when the block creating them is selected too;
    /// otherwise the user picks (an existing group, no category).
    private func defaultSelection(for block: BlockMetadata, selectedIDs: Set<String>) -> BlockSelection {
        BlockSelection.defaults(for: block, catalog: catalog, selectedIDs: selectedIDs)
    }

    /// Selected blocks that create groups or categories other blocks can use.
    private func providerChoices(excluding blockID: String) -> [BlockSettingsForm.Provider] {
        tenant.blockSelections.compactMap { catalog.block(id: $0.blockID) }
            .filter { $0.id != blockID }
            .compactMap { block in
                let groups = block.provides["device_group"] ?? []
                let categories = block.provides["category"] ?? []
                guard !groups.isEmpty || !categories.isEmpty else { return nil }
                return BlockSettingsForm.Provider(
                    blockID: block.id, blockName: block.name, groups: groups,
                    mobileGroups: block.mobileDeviceGroups, categories: categories)
            }
    }

    /// Why the block's scope or category cannot deploy yet, if so.
    private func scopeProblem(_ block: BlockMetadata, selection: BlockSelection) -> String? {
        if block.scope.kind != .none, selection.existingScope == nil, selection.providedScope == nil {
            return "Choose which group this block applies to — open Settings."
        }
        for (provided, kind) in [(selection.providedScope, "group"), (selection.providedCategory, "category")] {
            guard let provided else { continue }
            if selectionIndex[provided.blockID] == nil {
                let providerName = catalog.block(id: provided.blockID)?.name ?? provided.blockID
                return "Uses the \(kind) “\(provided.name)” from \(providerName), which isn’t selected. Select it, or pick another \(kind) in Settings."
            }
        }
        return nil
    }

    private func apply(_ preset: Preset) {
        let result = BaselineRules.applying(preset, to: currentTenant, catalog: catalog, supports: supports)
        presetSkippedNames = result.skipped
        tenantStore.updateBaseline(result.tenant, undoManager: undoManager, actionName: "Apply Preset")
    }
}

extension TenantStore {
    /// Saves a baseline change with Edit › Undo (⌘Z): Undo takes back only
    /// what this change did to the block selections and pending removals
    /// (`BaselineChange`), leaving the rest of the record as stored: a later
    /// check or preflight, and settings or app lists changed since. Redo
    /// makes the change again. Once the tenant was deployed or handed over
    /// since, Undo and Redo leave it alone: its removals may already have run.
    func updateBaseline(_ updated: Tenant, undoManager: UndoManager?, actionName: String) {
        guard let before = tenant(id: updated.id) else { return update(updated) }
        update(updated)
        let change = BaselineChange(selectionsBefore: before.blockSelections, selectionsAfter: updated.blockSelections,
                                    removalsBefore: before.pendingRemovals, removalsAfter: updated.pendingRemovals)
        registerBaselineUndo(undoManager, tenantID: updated.id, change: change, undoing: true, actionName: actionName)
    }

    /// What a deploy or hand-over changes; Undo only works while it's the same.
    struct DeployMark: Equatable {
        let deployed: [String: String]
        let lastDeploy: Date?
        let handOverPending: Bool
        let mode: Tenant.Mode

        init(_ tenant: Tenant) {
            deployed = tenant.deployedBlockVersions
            lastDeploy = tenant.lastDeploy?.date
            handOverPending = tenant.handOverPending
            mode = tenant.mode
        }
    }

    private func registerBaselineUndo(_ undoManager: UndoManager?, tenantID: UUID, change: BaselineChange,
                                      undoing: Bool, actionName: String) {
        guard let undoManager, let now = tenant(id: tenantID) else { return }
        let mark = DeployMark(now)
        undoManager.registerUndo(withTarget: self) { [weak undoManager] store in
            guard let current = store.tenant(id: tenantID), DeployMark(current) == mark else { return }
            let step = change.remembering(current, undoing: undoing)
            store.update(undoing ? step.undone(current) : step.redone(current))
            store.registerBaselineUndo(undoManager, tenantID: tenantID, change: step, undoing: !undoing,
                                       actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }
}

/// Native controls for one block's settings and scope.
struct BlockSettingsForm: View {
    @Environment(TenantStore.self) private var tenantStore
    @Environment(ActivityLog.self) private var activityLog
    @Environment(\.undoManager) private var undoManager

    let tenant: Tenant
    let block: BlockMetadata
    let selection: BlockSelection
    /// Other selected blocks that create groups or categories.
    var providers: [Provider] = []
    /// Called after a secret setting reached the Keychain.
    var onSecretSaved: () -> Void = {}

    struct Provider: Hashable {
        var blockID: String
        var blockName: String
        var groups: [String]
        /// The subset of `groups` that are mobile device groups.
        var mobileGroups: [String] = []
        var categories: [String]

        /// The groups that can scope a block of the given kind.
        func groups(for kind: BlockScope.Kind) -> [String] {
            kind == .jamfProMobileGroup
                ? groups.filter(mobileGroups.contains)
                : groups.filter { !mobileGroups.contains($0) }
        }
    }

    @State private var isPickingApps = false
    @State private var isPickingStoreApps = false
    @State private var groups: [ExistingObjectService.ComputerGroup]?
    @State private var categories: [ExistingObjectRef]?
    /// Why the tenant's groups, or its categories, couldn't be loaded; each
    /// on its own, so one failing doesn't hide the other.
    @State private var groupsError: String?
    @State private var categoriesError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TerraformTerm("input variables of the block’s module; values in tenant.auto.tfvars")
            if block.scope.kind != .none {
                scopePicker
            }
            if block.acceptsCategory {
                categoryPicker
            }
            if let groupsError {
                Label("Existing groups couldn’t be loaded: \(groupsError)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .labelStyle(.tintedIcon(.orange))
            }
            if let categoriesError {
                Label("Existing categories couldn’t be loaded: \(categoriesError)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .labelStyle(.tintedIcon(.orange))
            }

            let sections = Dictionary(grouping: block.settings, by: \.section)
            ForEach(sections.keys.sorted(), id: \.self) { section in
                VStack(alignment: .leading, spacing: 6) {
                    if sections.count > 1 {
                        Text(section)
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sections[section] ?? []) { setting in
                        settingControl(setting)
                    }
                }
            }
        }
        .controlSize(.small)
        .task(id: tenant.id) { await loadExistingObjects() }
    }

    // MARK: Scope and category

    /// Existing groups are listed by Jamf Pro ID; Platform-scoped blocks
    /// offer groups other selected blocks create.
    private var offersExistingGroups: Bool {
        block.scope.kind == .jamfProGroup || block.scope.kind == .jamfProMobileGroup
    }

    private var isMobileScope: Bool {
        block.scope.kind == .jamfProMobileGroup
    }

    private var existingGroupChoices: [ExistingObjectRef] {
        var choices = (groups ?? [])
            .filter { !block.scope.smartOnly || $0.isSmart }
            .map(\.ref)
        if let current = selection.existingScope, !choices.contains(current) {
            choices.insert(current, at: 0)
        }
        return choices
    }

    private var scopePicker: some View {
        Picker("Scope", selection: scopeBinding) {
            if selection.existingScope == nil, selection.providedScope == nil {
                Text("Choose a group…").tag("")
            }
            ForEach(providers.filter { !$0.groups(for: block.scope.kind).isEmpty }, id: \.blockID) { provider in
                Section("Created by \(provider.blockName)") {
                    ForEach(provider.groups(for: block.scope.kind), id: \.self) { name in
                        Text(name).tag("provided:\(provider.blockID)/\(name)")
                    }
                }
            }
            if let provided = selection.providedScope,
               !providers.contains(where: { $0.blockID == provided.blockID && $0.groups(for: block.scope.kind).contains(provided.name) }) {
                Text("\(provided.name) (block not selected)").tag("provided:\(provided.reference)")
            }
            if offersExistingGroups {
                Section(groups == nil && groupsError == nil ? "In this tenant (loading…)" : "In this tenant") {
                    ForEach(existingGroupChoices, id: \.id) { group in
                        Text(group.name).tag("existing:\(group.id)")
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .help(isMobileScope
            ? "The mobile device group this block applies to: one another selected block creates, or one already in the tenant."
            : block.scope.smartOnly
            ? "The smart group this block applies to: one another selected block creates, or one already in the tenant. App Installers need a smart group."
            : "The group this block applies to: one another selected block creates, or one already in the tenant.")
    }

    private var scopeBinding: Binding<String> {
        Binding(
            get: {
                if let existing = selection.existingScope { return "existing:\(existing.id)" }
                if let provided = selection.providedScope { return "provided:\(provided.reference)" }
                return ""
            },
            set: { tag in
                mutateSelection(undoName: "Change Scope of \(block.name)") { selection in
                    if tag.hasPrefix("existing:") {
                        let id = String(tag.dropFirst("existing:".count))
                        selection.existingScope = existingGroupChoices.first { $0.id == id }
                        selection.providedScope = nil
                    } else if tag.hasPrefix("provided:") {
                        selection.providedScope = ProvidedObject(reference: String(tag.dropFirst("provided:".count)))
                        selection.existingScope = nil
                    }
                }
            }
        )
    }

    private var categoryChoices: [ExistingObjectRef] {
        var choices = [ExistingObjectRef.noCategory] + (categories ?? [])
        if let current = selection.existingCategory, !choices.contains(current) {
            choices.insert(current, at: 1)
        }
        return choices
    }

    private var categoryPicker: some View {
        Picker(block.settings.contains { $0.type == .appPicker } ? "Default category" : "Category", selection: categoryBinding) {
            ForEach(providers.filter { !$0.categories.isEmpty }, id: \.blockID) { provider in
                Section("Created by \(provider.blockName)") {
                    ForEach(provider.categories, id: \.self) { name in
                        Text(name).tag("provided:\(provider.blockID)/\(name)")
                    }
                }
            }
            if let provided = selection.providedCategory,
               !providers.contains(where: { $0.blockID == provided.blockID && $0.categories.contains(provided.name) }) {
                Text("\(provided.name) (block not selected)").tag("provided:\(provided.reference)")
            }
            Section("In this tenant") {
                ForEach(categoryChoices, id: \.id) { category in
                    Text(category.name).tag("existing:\(category.id)")
                }
            }
        }
        .frame(maxWidth: 420)
        .help("The Jamf Pro category this block’s objects are filed under")
    }

    private var categoryBinding: Binding<String> {
        Binding(
            get: {
                if let existing = selection.existingCategory { return "existing:\(existing.id)" }
                if let provided = selection.providedCategory { return "provided:\(provided.reference)" }
                return "existing:\(ExistingObjectRef.noCategory.id)"
            },
            set: { tag in
                mutateSelection(undoName: "Change Category of \(block.name)") { selection in
                    if tag.hasPrefix("existing:") {
                        let id = String(tag.dropFirst("existing:".count))
                        selection.existingCategory = categoryChoices.first { $0.id == id }
                        selection.providedCategory = nil
                    } else if tag.hasPrefix("provided:") {
                        selection.providedCategory = ProvidedObject(reference: String(tag.dropFirst("provided:".count)))
                        selection.existingCategory = nil
                    }
                }
            }
        )
    }

    private func loadExistingObjects() async {
        guard offersExistingGroups || block.acceptsCategory else { return }
        // Each list on its own: a missing permission for one leaves the other usable.
        async let groupsLoaded: Void = loadGroups()
        async let categoriesLoaded: Void = loadCategories()
        _ = await (groupsLoaded, categoriesLoaded)
    }

    private func loadGroups() async {
        guard offersExistingGroups else { return }
        do {
            groups = isMobileScope
                ? try await ExistingObjectService.mobileDeviceGroups(tenant: tenant, activityLog: activityLog)
                : try await ExistingObjectService.computerGroups(tenant: tenant, activityLog: activityLog)
            groupsError = nil
        } catch {
            groupsError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func loadCategories() async {
        guard block.acceptsCategory else { return }
        do {
            categories = try await ExistingObjectService.categories(tenant: tenant, activityLog: activityLog)
            categoriesError = nil
        } catch {
            categoriesError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @ViewBuilder
    private func settingControl(_ setting: BlockSetting) -> some View {
        let binding = settingBinding(setting)
        switch setting.type {
        case .bool:
            Toggle(setting.title, isOn: Binding(
                get: { binding.wrappedValue == "true" },
                set: { binding.wrappedValue = $0 ? "true" : "false" }
            ))
            .help(setting.description)
        case .enumeration:
            Picker(setting.title, selection: binding) {
                ForEach(Array((setting.enumValues ?? []).enumerated()), id: \.element) { index, value in
                    Text(setting.enumLabels?.indices.contains(index) == true ? setting.enumLabels![index] : value)
                        .tag(value)
                }
            }
            .frame(maxWidth: 420)
            .help(setting.description)
        case .secret:
            // Secret settings live in the Keychain only; tenant.json (which
            // syncs through team spaces) never sees the value.
            SecretSettingField(tenantID: tenant.id, blockID: block.id, setting: setting, onSave: onSecretSaved)
                .frame(maxWidth: 360)
                .help(setting.description)
        case .appPicker:
            HStack(spacing: 8) {
                Button("Choose Apps…", systemImage: "app.badge") {
                    isPickingApps = true
                }
                appCount(AppCatalogApp.decodeIfReadable(settingValue: binding.wrappedValue)?.count)
            }
            .reportsSheet("picker-\(block.id)", isOpen: isPickingApps || isPickingStoreApps)
            .sheet(isPresented: $isPickingApps) {
                AppCatalogPickerView(tenant: tenant, apps: Binding(
                    get: { AppCatalogApp.decode(settingValue: binding.wrappedValue) },
                    set: { apps in
                        let stored = binding.wrappedValue
                        if let value = AppListSetting.value(
                            saving: AppCatalogApp.encode(apps), isEmpty: apps.isEmpty,
                            over: AppCatalogApp.decodeIfReadable(settingValue: stored) != nil) {
                            binding.wrappedValue = value
                        }
                    }
                ))
            }
        case .macAppStorePicker, .mobileAppStorePicker:
            HStack(spacing: 8) {
                Button("Choose Apps…", systemImage: setting.type == .macAppStorePicker ? "app.badge" : "ipad.and.iphone") {
                    isPickingStoreApps = true
                }
                appCount(AppStoreApp.decodeIfReadable(settingValue: binding.wrappedValue)?.count)
            }
            .sheet(isPresented: $isPickingStoreApps) {
                AppStorePickerView(
                    tenant: tenant,
                    platform: setting.type == .macAppStorePicker ? .mac : .mobile,
                    apps: Binding(
                        get: { AppStoreApp.decode(settingValue: binding.wrappedValue) },
                        set: { apps in
                            let stored = binding.wrappedValue
                            if let value = AppListSetting.value(
                                saving: AppStoreApp.encode(apps), isEmpty: apps.isEmpty,
                                over: AppStoreApp.decodeIfReadable(settingValue: stored) != nil) {
                                binding.wrappedValue = value
                            }
                        }
                    ),
                    locationName: Binding(
                        get: { selection.settings["vpp_location_name"] ?? "" },
                        set: { name in mutateSelection { $0.settings["vpp_location_name"] = name } }
                    )
                )
            }
        case .number:
            TextField(setting.title, text: binding, prompt: Text(setting.default))
                .frame(maxWidth: 360)
                .help(setting.description)
        case .string, .stringList:
            VStack(alignment: .leading, spacing: 2) {
                TextField(setting.title, text: binding, prompt: setting.required ? Text("Required") : nil)
                    .frame(maxWidth: 420)
                if !setting.description.isEmpty {
                    Text(setting.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// How many apps the block lists; nil when its stored list can't be read.
    @ViewBuilder
    private func appCount(_ count: Int?) -> some View {
        if let count {
            Text(count == 0 ? "No apps selected yet" : "\(count) app\(count == 1 ? "" : "s") selected")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Label(AppListSetting.unreadableText, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .labelStyle(.tintedIcon(.orange))
        }
    }

    private func settingBinding(_ setting: BlockSetting) -> Binding<String> {
        Binding(
            get: { selection.settings[setting.key] ?? setting.default },
            set: { newValue in mutateSelection { $0.settings[setting.key] = newValue } }
        )
    }

    /// `undoName` registers Edit › Undo for pickers; typed settings rely on
    /// the text field's own undo, not one step per keystroke.
    private func mutateSelection(undoName: String? = nil, _ mutate: (inout BlockSelection) -> Void) {
        // the record as stored now, so a finished check or preflight is kept
        var tenantCopy = tenantStore.tenant(id: tenant.id) ?? tenant
        // An always-on block shows a form before any selection exists;
        // its first edit materializes one so nothing typed is lost.
        let index: Int
        if let existing = tenantCopy.blockSelections.firstIndex(where: { $0.blockID == block.id }) {
            index = existing
        } else {
            tenantCopy.blockSelections.append(selection)
            index = tenantCopy.blockSelections.count - 1
        }
        mutate(&tenantCopy.blockSelections[index])
        if let undoName {
            tenantStore.updateBaseline(tenantCopy, undoManager: undoManager, actionName: undoName)
        } else {
            tenantStore.update(tenantCopy)
        }
    }
}

/// A secret setting's field. What's typed stays here until Return, leaving
/// the field, closing the settings or a second's pause: the Keychain gets
/// the value once, not every keystroke, and is read once, not on every redraw.
struct SecretSettingField: View {
    let item: KeychainItem
    let title: String
    var onSave: () -> Void = {}

    @State private var value = ""
    /// What the Keychain holds, as last read or saved.
    @State private var stored: String?
    @State private var hasLoaded = false
    /// The Keychain refused the last save; cleared by the next one that works.
    @State private var saveFailed = false
    @FocusState private var isFocused: Bool

    init(tenantID: UUID, blockID: String, setting: BlockSetting, onSave: @escaping () -> Void = {}) {
        self.init(item: TenantSecrets(tenantID: tenantID).blockSetting(blockID: blockID, key: setting.key),
                  title: setting.title, onSave: onSave)
    }

    init(item: KeychainItem, title: String, onSave: @escaping () -> Void = {}) {
        self.item = item
        self.title = title
        self.onSave = onSave
    }

    var body: some View {
        secureField
        if saveFailed {
            Label("The Keychain refused to save this value. Try again, or check Keychain Access.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .labelStyle(.tintedIcon(.red))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var secureField: some View {
        SecureField(title, text: $value)
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { _, focused in
                if !focused { save() }
            }
            .onAppear {
                guard !hasLoaded else { return }
                stored = item.load()
                value = stored ?? ""
                hasLoaded = true
            }
            .onDisappear(perform: save)
            // and once typing pauses, so a preview started straight from
            // the field still finds the value
            .task(id: value) {
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                save()
            }
    }

    private func save() {
        guard hasLoaded, SecretSettingBuffer.needsSave(typed: value, stored: stored) else { return }
        if item.save(value) {
            stored = value
            saveFailed = false
            onSave()
        } else {
            saveFailed = true
        }
    }
}

/// The adopted configuration's secret settings (values Adopt kept in the
/// Keychain instead of the tenant record). Each Mac keeps its own copy: in
/// Team Mode a teammate enters the value here, into the same Keychain item
/// Adopt uses, before they can preview, check or deploy the tenant.
struct AdoptedSecretSettingsSection: View {
    @Environment(TenantDeployService.self) private var deployService

    let tenant: Tenant

    /// Names with a value on this Mac: read when the list changes or a
    /// value is saved, not on every redraw.
    @State private var filled: Set<String> = []

    private var names: [String] { deployService.adoptedSensitiveVariables(for: tenant) }

    var body: some View {
        if !names.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Adopted secret settings")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Values the adopted objects need, kept in this Mac’s Keychain and never in the tenant record. Another Mac (a teammate’s) enters them here once.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(names, id: \.self) { name in
                    HStack(alignment: .firstTextBaseline) {
                        Text(AdoptedSecretSettings.title(name))
                            .frame(minWidth: 180, alignment: .leading)
                        SecretSettingField(item: TenantSecrets(tenantID: tenant.id).adoptedVariable(name),
                                           title: "Value", onSave: readFilled)
                            .accessibilityLabel("Value of \(AdoptedSecretSettings.title(name))")
                        if filled.contains(name) {
                            Label("Saved on this Mac", systemImage: "checkmark.circle.fill")
                                .symbolRenderingMode(.multicolor)
                                .font(.caption)
                        } else {
                            Label("Needed on this Mac", systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .font(.caption)
                        }
                    }
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            .task(id: names) { readFilled() }
        }
    }

    private func readFilled() {
        let secrets = TenantSecrets(tenantID: tenant.id)
        filled = Set(names.filter { !(secrets.adoptedVariable($0).load() ?? "").isEmpty })
    }
}

/// How the baseline editor names an adopted secret setting.
nonisolated enum AdoptedSecretSettings {
    /// "secret_wifi_office" → "Wifi office".
    static func title(_ name: String) -> String {
        var words = name
        if words.hasPrefix("secret_") { words.removeFirst("secret_".count) }
        let spaced = words.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard let first = spaced.first else { return name }
        return first.uppercased() + spaced.dropFirst()
    }
}

/// An app picker's result over the stored list. An unreadable list shows
/// as empty in the picker; saving that empty list would delete it, so
/// only apps the user actually picks replace it.
nonisolated enum AppListSetting {
    static let unreadableText = "This block’s app list can’t be read. Choose the apps again."

    /// The value to store, or nil to keep the stored one.
    static func value(saving encoded: String, isEmpty: Bool, over storedIsReadable: Bool) -> String? {
        guard storedIsReadable || !isEmpty else { return nil }
        return encoded
    }
}

/// When a buffered secret setting goes to the Keychain.
nonisolated enum SecretSettingBuffer {
    static func needsSave(typed: String, stored: String?) -> Bool {
        typed != (stored ?? "")
    }
}

/// Saves the tenant's baseline as a preset file in a folder catalog source.
struct SavePresetSheet: View {
    let tenant: Tenant
    let catalog: LoadedCatalog
    var onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogSourceStore.self) private var catalogSources
    @State private var name = ""
    @State private var summary = ""
    @State private var destinationID: UUID?
    @State private var errorMessage: String?
    @State private var isConfirmingReplace = false

    private var folderSources: [CatalogSourceStore.CustomSource] {
        catalogSources.customSources.filter { $0.kind == .localFolder }
    }

    private var preset: Preset {
        Preset.capturing(
            name: name.trimmingCharacters(in: .whitespaces),
            summary: summary.trimmingCharacters(in: .whitespaces),
            selections: tenant.blockSelections.map {
                Preset.PresetSelection(
                    blockID: $0.blockID, settings: $0.settings,
                    providedScope: $0.providedScope, providedCategory: $0.providedCategory)
            },
            blocks: catalog.blocks)
    }

    private var destinationURL: URL? {
        guard let source = folderSources.first(where: { $0.id == destinationID }) else { return nil }
        return URL(filePath: source.path).appending(path: "presets/\(preset.id).json")
    }

    var body: some View {
        SheetFrame(title: "Save as Preset", systemImage: "square.stack.3d.up") {
            Form {
                TextField("Name", text: $name, prompt: Text("Office devices"))
                TextField("Summary", text: $summary, prompt: Text("What this baseline is for"), axis: .vertical)
                    .lineLimit(2...4)
                if folderSources.isEmpty {
                    Text("Presets are saved in a folder catalog source. Add one in Building Blocks › Manage Sources › Add Folder…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Save into", selection: $destinationID) {
                        ForEach(folderSources) { source in
                            Text(source.name).tag(Optional(source.id))
                        }
                    }
                }
                Section {
                    Text("\(tenant.blockSelections.count) building block\(tenant.blockSelections.count == 1 ? "" : "s") with their changed settings, and the groups and categories they use from other blocks in the preset. Groups and categories picked from this tenant, and secret settings, aren’t saved.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.tintedIcon(.red))
                }
            }
            .formStyle(.grouped)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                if let url = destinationURL, FileManager.default.fileExists(atPath: url.path) {
                    isConfirmingReplace = true
                } else {
                    save()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || destinationURL == nil)
        }
        .frame(width: 480, height: 400)
        .confirmationDialog(
            "Replace the existing preset “\(name.trimmingCharacters(in: .whitespaces))”?",
            isPresented: $isConfirmingReplace,
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) { save() }
        }
        .onAppear { destinationID = destinationID ?? folderSources.first?.id }
    }

    private func save() {
        guard let url = destinationURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(preset).write(to: url, options: .atomic)
            onSaved()
            dismiss()
        } catch {
            errorMessage = "The preset couldn’t be saved: \(error.localizedDescription)"
        }
    }
}
