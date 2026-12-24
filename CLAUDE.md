# Jamf Deployer: instructions for Claude

At the start of every conversation, run ../JTKit/Scripts/check-versions.sh (or fetch it from GitHub if ../JTKit isn’t there) and mention the result in one line if anything is out of date.

Shared code and the standards for every app: see JTKit's CLAUDE.md and ROADMAP.md (github.com/JordyThery/JTKit, or ../JTKit in the workspace).

## What it is

A macOS app (Apple silicon, macOS 15+) for engineers who set up and look after Jamf tenants. It deploys a baseline built from building blocks, captures or adopts what a tenant already has, checks for changes made in Jamf, rolls changes out across a fleet, and can work as a team through a shared Git repository. Under the hood it drives a bundled OpenTofu with the jamfplatform, jamfprotect and jamfpro providers, plus jamformer for export and discovery.

- User docs: `README.md` and `docs/` (getting-started, building-blocks, permissions, team-mode, graduating). Current limits and what is live-verified: `docs/STATUS.md`. Point to these; don't repeat them here.
- Positioning (decided): the app is an on-ramp to Terraform/OpenTofu, not a replacement. The audience is Jamf admins who haven't adopted infrastructure as code yet. Leaving the app is a feature: no lock-in.

## How to work on it

- App-only work: open `~/Developer/Jamf Deployer/Jamf Deployer.xcodeproj` (uses the published JTKit; its Xcode notes load).
- Anything that changes JTKit: use `~/Developer/Apps.xcworkspace`. Never have the app open in both.
- Build releases from the app's own project.
- After merging into main, push main to origin straight away (keep GitHub in sync).
- After a fresh clone, run `Vendor/fetch.sh` once (pinned, checksum-verified OpenTofu, providers, jamformer, terraform-backend-git). Versions and their pinned SHA-256 checksums change only in that file; a jamformer bump also needs its license checksum and the text in `JamfDeployerCore/Sources/JamfDeployerCore/Licences/`. The HashiCorp Terraform that Capture and Adopt download (never bundled) is pinned separately, in `TerraformManager.pinnedVersion` (`Export/TerraformManager.swift`).

## Architecture

- `Jamf Deployer/API/`: `JamfPlatformClient` is a thin layer over JTKit's Platform client and token provider (Jamf Pro path mapping; `get` hands back an error status, read from JTKit's thrown error, which preflight needs). `TenantClients` shares one client per tenant; the Connect wizard and Test Connection stay one-off. Also `PreflightService`, `Day0Service`, `ExistingObjectService`.
- `Jamf Deployer/Engine/`: `TenantDeployService` (workspace generation, plan/apply, recovery after failed creates, decisions trace), `EngineRunner`/`EngineLocator` (bundled `tofu`), `StateBackendService` (terraform-backend-git for Team Mode), `RepositoryPublisher` (Export as Terraform), `EngineOutputCleaner`.
- `Jamf Deployer/Export/`: `JamformerRunner`; `TerraformManager` downloads HashiCorp Terraform on first use, with consent, for capture and adopt (BUSL, never bundled).
- `Jamf Deployer/Stores/`: the store is a Git repo at `~/Library/Application Support/Jamf Deployer/store` (`tenants/<UUID>/tenant.json`, baselines, history, catalog sources). `GitStoreService` owns commits, the secret check and lock branches. `TenantStore`/`TenantConnection` (JTKit connections adapter), `TenantSecrets` (Keychain), `GitCatalogManager`, `CatalogSourceStore`, `ComponentUpdateChecker` (version comparison from JTKit).
- `Jamf Deployer/UI/`: SwiftUI views, `JamfDeployerTour` (guided tour).
- `JamfDeployerCore/`: local Swift package, UI-free, app-specific (not a JTKit candidate): plan and stream models, catalog models, `WorkspaceGenerator`, `BlockCapture`, `BlockModule`, `DriftModels`, `PreviewModel`, `ErrorTranslation`, `CreateFailureRecovery`, `DeleteOrderRetry`, `SecretScan`, `StandaloneExport`, `PlanRedactor`, third-party license texts.
- `Catalog/`: built-in, configuration-free blocks. Opinionated blocks live in the separate public demo catalog repo (`JordyThery/jamf-deployer-catalog`), which versions independently of the app.
- `Templates/standalone-export/`: the repo, workflows and scripts that Export as Terraform writes. Bundled with the app, so changes ship as an app release.
- `Scripts/`: `embed-engine.sh` (build phase), `release-check.sh`, `catalog-test/` (`purge_prefix.py`, `tenant_guard.py`). `Fixtures/`: real engine, jamformer and API output for tests.

From JTKit (minimum 2.2.0; Claude sets it): `UpdateChecker`, `AboutWindow`, `SettingsWindow` with the Connections tab, `ActivityLog`/`ActivityLogWindow`, `GuidedTour`, `StatusBadge`, `SheetFrame`, `KeychainSecretStore`, `JamfPlatform.Client`, `PermissionCheck`, environments, `JamfRegion`, the token provider, `JamfClassic.errorMessage`, demo mode (`DemoMode`, the demo servers). Extend JTKit instead of adding another copy.
- **Demo mode** (Tenant menu › Demo Mode, key `demoMode`; "Try Demo Mode" in an empty sidebar): `AppWorlds` switches the main window between the real stores and demo mode's (`AppWorld.demo`: its own store in `DemoMode.scratchDirectory`, `TenantDeployService(isDemo: true)`, no Git, no Team Mode). Contoso's tenants and their Jamf objects come from `DemoFleet`; demo tenants (IDs in JTKit's fake range) connect only through `DemoTenants` to JTKit's demo servers, and their Keychain items live in memory (`DemoSecretVault`). Check for Changes reads the demo server (`DemoDrift`); Preview shows `DemoPlan` and stops there. Settings (Connections, Test Connection) stays real; the Team tab is dimmed (also in a sandbox launch and under the live-check switch).
- **Every OpenTofu, jamformer, state backend and git launch goes through `ToolDoorway`** (`Engine/ToolDoorway.swift`): demo mode's refuses everything, the app's refuses everything while demo mode is on and anything pointing at demo mode. Never start one of them with `Process()` directly.

Deliberate exceptions to the JTKit standards: no connection picker, no Connection menu and no "Use This Connection" (the app manages a fleet); its sidebar moves between tenants and its "Tenant" menu stays.

## Rules

- **Naming:** this is a personal project. Never name an employer, and never use "MSP" or "customer" wording anywhere: UI, code, comments, docs, presets, name prefixes. Use "engineer", "admin", "organization", "tenant", "fleet". Prefix `JD - `, preset "Standard", built-in catalog source "Built-in" (ID `official`).
- **Never auto-apply.** The app applies only the exact plan the user approved.
- **Never show the word "provider" in the UI**, except in the Terraform glossary captions shown with Show Technical Details (`TerraformTerm`, for example on the tenant page's Connection box), which name the real Terraform terms on purpose; user-facing docs say "engine plugin" too (the Terraform guide `docs/graduating.md` and the credits may name providers). A tenant's connection type ("Jamf Platform API" or "Jamf Pro API") is chosen in the Connect wizard and fixed per tenant: its state is bound to one provider's resource addresses. One dialect per tenant; jamfpro never goes through the Platform gateway.
- Jamf Pro API tenants deploy blocks through each block's `jamfpro/` module (`BlockModule` picks it). Capture, clone, Software Updates, CIS Level 1, Security Cloud and App Store blocks stay Platform-only. Moving to the Platform API is Hand Over, connect again, Adopt.
- **Secrets never reach disk or the store.** Credentials live in the Keychain and reach the engine as environment variables for one run. Never inline sensitive variables from `terraform.tfvars` into `.tf` files; adopted sensitive values go to the Keychain (block ID `_adopted`). Before every store commit, `GitStoreService` scans the files that differ from the last commit (the whole store at the first commit and in the one-time check) and stops on a finding; acknowledgments store location + rule, never the value. READMEs and screens show object + rule only, never scanned text. Background: JTKit ROADMAP, "Follow-up for Jamf Deployer after step 5".
- **Team Mode:** the team repo holds tenant records, baselines, catalog sources and history; never state, secrets or lock files. State lives on the `jamf-deployer-state` branch through the bundled terraform-backend-git; locking is the engine's own (`locks/…` branches). Encryption is OpenTofu's, with one team passphrase in each Mac's Keychain. Each engineer uses their own API client. No home-made sync, locking or crypto. Details: `docs/team-mode.md`.
- **Preserve stored data:** Keychain items under `be.jordythery.jamf-deployer.*`, `tenant.json` written byte-for-byte as before, UserDefaults keys.
- **Permissions move with the code:** whenever a permission or privilege is added, removed or renamed (preflight checks, Day 0 or picker requests, a built-in block's `block.json`), update the README's Permissions tables and `docs/permissions.md` in the same commit; `ReadmePermissionsTests` checks the README.
- Docs: one learning path in `docs/graduating.md`; no guides that repeat each other. The exported template README covers operations only. Don't describe in docs which Jamf tool produced example content.
- Out of scope (decided): DDM status reports, device actions, inventory browsing, Jamf School, Slack notifications, data-driven list settings in blocks. Not recommended: SonarQube, a jamf-cli dependency, S3 as the default backend. No jamformer in CI for Jamf Pro API tenants.

## Roadmap

The agreed next steps (saved rollout rings, scheduled drift checks and snapshots, the name-collision warning, the in-app PAT flow, a Team Mode live test): see `ROADMAP.md`.

## Watchlist

What this app waits for from Apple, Jamf or Microsoft, or must recheck: see `WATCHLIST.md`.

## Engine and Jamf quirks (verified)

- Applies always run `-parallelism=1`. Reads use the default on Platform, 1 on Jamf Pro API tenants. Exported workflows: 1 for apply/destroy, 10 for plan.
- **Create 500/504 but created:** after a deploy, failed creates are looked up by planned name and become import blocks. The Classic lookups must ask for JSON (`Accept`), or JTKit gets XML and finds nothing.
- Renaming an object another block uses can make OpenTofu delete it first; Jamf answers 422 HAS_DEPENDENCIES. `DeleteOrderRetry` finishes non-deletes first, then deletes, each from a fresh plan within the approved one. Delete errors carry no address; read them from `apply_errored` events.
- `generateWorkspace` deletes `.terraform.lock.hcl` before every run: re-signed bundled providers change hashes per build.
- terraform-backend-git: the app gives it its own TMPDIR and kills leftovers on launch; Force Unlock deletes the `locks/…` branch directly.
- jamformer: the app normalizes its Terraform-style identity imports for OpenTofu and retries a settings-only selection with a helper type. From 0.8.0 it reads "No resources to query" from the `-query-diagnostics` file it names next to the export, and gives jamformer its own TMPDIR (leftover `jamformer-query-events-*` files are removed at launch).
- jamfplatform: captured macOS profiles set `self_service.display_notifications` explicitly and trim trailing description whitespace. Capture drops an empty `scope_serial_numbers` from PreStages.
- Mac App Store apps without licenses: Jamf returns 409 "not available for device assignment" (translated in `ErrorTranslation`).
- Classic API through the Platform gateway: `/proclassic/<resource>/…` with the Bearer token and `X-Environment-Id`. Classic deletes answer in XML. Platform OAuth tokens live 900 s.
- Jamf Pro API privileges: App Installers need Create/Read/Update/Delete **Mac Applications**; Check-in needs Read + Update Policies; enrollment blocks need Read Device Enrollment Program Instances. Time-box privilege probes (about 5 minutes per step). Verified lists: each block's `jamfProPermissions` and `docs/permissions.md`.
- New smart mobile groups via `/api/v1/mobile-device-groups/smart-groups` need `"siteId": "-1"`. Jamf Protect's GraphQL endpoint is `/app`, not `/graphql`.
- Security Cloud allows one UEM Connect per tenant. To remove an activation profile, seed a state holding it and destroy.
- `terraform query` (Terraform ≥ 1.14) drives the exported "Not in code" check.

## Testing

- **Unit tests:** the `Jamf Deployer` scheme runs `Jamf DeployerTests`. JamfDeployerCore: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` in `JamfDeployerCore/` (the CommandLineTools toolchain intermittently can't find the TestingMacros plugin; fallback: `rm -rf .build && swift build --build-tests && swift test --skip-build`). "Run its tests" means these two. Python helpers: `/usr/bin/python3 -I -m unittest discover -s Scripts/catalog-test/tests` and `-s Scripts/template-tests`.
- **Release check** (JTKit ROADMAP step 11): `Scripts/release-check.sh` (scheme "Jamf Deployer Release Check"), five stages: build from this project against the published JTKit and sign in to jamf-test-a (Jamf Pro API) and jamf-test-b (Platform API), unit tests, `DemoSmokeUITests` in demo mode, the live checks in `Jamf DeployerTests/LiveCheckTests.swift` (skipped on ⌘U), a report in `~/Library/Application Support/JTKit Release Check/runs/`. Ask Jordy before starting a release check or any UI test; once he says go, it may run unattended (start with `nohup`, then poll). `--local-jtkit` builds in the workspace (pre-release); `--fault break-build|fail-live-step|interrupt-live` tests the check itself and is never a release check. The UI test runner can't attach to a build under Application Support, so it builds in `DerivedData/JTKitReleaseCheck-JD`.
- **Live UI tests** (JTKit's live-check switch): the real app against jamf-test-a/b through the release check's gateway, with the release check's Keychain items only, the `JTKTEST` prefix, and its store in the run folder. `LiveUITests` (connect and remove; deploy, drift, keep and restore with adopt; capture from the production read role with a Preview on jamf-test-b, no apply) runs in every release check. `LiveFullUITests` (the rebuilt functional suites) runs **only when Jordy asks for it by name**: `JD_LIVE_FULL=1 Scripts/release-check.sh --only <test>`. Fix one test with `--only <test>`. Under the switch the app itself (`Engine/LiveRun.swift`) keeps OpenTofu and jamformer to the run's tenants, writes only to the disposable ones and refuses deploys of anything without the prefix: the gateway can't see engine traffic, and engine-made objects aren't in the ledger (the release check's cleanup sweeps them by prefix), so a change "made in Jamf" is made by the test to an object it created through the gateway. `LiveFullUITests` also covers a catalog release that renames a group (a local two-release Git catalog the test builds) and the Mac App Store Apps block (skipped without an Apps and Books location); the cleanup sweeps Mac apps too. Team Mode and anything that pushes to a repository aren't live-tested; unit tests cover Team Mode.
- **Test-run history** (moved from `docs/STATUS.md`, which now says only what is and isn't live-verified; keep run detail here):
  - Release check of 2026-12-03 (1.3.4): passed against the published JTKit 1.15.0 in about 23 minutes, with OpenTofu 1.13.10 and jamfplatform 1.11.0. Deploys, Previews and captures identify as the bundled plugins and jamformer (`WATCHLIST.md`).
  - Create-500 recovery: the adopt-after-recovery Preview runs in every release check as `recoveredImportStillPreviews` (confirmed on jamfplatform 1.11.0 on 2026-12-03).
  - jamfplatform 1.10.0 retired settings: `retiredFixDiskPermissions` in the release check on jamf-test-b (Jamf Pro 11.35.0 beta), 2026-11-23, repeated 2026-11-29 on 1.11.0. The advisory warning for Jamf Pro older than 11.34 wasn't seen: jamf-test-b is newer, and jamf-test-a deploys through the Jamf Pro API. Captured blocks keeping `fix_disk_permissions = false`: see `WATCHLIST.md`.
  - Demo catalog 1.2.0 was live-verified on jamf-test-b (2026-11-28); its PreStage blocks weren't deployed because jamf-test-b has no ADE instance.
  - Jamf Protect Baseline and Security Cloud: verified by the export UI suite of 1.1; the "make the connection" path ran with `EXPORT_UEM_CONNECT=create`.
  - Demo catalog blocks plus the App Catalog on both connections: the catalog UI suite of 1.1. Export as Terraform for Jamf Pro API tenants: the export UI suite of 1.1 with `EXPORT_CONNECTION=jamfpro`.
  - Team Mode isn't part of the live UI tests since 1.2 (no test repository is configured); unit tests cover it.
  - The recorded engine fixtures (OpenTofu 1.13.1) still matched OpenTofu 1.13.10's plan JSON and streamed output.
  - Counts as of 1.3.4: unit tests: about 210 in the app target (Jamf DeployerTests, plus 7 live checks) and about 195 in JamfDeployerCore. Demo mode: 21 smoke UI tests in every release check (dashboard, checks, keep and restore, preflight, connect and remove, the baseline editor, block settings and pickers, Day 0, the catalog library, history, the Demo Mode marker, the guided tour, menus). Live UI tests (1.2, JTKit's live-check switch, jamf-test-a and jamf-test-b only, `JTKTEST` objects): every release check connects and removes a tenant, deploys a demo-catalog block with Preview and Apply, adopts an object, finds a change made in Jamf, restores and keeps it, removes everything, and captures from the production read role with a Preview on jamf-test-b and no apply. The full live suite (custom objects and catalog blocks on both connections, the Jamf Pro API flows, history, documentation, snapshot, clone and capture, a two-ring rollout, the Fleet preset conflict, Export as Terraform for review, a catalog release that renames a group, and the Mac App Store Apps block on a tenant with an Apps and Books location) runs on request. Before 1.2 the functional suites ran from separate scripts and also covered Team Mode and Export as Terraform end to end (export and move, the exported workflows, Destroy, hand-over); those push to a repository and are not part of the live tests.
- **Website and README screenshots:** `Jamf DeployerUITests/WebsiteScreenshotUITests.swift` takes them in Demo Mode (skipped in the release check); run it by name only when Jordy asks, quit any running copy of the app first, and check every image before using it.
- UI test notes:
  - Ask for the screen to be left alone during a release check.
  - Fields have no accessibility labels (find by `placeholderValue`); scope sheet buttons to `app.sheets`; the save panel's default button is `OKButton`; failures print `UIDUMP` into the xcodebuild log.
  - Select catalog blocks by full description label, never by name prefix. When UI copy changes, grep the UI test target for the old string.
  - Known flakes: first launch on a reset Mac can time out enabling automation mode; clone and capture picker clicks fail as a cluster. Rerun once before suspecting the app.
  - Debug builds append decisions to `jamf-deployer-decisions.log` in the user's own temporary folder (`$TMPDIR`; `TenantDeployService.decisionsLogURL`).
- **Live checks** (ROADMAP step 11 and the release check): only against tenants on the local allow-list outside git; never name a real tenant in the repo. Anything not on the list is off-limits; production services are read-only (data-source plans and exports only).
  - Create only prefixed objects; destroy them afterwards, also when a step fails. Snapshot and restore tenant-wide settings. Before a destroy step, check that everything in state carries the test prefix.
  - Verify every block and object type, not a sample. Tools: `LiveFullUITests` (blocks on both connections) and `Scripts/catalog-test/` (`purge_prefix.py` counts or deletes by prefix). Use `/usr/bin/python3`: the python.org one has no CA certificates.
  - Check a test tenant's prerequisites first: PreStage blocks need an ADE instance (the fleet suite needs one with devices), App Store blocks an Apps and Books location, Protect and Security Cloud tests an entitled tenant, a new UEM Connect a tenant without one. A Jamf Pro API client with a limited role can fail in the jamfpro plugin ("Error building jamf integration"); full Jamf Pro tests use a user account.
  - A blank test tenant may be emptied only when Jordy asks: keep objects that hold tokens (ADE instance, Apps and Books location), integrations (Protect, Security Cloud UEM Connect), built-ins, accounts and API clients, and take a jamformer export first.
  - Team Mode tests use a private throwaway repo: back up Jordy's real store first and restore it after; reset branches rather than deleting repos.

## Releasing

Before any of this, follow the release gate in JTKit/ROADMAP.md (release check, apple-design review, independent code review, Jordy's hand check).
Apple HIG Review: before a minor or major release, and when screens are added or reworked, run `/apple-hig-review:review --areas accessibility,feedback-flows,layout-navigation` next to the apple-design review, after Jordy's go (rules in JTKit/ROADMAP.md, release gate).

1. Bump `MARKETING_VERSION` and the build number and commit **before** Jordy archives. Any change to the code or `Catalog/` after signing means a new build number and a new signature.
2. `embed-engine.sh` (last build phase, `ENABLE_USER_SCRIPT_SANDBOXING = NO` on the app target) copies the engine, arm64 provider zips, `Catalog/` and `Templates/` into Resources, and signs every Mach-O inside the provider zips with the Developer ID Application identity. Notarization inspects those zips; Xcode's export re-signing can't reach inside them.
3. Jordy does the Developer ID signing and notarization himself; Claude never signs or notarizes (JTKit/CLAUDE.md, “Releasing an app”). He archives: Distribute App, Direct Distribution, and exports the stapled app to the repo root as `Jamf Deployer.app` (gitignored).
4. Check the app he supplies: `CFBundleShortVersionString` matches the tag, `codesign --verify --deep --strict`, `spctl -a`, `xcrun stapler validate`. The app is Apple silicon only (only arm64 tool and plugin zips are bundled): `lipo -archs "Jamf Deployer.app/Contents/MacOS/Jamf Deployer"` must show only `arm64` (Architectures is set to arm64 in Xcode; Jordy makes that change). Zip it with `ditto -c -k --sequesterRsrc --keepParent` as `Jamf.Deployer.X.Y.Z.zip` (the name `.gitignore` and the published releases use), unzip a copy elsewhere and check it again.
5. After Jordy approves the notes: `gh release create vX.Y.Z <zip> --target main` (or a full SHA) on `JordyThery/jamf-deployer`. The in-app updater takes any `.zip` on the latest release; use `gh release list` to see which is latest.
6. Release notes (local, `build/release-notes-X.Y.Z.md`): professional, concise bullets, no internal detail, never mention incomplete test runs. Release notes (CHANGELOG entries and GitHub release notes) are for the end user: professional and concise, saying what changed for them, and never mentioning the release check, reviews, tests, test targets, AI tools, JTKit step numbers or how a problem was found (decided by Jordy on 2026-11-01). Use curly apostrophes (doesn’t, tenant’s) in CHANGELOG entries from 1.3.2 on; earlier entries stay as published.
7. Update `docs/STATUS.md` (what is and isn’t live-verified, for admins); run detail (test names, durations, versions used) goes under Testing, "Test-run history".
8. Website: follow ../jordythery.be/CLAUDE.md on main, section "When an app is released": check src/content/apps/jamf-deployer.md against the released README and CHANGELOG, run npm run build (it must pass), and open a pull request on branch <app>-<version>. Jordy merges, which publishes the site.
9. If the demo catalog changes block format, release the app first: older apps skip unreadable blocks, but can't use them.
