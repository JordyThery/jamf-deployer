# Jamf Deployer: instructions for Claude

My working rules are in `~/Developer/CLAUDE.md`; read it if it isn't loaded, for example in a worktree somewhere else.

Shared code, the standards for every app and the rules for UI tests and live checks: see JTKit's CLAUDE.md (github.com/JordyThery/JTKit, or ../JTKit in the workspace).

## What it is

A macOS app (Apple silicon, macOS 15+) for engineers who set up and look after Jamf tenants. It deploys a baseline built from building blocks, captures or adopts what a tenant already has, checks for changes made in Jamf, rolls changes out across a fleet, and can work as a team through a shared Git repository. Under the hood it drives a bundled OpenTofu with the jamfplatform, jamfprotect and jamfpro providers, plus jamformer for export and discovery.

- User docs: `README.md` and `docs/` (getting-started, building-blocks, permissions, team-mode, graduating). Current limits and what is live-verified: `docs/STATUS.md`, written for admins. Point to these; don't repeat them here.
- Positioning: the app is an on-ramp to Terraform/OpenTofu, not a replacement. The audience is Jamf admins who haven't adopted infrastructure as code yet. Leaving the app is a feature: no lock-in.

## How to work on it

- App-only work: open `Jamf Deployer.xcodeproj`. It builds against the published JTKit. Releases are built from it too.
- Anything that changes JTKit: use `~/Developer/Apps.xcworkspace`. Never have the app open in both.
- The app is Apple silicon only: only arm64 tool and plugin zips are bundled, and Architectures is set to arm64 in Xcode.
- After a fresh clone, run `Vendor/fetch.sh` once (pinned, checksum-verified OpenTofu, providers, jamformer, terraform-backend-git). Versions and their pinned SHA-256 checksums change only in that file; a jamformer bump also needs its license checksum and the text in `JamfDeployerCore/Sources/JamfDeployerCore/Licences/`. The HashiCorp Terraform that Capture and Adopt download (never bundled) is pinned separately, in `TerraformManager.pinnedVersion` and `pinnedChecksums` (`Export/TerraformManager.swift`; a download must match both the pin and HashiCorp's SHA256SUMS). Take a new pin's checksums from SHA256SUMS, check its PGP signature against HashiCorp's key, and hash the archives.

## Architecture

- `Jamf Deployer/API/`: `JamfPlatformClient` is a thin layer over JTKit's Platform client and token provider (Jamf Pro path mapping; `get` hands back an error status, read from JTKit's thrown error, which preflight needs). `TenantClients` shares one client per tenant; the Connect wizard and Test Connection stay one-off. Also `PreflightService`, `Day0Service`, `ExistingObjectService`.
- `Jamf Deployer/Engine/`: `TenantDeployService` (workspace generation, plan/apply, recovery after failed creates, decisions trace), `EngineRunner`/`EngineLocator` (bundled `tofu`), `StateBackendService` (terraform-backend-git for Team Mode), `RepositoryPublisher` (Export as Terraform), `EngineOutputCleaner`.
- `Jamf Deployer/Export/`: `JamformerRunner`; `TerraformManager` downloads HashiCorp Terraform on first use, with consent, for capture and adopt (BUSL, never bundled).
- `Jamf Deployer/Stores/`: the store is a Git repo at `~/Library/Application Support/Jamf Deployer/store` (`tenants/<UUID>/tenant.json`, baselines, history, catalog sources). `GitStoreService` owns commits, the secret check and lock branches. `TenantStore`/`TenantConnection` (JTKit connections adapter), `TenantSecrets` (Keychain), `GitCatalogManager`, `CatalogSourceStore`, `ComponentUpdateChecker` (version comparison from JTKit).
- `Jamf Deployer/UI/`: SwiftUI views, `JamfDeployerTour` (guided tour).
- `JamfDeployerCore/`: local Swift package, UI-free, app-specific (not a JTKit candidate): plan and stream models, catalog models, `WorkspaceGenerator`, `BlockCapture`, `BlockModule`, `DriftModels`, `PreviewModel`, `ErrorTranslation`, `CreateFailureRecovery`, `DeleteOrderRetry`, `SecretScan`, `StandaloneExport`, `PlanRedactor`, third-party license texts.
- `Catalog/`: built-in, configuration-free blocks. Opinionated blocks live in the separate public demo catalog repo (`JordyThery/jamf-deployer-catalog`), which versions independently of the app.
- `Templates/standalone-export/`: the repo, workflows and scripts that Export as Terraform writes. Bundled with the app, so changes ship as an app release.
- `Scripts/`: `embed-engine.sh` (the last build phase, with `ENABLE_USER_SCRIPT_SANDBOXING = NO` on the app target), `release-check.sh`, `catalog-test/` (`purge_prefix.py`, `tenant_guard.py`). `Fixtures/`: real engine, jamformer and API output for tests.
- `embed-engine.sh` first runs `check-engine-versions.sh` (the tools and plugins in `Vendor/` must be the versions `Vendor/fetch.sh` pins: a warning in a Debug build, an error in any other), then copies the engine, arm64 provider zips, `Catalog/` and `Templates/` into Resources, and signs every Mach-O inside the provider zips with the Developer ID Application identity: notarization inspects those zips, and Xcode's export re-signing can't reach inside them. Without the Developer ID certificate in the Keychain it falls back to the development identity; `sign-and-notarize.sh` checks every tool and every program inside the provider zips, and stops before the upload when one isn't signed with Developer ID.

From JTKit (minimum 2.3.1): `UpdateChecker`, `AboutWindow`, `SettingsWindow` with the Connections tab, `ActivityLog`/`ActivityLogWindow`, `GuidedTour`, `StatusBadge`, `SheetFrame`, `KeychainSecretStore`, `JamfPlatform.Client`, `PermissionCheck`, environments, `JamfRegion`, the token provider, `JamfClassic.errorMessage`, demo mode (`DemoMode`, the demo servers). Extend JTKit instead of adding another copy.
- **Demo mode** (Tenant menu › Demo Mode, key `demoMode`; "Try Demo Mode" in an empty sidebar): `AppWorlds` switches the main window between the real stores and demo mode's (`AppWorld.demo`: its own store in `DemoMode.scratchDirectory`, `TenantDeployService(isDemo: true)`, no Git, no Team Mode). Contoso's tenants and their Jamf objects come from `DemoFleet`; demo tenants (IDs in JTKit's fake range) connect only through `DemoTenants` to JTKit's demo servers, and their Keychain items live in memory (`DemoSecretVault`). Check for Changes reads the demo server (`DemoDrift`); Preview shows `DemoPlan` and stops there. Settings (Connections, Test Connection) stays real; the Team tab is dimmed (also in a sandbox launch and under the live-check switch).
- **Every OpenTofu, jamformer, state backend and git launch goes through `ToolDoorway`** (`Engine/ToolDoorway.swift`): demo mode's refuses everything, the app's refuses everything while demo mode is on and anything pointing at demo mode. Never start one of them with `Process()` directly.

Deliberate exceptions to the JTKit standards: no connection picker, no Connection menu and no "Use This Connection" (the app manages a fleet); its sidebar moves between tenants and its "Tenant" menu stays.

## Rules

- **Naming:** this is a personal project. Never name an employer, and never use "MSP" or "customer" wording anywhere: UI, code, comments, docs, presets, name prefixes. Use "engineer", "admin", "organization", "tenant", "fleet". Prefix `JD - `, preset "Standard", built-in catalog source "Built-in" (ID `official`).
- **Never auto-apply.** The app applies only the exact plan the user approved.
- **Never show the word "provider" in the UI**, except in the Terraform glossary captions shown with Show Technical Details (`TerraformTerm`, for example on the tenant page's Connection box), which name the real Terraform terms on purpose; user-facing docs say "engine plugin" too (the Terraform guide `docs/graduating.md` and the credits may name providers). A tenant's connection type ("Jamf Platform API" or "Jamf Pro API") is chosen in the Connect wizard and fixed per tenant: its state is bound to one provider's resource addresses. One dialect per tenant; jamfpro never goes through the Platform gateway.
- Jamf Pro API tenants deploy blocks through each block's `jamfpro/` module (`BlockModule` picks it). Capture, clone, Software Updates, CIS Level 1, Security Cloud and App Store blocks stay Platform-only. Moving to the Platform API is Hand Over, connect again, Adopt.
- **Secrets never reach disk or the store.** Credentials live in the Keychain and reach the engine as environment variables for one run. Never inline sensitive variables from `terraform.tfvars` into `.tf` files; adopted sensitive values go to the Keychain (block ID `_adopted`). Before every store commit, `GitStoreService` scans the files that differ from the last commit (the whole store at the first commit and in the one-time check) and stops on a finding; acknowledgments store location + rule, never the value. READMEs and screens show object + rule only, never scanned text.
- **Team Mode:** the team repo holds tenant records, baselines, catalog sources and history; never state, secrets or lock files. State lives on the `jamf-deployer-state` branch through the bundled terraform-backend-git; locking is the engine's own (`locks/…` branches). Encryption is OpenTofu's, with one team passphrase in each Mac's Keychain. Each engineer uses their own API client. No home-made sync, locking or crypto. Details: `docs/team-mode.md`.
- **Preserve stored data:** Keychain items under `be.jordythery.jamf-deployer.*`, `tenant.json` written byte-for-byte as before, UserDefaults keys.
- **Permissions move with the code:** whenever a permission or privilege is added, removed or renamed (preflight checks, Day 0 or picker requests, a built-in block's `block.json`), update the README's Permissions tables and `docs/permissions.md` in the same commit; `ReadmePermissionsTests` checks the README.
- Docs: one learning path in `docs/graduating.md`; no guides that repeat each other. The exported template README covers operations only. Don't describe in docs which Jamf tool produced example content.
- Out of scope: DDM status reports, device actions, inventory browsing, Jamf School, Slack notifications, data-driven list settings in blocks. Not recommended: SonarQube, a jamf-cli dependency, S3 as the default backend. No jamformer in CI for Jamf Pro API tenants.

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
- **Release check** (`Scripts/release-check.sh`, scheme "Jamf Deployer Release Check"; the stages and tenant rules are in JTKit's CLAUDE.md, "Testing"): jamf-test-a over the Jamf Pro API, jamf-test-b over the Platform API, `DemoSmokeUITests` in demo mode and the live checks in `Jamf DeployerTests/LiveCheckTests.swift` (skipped on ⌘U). A full run also reads the production role (`jamfpro-production`), so it needs the allow-list's `productionReads` or `--include-production`. Outside it, UI tests run behind `../JTKit/Scripts/test-lock.sh "Jamf Deployer UI test" xcodebuild test …`. `--local-jtkit` builds in the workspace (pre-release); `--fault break-build|fail-live-step|interrupt-live` tests the check itself and is never a release check. The UI test runner can't attach to a build under Application Support, so it builds in `DerivedData/JTKitReleaseCheck-JD`.
- **Live UI tests** (JTKit's live-check switch): the real app against jamf-test-a/b through the release check's gateway, with the release check's Keychain items only, the `JTKTEST` prefix, and its store in the run folder. `LiveUITests` (connect and remove; deploy, drift, keep and restore with adopt; capture from the production read role with a Preview on jamf-test-b, no apply) runs in every release check. `LiveFullUITests` (the rebuilt functional suites, an hour or more) runs **only when the owner asks for it by name, also for a single test**: `JD_LIVE_FULL=1 Scripts/release-check.sh --only <test>`. `LiveRelease150Tests` is opt-in too (`JD_LIVE_150=1`, one by one with `--only`). Under the switch the app itself (`Engine/LiveRun.swift`) keeps OpenTofu and jamformer to the run's tenants, writes only to the disposable ones and refuses deploys of anything without the prefix: the gateway can't see engine traffic, and engine-made objects aren't in the ledger (the release check's cleanup sweeps them by prefix), so a change "made in Jamf" is made by the test to an object it created through the gateway. `LiveFullUITests` also covers a catalog release that renames a group (a local two-release Git catalog the test builds) and the Mac App Store Apps block (skipped without an Apps and Books location); the cleanup sweeps Mac apps too. Team Mode and anything that pushes to a repository aren't live-tested; unit tests cover Team Mode.
- **Website and README screenshots:** `Jamf DeployerUITests/WebsiteScreenshotUITests.swift` takes them in Demo Mode (skipped in the release check); run it by name when the screenshots need updating, quit any running copy of the app first, and check every image before using it.
- UI test notes:
  - A release check takes over the screen for its UI stages.
  - Fields have no accessibility labels (find by `placeholderValue`); scope sheet buttons to `app.sheets`; the save panel's default button is `OKButton`; failures print `UIDUMP` into the xcodebuild log.
  - Select catalog blocks by full description label, never by name prefix. When UI copy changes, grep the UI test target for the old string.
  - Known flakes: first launch on a reset Mac can time out enabling automation mode; clone and capture picker clicks fail as a cluster. Rerun once before suspecting the app.
  - Debug builds append decisions to `jamf-deployer-decisions.log` in the user's own temporary folder (`$TMPDIR`; `TenantDeployService.decisionsLogURL`).
- **Live checks**, on top of JTKit's rules (its CLAUDE.md, "Live checks"): never name a real tenant in the repo. Production services are read-only: data-source plans and exports only.
  - The routine release check never changes a tenant-wide setting. Only a live test that the owner asks for by name may change one, only on the two test tenants (jamf-test-a and jamf-test-b), and it saves the setting first and restores it afterwards.
  - Before a destroy step, check that everything in state carries the test prefix.
  - Verify every block and object type, not a sample. Tools: `LiveFullUITests` (blocks on both connections) and `Scripts/catalog-test/` (`purge_prefix.py` counts or deletes by prefix). Use `/usr/bin/python3`: the python.org one has no CA certificates.
  - Check a test tenant's prerequisites first: PreStage blocks need an ADE instance (the fleet suite needs one with devices), App Store blocks an Apps and Books location, Protect and Security Cloud tests an entitled tenant, a new UEM Connect a tenant without one. A Jamf Pro API client with a limited role can fail in the jamfpro plugin ("Error building jamf integration"); full Jamf Pro tests use a user account.
  - A blank test tenant may be emptied only when the owner asks: keep objects that hold tokens (ADE instance, Apps and Books location), integrations (Protect, Security Cloud UEM Connect), built-ins, accounts and API clients, and take a jamformer export first.
  - Team Mode tests use a private throwaway repo: back up the real store first and restore it after; reset branches rather than deleting repos.

## Releasing

The steps are in `~/Developer/_rules/release-steps.md`, with this app's version numbers, zip name and website file in `~/Developer/_rules/apps/Jamf-Deployer.md`.
