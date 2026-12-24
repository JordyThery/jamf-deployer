# Permissions

What each part of Jamf Deployer needs, so API clients can be scoped to least
privilege. Everything the app does runs under credentials you create — it
has no access of its own.

## Jamf Platform API client

Connecting a tenant takes one API client (client ID + secret) for the Jamf
Platform API gateway. The connect wizard’s preflight probes the essentials
and names any missing privilege before you save; you can still add the tenant
and fix the integration’s permissions later.

### Always needed

| Used for | Privileges |
| --- | --- |
| Connection check, Jamf Pro version | Read access to the Jamf Pro API (version endpoint) |
| Preflight and Test Connection | `categories:read` and `self-service:read` (the Platform API lists categories only with both), `scripts:read`, `device-enrollment-program-instances:read`, `volume-purchasing-locations:read` |
| Cloud Services Connection check, App Catalog list (optional) | `applications:read`; without it the preflight shows the connection as not established |
| Picking existing groups (optional) | `device-groups:read` |
| Day 0 status (optional) | `jss-url:read` (links into Jamf Pro), `sso-settings:read`, `jamf-protect-deployments:read`; branding uses the preflight’s `self-service:read`, and the ADE and Apps and Books rows its other reads. Rows without access show as unknown. |

### Per building block

Each block declares the privileges it needs; the app only uses what the
tenant’s baseline actually contains. Checking for changes needs only the
`read` half; deploying needs everything listed (create/read/update/delete,
or read/update for tenant-wide settings).

Blocks built into the app:

| Block | Privileges |
| --- | --- |
| App Catalog | `applications` (create/read/update/delete), `device-groups:read` |
| Mac App Store Apps, iPad and iPhone Apps | `applications` (create/read/update/delete), `volume-purchasing-locations:read` |
| Security Cloud | `uem-connect`, `activation-profiles` (create/read/update/delete), `m2m:read`; `uem-connect:read` is enough with *Use the existing connection* |
| Jamf Protect Baseline | none on the Platform client — see the Protect client below |

Blocks in the [demo catalog](https://github.com/JordyThery/jamf-deployer-catalog) (release 1.2.1); a catalog you publish lists its own in each block:

| Block | Privileges |
| --- | --- |
| Categories | `categories` (create/read/update/delete), `self-service:read` (the name check lists categories) |
| Check-in & Inventory | `computer-check-in`, `computer-inventory-collection-settings`, `policies` (read/update; network state change triggers are kept in Jamf’s policy properties) |
| Common Apps | `applications` (create/read/update/delete) |
| Compliance — CIS Level 1 | `compliance-benchmarks` (create/read/update/delete), `device-groups:read` |
| Device Groups | `device-groups` (create/read/update/delete) |
| Enrollment, Mac PreStages | `prestage-enrollments` (create/read/update/delete), `device-enrollment-program-instances:read` |
| Extension Attributes | `extension-attributes` (create/read/update/delete) |
| FileVault | `disk-encryption-configurations`, `policies` (create/read/update/delete) |
| FileVault Key Management, Mac Maintenance, Mac Provisioning | `scripts`, `policies` (create/read/update/delete) |
| Fleet Foundation | `categories`, `device-groups`, `extension-attributes`, `self-service` (create/read/update/delete) |
| Local Admin Password Rotation | `local-admin-passwords` (read/update) |
| Mac Preferences and Privacy | `configuration-profiles` (create/read/update/delete), `jamf-connect-deployments` (read/update) |
| Mac Security, macOS Update Profiles, iPad and iPhone Restrictions | `configuration-profiles` (create/read/update/delete) |
| macOS Version Groups, Mobile Device Groups | `device-groups` (create/read/update/delete) |
| Microsoft Apps | `applications`, `configuration-profiles`, `restricted-software` (create/read/update/delete) |
| Mobile Enrollment, iPad and iPhone PreStages | `prestage-enrollments` (create/read/update/delete), `device-enrollment-program-instances:read` |
| Mobile Passcode | `configuration-profiles` (create/read/update/delete) |
| Re-enrollment | `re-enrollment` (read/update) |
| Rosetta 2, Self Service Maintenance | `scripts`, `policies` (create/read/update/delete) |
| Saved Searches | `advanced-device-searches` (create/read/update/delete) |
| Self Service App | `self-service` (read/update) |
| Software Updates | `blueprints` (create/read/update/delete/deploy), `device-groups:read` |


Picking an existing group or category in a block’s settings lists them
with `device-groups:read` (computer groups, or mobile device groups for
iPad and iPhone blocks), and `categories:read` with `self-service:read`.
The picker names both when the Platform API refuses the list. The App Store pickers read the
tenant’s Apps and Books locations and their licensed content with
`volume-purchasing-locations:read`.

Captured blocks list the privileges recorded at export, narrowed to their
own object types, plus read access for the lookups capture adds: the
Automated Device Enrollment instance, Jamf’s built-in groups and the Apps
and Books location. A captured block that uploads a package file to a
tenant on Jamf Cloud also needs `jamf-cloud-distribution-service-files:create`:
the file goes straight to Jamf Cloud’s storage. Captured categories add
`self-service:read`, and captured check-in settings `policies:read` and
`policies:update`: their network state change triggers are kept in Jamf’s
policy properties.

### Per feature

| Feature | Needs |
| --- | --- |
| **Export / capture blocks** | Read privileges for the object types you export — nothing is ever written during an export |
| **Adopt** | Read during discovery; the adopted objects’ own create/read/update/delete on first deploy. Adopted check-in settings also need `policies:read`, and `policies:update` to deploy them |
| **Check for changes (drift)** | The read half of the deployed blocks’ privileges |
| **Day 0: ADE public key download** | `device-enrollment-program-instances:read` |
| **Day 0: ADE token upload** | `device-enrollment-program-instances:create` |
| **Day 0: Apps and Books token upload** | `volume-purchasing-locations:create` |
| **Day 0: Self Service branding** | `self-service:create` |
| **Day 0: Protect registration** | `jamf-protect-deployments:update` |

## Jamf Pro API connections

Tenants connected through the Jamf Pro API sign in to the instance with an
API client (an API role assigned to it) or a user account. Connecting needs
**Read Categories**, **Read Scripts**, **Read Device Enrollment Program
Instances** and **Read Volume Purchasing Locations** (for a user account, the Read privilege
on those object types); the preflight names any
that are missing. Adopting, checking for changes and deploying need read —
and for deploys create, update and delete — on the object types you manage.
A block’s detail view lists the Jamf Pro API privileges its Jamf Pro API
version declares. App Catalog deployments (Jamf Pro’s App Installers) have no
privileges of their own: they come under **Mac Applications**.
The App Catalog block’s Jamf Pro API version needs Create, Read, Update and
Delete **Mac Applications** and **Read Smart Computer Groups**; the App
Catalog list and the Cloud Services Connection check are Platform API only.

Optional, each for one feature:

| Feature | Privileges |
| --- | --- |
| Picking existing groups | **Read Smart Computer Groups**, **Read Static Computer Groups**; for iPad and iPhone blocks **Read Smart Mobile Device Groups**, **Read Static Mobile Device Groups** |
| Day 0 status | **Read JSS URL** (links into Jamf Pro), **Read Self Service Branding Configuration**, **Read SSO Settings**, **Read Jamf Protect Settings** and **Read Jamf Protect Deployments** |
| Day 0: ADE public key download | **Read Device Enrollment Program Instances** |
| Day 0: ADE token upload | **Create Device Enrollment Program Instances** |
| Day 0: Apps and Books token upload | **Create Volume Purchasing Locations** |
| Day 0: Self Service branding | **Create Self Service Branding Configuration** |
| Day 0: Protect registration | **Update Jamf Protect Settings** |

## Jamf Protect API client

For tenants with a Jamf Protect connection, a second API client is created
in the **Protect console** (not Jamf Pro) and entered in the connect wizard
or Day 0 tab:

- The **Read Only** role is enough for connecting, exporting Protect
  configuration and checking for changes.
- The **Jamf Protect Baseline block** additionally needs a role that can
  manage plans, telemetry, action configurations and exception sets.

Deploying the Protect plan to devices still happens through Jamf Pro’s
Protect deployment sync, under the Platform client above.

## Team Mode

- Each engineer’s Mac needs **push access** to the team’s GitHub repository,
  with Git credentials already configured (SSH key or `gh auth login`) — the
  app never asks for Git passwords. The engine state lives on the
  repository’s `jamf-deployer-state` branch and its locks on `locks/…`
  branches, so engineers must be allowed to create and delete branches.
- Repository access is tenant-record access: names, baselines, scope IDs and
  encrypted state are visible to every collaborator. Credentials aren’t in
  the repository — each engineer uses their own Jamf API client or account
  (see [Team Mode](team-mode.md)).

## Export as Terraform

- Moving tenants to a repository needs **push access** to an empty private
  repository, with Git credentials already configured, the same way as Team
  Mode. The export creates the repository’s `main` and `terraform-state`
  branches.
- The exported workflows use the same Jamf API privileges as the app: each
  tenant’s GitHub Environment holds its own API client, and only `main` may
  use it. Pull request plans use the tenant’s `<tenant>-plan` Environment,
  which any branch can reach; a read-only API client is enough there.
- The **Not in code** workflow runs in the tenant’s full-credential
  Environment, but only lists objects: it changes nothing in Jamf.
- `scripts/new-tenant.sh` and `scripts/hand-over.sh` run on your Mac with
  your own GitHub CLI sign-in: creating Environments needs admin access to
  the repository.
- **`plan.sh`** in a tenant’s workspace reads the tenant’s credentials from
  your login Keychain while it runs; macOS asks the first time whether
  `security` may read them.

## On the Mac

- Secrets are stored in the **login Keychain** under the app’s own items;
  nothing is shared with other apps.
- The app talks only to your Jamf tenants (including Jamf Cloud’s file
  storage when a block uploads a package), your Git remotes (Team Mode and
  Git catalog sources), GitHub (release and component-update checks, and
  update downloads), the Terraform registry and GitHub while it discovers
  objects for an export or adoption (to fetch the engine plugin,
  jamfplatform, jamfpro or jamfprotect, at the version built into the app)
  and HashiCorp’s release server when you agree to the Terraform download
  for capturing blocks and adoption.
- No admin rights, no configuration profiles, no system extensions — it is
  an ordinary signed and notarized app.
