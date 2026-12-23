# Changelog

## Unreleased

- Quitting while a deploy, a state move, a tenant removal or a move of tenants to their own repository runs now asks first and waits until it has finished, so no object is left in Jamf without a record and no tenant stays locked. Quitting during a preview or a check asks before stopping it.
- Joining a team space that stops part way no longer leaves a tenant’s state behind: joining again moves it. Joining, leaving and creating a team space wait until a running preview, check, deploy or state move has finished.
- Creating a team space or exporting to a repository no longer fails when the Git server prints a warning, for example a redirected address or a sign-in banner.
- When a tenant’s recovery passphrase is entered on another Mac, Update Client Secret checks that it opens the tenant’s deployment state before saving it. A mistyped passphrase is no longer kept.
- Cancel in the first seconds of a preview or check now stops it straight away, instead of leaving the tenant busy until the plan finishes.
- In a team space, Deploy asks for a new preview when the tenant’s blocks or pending removals changed after the preview, for example by a teammate, instead of applying the older plan and clearing their change.
- When a teammate removes a tenant from the team space, the next sync removes that tenant’s client secret or password and secret settings from this Mac’s Keychain. Its encrypted state backups and their passphrase stay.
- Adopt keeps a secret with a backslash, a quote, a tab, `${` or several lines exactly as it is in Jamf. Before, the Keychain could get the escaped text, and the next deploy wrote that into Jamf.
- Capture with “Choose scope and category per tenant” stops with an explanation when the export scopes objects to both Jamf Pro groups and Platform device groups, instead of making a block whose previews fail.
- Exported repositories: a queued Plan no longer cancels an Apply, Restore or Destroy waiting for the same tenant. The README and pull request template say that a merge applies a fresh plan, so Plan should run again right before merging.
- The check before every store commit also finds passwords given as a command-line flag (`sysadminctl`, `jamf createAccount`, `security unlock-keychain`), in an address (`https://user:password@…`, `//user:password@server`), in `<password>` elements, in API key headers, and in script variables declared with `local`, `readonly`, `declare` or `typeset`.
- A number setting such as `.5` or `5.` now gets the “needs a number” message instead of stopping Preview with an engine error.
- Export as Terraform no longer gives a tenant a folder name ending in `-plan`, which would share another tenant’s plan Environment; the exported `new-tenant.sh` refuses such names too.
- **OpenTofu 1.13.12 is built in** (was 1.13.10). It includes security fixes.
- Exported repositories check the state backend they download against a checksum stored in the repository, and use Terraform 1.16.6 unless `TERRAFORM_VERSION` says otherwise (before: the latest Terraform).
- A refused sign-in now says plainly that the client ID or secret (or the username or password) isn’t accepted; the server’s technical answer is in the activity log.
- Settings › Connections refuses a server address with a username or password in it, and the activity log no longer shows that part of an address.
- Edit › Undo (⌘Z) and Redo now work for baseline changes: selecting blocks, applying a preset, removing or releasing a block, and the scope and category pickers. Once the tenant has been deployed since, Undo leaves it as it is.
- When a tenant’s changes can’t be saved, a bar at the bottom of the window says so, with the reason and Try Again.
- Building Blocks and the tenant page show why the building blocks couldn’t be loaded, with Try Again, instead of loading without end. Adopt and Export do the same when the list of object types can’t be read, and Adopt shows a spinner while it loads.
- Day 0 Setup shows the reason when a step can’t be checked. When the API role isn’t allowed to read single sign-on, the Jamf Protect link or the Cloud Services Connection, it says so instead of showing the step as not set up.
- Duplicate to My Blocks reports a copy that couldn’t be written and removes it, and says when the chosen folder can’t be used for your blocks.
- Errors from Delete, Duplicate and Mark as Reviewed appear in the block’s window. Delete Block now moves the block folder to the Trash.
- A secret block setting that the Keychain refuses to save shows a message under the field.
- If joining a team space fails and this Mac’s own store can’t be put back, the message says where that store and its backup are and how to restore them.
- Team Mode messages in Settings show whether they report a success or a failure.
- The dashboard’s window title is now “Dashboard”, as in the sidebar and the View menu. Click a column heading to sort the dashboard or History.
- The Needs Attention filter is also in the View menu, as Show Only Tenants That Need Attention. When nothing matches a search or the filter, the dashboard says so.
- Adopt, Add a Custom Object, both app pickers and Export as Terraform can be resized.
- VoiceOver: results and errors are announced (Day 0 steps, Team Mode, export, Force Unlock, Adopt, Roll Out, the demo catalog, preflight in the Connect wizard); section titles are headings; each preflight and Day 0 row reads as one item, name first; row buttons say which app, block or source they act on.
- Column headings, the Export types and other labels use consistent title-style capitalization.

## 1.3.4 — 2026-12-03

- Requests Jamf Deployer sends to Jamf itself identify it by name and version, as Jamf recommends. Deploys, Previews and captures still identify as the built-in plug-ins and jamformer, which don’t support adding the app’s name yet.
- When a server answers an error with a web page, the error message no longer shows the page’s code; the activity log still keeps the full answer.

## 1.3.3 — 2026-11-29

- **OpenTofu 1.13.10 and jamfplatform 1.11.0 are built in** (were 1.13.9 and 1.10.0). OpenTofu 1.13.10 includes a security fix.

## 1.3.2 — 2026-11-28

- Preview flags an adoption that would recreate an object: it is listed as Replace, with its field changes and a note that it gets a new Jamf ID. Return no longer deploys it, and on a production tenant deploying asks for the tenant’s name.
- Changes the app doesn’t recognize are shown as their own row and treated like a removal.
- Hand Over is safer: if the adopted configuration can’t be read, Preview stops with the reason instead of planning to delete the adopted objects.
- Remove Tenant asks for the tenant’s name after a first deploy that failed partway.
- “Latest release” of a Git catalog is now the newest version tag; prerelease and other tags are no longer picked.
- A catalog sources list that can’t be read is left in place, and Building Blocks says so.
- Clearer errors when a saved plan can’t be read. Jamf Protect credentials follow the blocks a tenant actually deploys.
- Privacy and security: names no longer appear readably in the system log, Adopt cleans up its temporary export, large text files are checked for secrets, and enrollment icons aren’t fetched through redirects to other servers.
- Faster store saves in large fleets. Roll Out shows “Deploy failed” for a deploy that stopped. No more pauses while Terraform unpacks or a support bundle is saved.

## 1.3.1 — 2026-11-23

- **jamfplatform 1.10.0 is built in** (was 1.9.0). It follows Jamf Pro
  11.34, which no longer offers Fix Disk Permissions in policies and is
  phasing out QuickAdd package signing in user-initiated enrollment.
- **Clearer stop instead of a failed deploy.** On Jamf Pro 11.34 and later,
  a policy with Fix Disk Permissions turned on, or QuickAdd package signing
  without a developer certificate, now stops at Preview with a sentence
  saying what to turn off. Before, the deploy failed after it had run.
- **Capture, Clone and Adopt leave these settings out when they're off,**
  so Preview shows no deprecation notes for them. When one is on, it is
  kept and the capture or adoption notes say so. Blocks captured with an
  earlier version keep working and show the note in Preview until they're
  captured again.
- **Test Connection and the preflight checks** are more reliable when
  several checks run at once.

## 1.3.0 — 2026-11-16

- **Teams: update every Mac together.** After someone deploys a tenant with
  1.3.0, Jamf Deployer 1.2.1 and earlier can no longer read that tenant's
  deployment state.
- **Newer engine plugins are built in:** jamfplatform 1.9.0 (was 1.7.2),
  jamfpro 0.43.0 (was 0.42.0) and jamfprotect 0.13.0 (was 0.12.0), and the
  exporter jamformer 0.7.0 (was 0.6.1).
  - Tenants deployed with an earlier version need no extra step: the first
    Check for Changes and Preview after updating show no changes. Only a
    blueprint that lists several Safari bookmarks, extensions, background
    tasks or custom declarations can show one update, and approving it on a
    deployed blueprint sends the blueprint to its devices again.
  - Some PreStage and policy settings have new names. Blocks that use the old
    names keep working until February 2027. Check for Changes doesn't report
    the new names as changes made in Jamf, and notes that repeat in Preview
    appear once, with a count.
- **Capture follows the new plugin.** A captured policy's scripts are linked
  by name again. A PreStage without an enrollment customization and an App
  Store app without an Apps and Books location are captured in a form the
  new plugin accepts.
- **Discovery always uses the Terraform you downloaded in the app.** The
  exporter never downloads another Terraform by itself.
- **Removing a tenant while the Keychain is locked** keeps the tenant and
  says which saved item couldn't be deleted, instead of leaving its
  credentials behind. In Team Mode the app checks the Keychain before it
  deletes the tenant's state from the team space.
- **Software Updates** needs the Blueprints *Deploy* permission as well;
  the permissions page now lists it.

## 1.2.1 — 2026-11-09

- **OpenTofu 1.13.9** is now built in (was 1.13.2). It fixes saving the
  deployment state after a first deploy that stopped partway, and a crash on
  a broken state encryption setting.
- **Capture, Adopt and Clone use the built-in engine plugins' versions.**
  The exporter no longer downloads a newer jamfplatform, jamfpro or
  jamfprotect plugin, whose output the built-in engine may not read.
- **Test Connection in Settings › Connections also checks the read
  permissions** a deploy needs first (categories, scripts, Automated Device
  Enrollment, Apps and Books), and says which permission or Jamf Pro
  privilege to add.
- **A Keychain that can't be read is reported as such** in Adopt, Export,
  Day 0, the app pickers, the preflight and the team passphrase, instead of
  “the client secret is missing”. Settings › Team no longer asks for the
  team passphrase when the saved one only can't be read right now, and
  never replaces or removes a saved one. Update Client Secret… no longer
  asks for a new recovery passphrase in that case, doesn't save until this
  Mac's own client ID or username can be read, and a recovery sheet is never
  saved without its passphrase.
- **A catalog-sources list or a “Not a secret” list that can't be read** is
  kept as a dated copy next to it (on this Mac only, never shared with a
  team), and an earlier copy is never replaced. If the copy can't be made,
  the list isn't saved over.
- **A failed discovery in Adopt shows why.** The last lines of the
  exporter's output appear under *Discovery Failed*, with a plain
  explanation for known errors such as a missing privilege, and the Activity
  Log keeps the full output with the exit code. Secrets are masked there and
  in the progress lines of Adopt, Capture and Clone.

## 1.2.0 — 2026-11-02

### Adopt, Capture and the store

- **Adopt takes objects that hold a secret again.** A Wi-Fi password, a VPN
  shared secret, a SCEP challenge or a password in a script is kept in this
  Mac’s Keychain as a secret setting, never in the tenant record. If a
  flagged value isn’t a secret, mark it “Not a secret” to adopt it as it is.
- **Adopted secret settings** are listed on the tenant page, under the
  building blocks. Another Mac (in Team Mode, a teammate’s) enters each
  value there once before it can preview, check or deploy that tenant;
  until then those actions say which value is missing and where to enter it.
- **Capture keeps an object it can’t turn into a secret setting**, with a
  warning to review the block, instead of stopping.
- **The store’s secret review can mark every finding at once** with “Mark
  All as Not a Secret…”. In Team Mode it says that the files are then shared
  with your team on the next sync.
- **Deploy history masks what looks like a secret** before it’s saved, on
  top of what the engine already masks. A finding left in a deploy’s plan
  never stops saving, previews, checks or deploys; the main window shows a
  notice with Review… instead. A deploy’s log is checked like any other file.

### Team Mode

- **Leave Team Mode works with tenants that were never deployed.** Only
  tenants with a deployment record in the team space are moved back; an
  unfinished baseline or a missing client secret no longer stops it.
- **SSH sign-in for the team space** first tries the keys in your SSH agent.
  If they don’t give access to the team repository (an agent holding only a
  work key, for example), it signs in with your SSH key file without a
  passphrase (`~/.ssh/id_ed25519`, `id_ecdsa` or `id_rsa`) instead. A key
  file with a passphrase still needs to be added to the agent.

### Deploys

- **Preview stops when a new object would take a name that’s already used
  in Jamf** (Jamf Platform API tenants), and says so, instead of Jamf
  refusing it during the deploy. Use Adopt Existing Configuration to manage
  the existing object, or choose another name or prefix.
- **Packages upload straight to Jamf Cloud’s storage** on Jamf Cloud
  tenants. A block that uploads a package needs the
  `jamf-cloud-distribution-service-files:create` permission: captured
  blocks with a package list it, and Run Preflight names it.
- **Enrollment customization icons** are downloaded again for Jamf Pro API
  tenants hosted on Jamf Cloud.
- **When Jamf asks the app to wait** before trying again, the main window
  shows it, with Stop to end the wait.
- **A Keychain that can’t be read is reported as such**, instead of as a
  missing client secret.

### Menus and accessibility

- **Every action is in the menu bar:** File (Connect a Tenant… ⌘N, Export as
  Terraform… ⇧⌘E), View (Dashboard ⌘1, Building Blocks ⌘2, History ⌘3, a
  tenant’s sections, Show Technical Details), Tenant (Check All Tenants ⇧⌘R,
  Adopt, Add a Custom Object, Baseline Updates, Run Preflight, Update Client
  Secret, Hand Over, Remove Tenant, Roll Out) and Catalog (Manage Sources…,
  Add Git Catalog…). Preview Changes… stays on ⌘P and is dimmed when there’s
  nothing to preview. Deploy… is gone from the Tenant menu: every deploy
  starts from Preview Changes…. Menu commands are dimmed while a sheet is
  open.
- **The Preview and Roll Out sheets can be resized**, and **Cancel
  Hand-Over…** asks before it restores the baseline.
- **Demo Mode is marked at the top of the sidebar,** with Turn Off.
- **VoiceOver** announces finished previews, deploys, checks and preflights,
  and repeated buttons name their row. The fleet table can be used from the
  keyboard. When a plan removes objects, Return no longer starts the deploy.

### Under the hood

- The Jamf Platform API engine plugin is 1.7.2.
- Settings no longer has an Appearance choice: the app follows the Mac’s
  own setting.

## 1.1.1 — 2026-11-01

- **No more duplicate policies or macOS configuration profiles after a Jamf
  error.** When Jamf reports an error while creating a policy or macOS
  configuration profile but creates it anyway, the app recognizes the object
  again instead of creating a duplicate.

## 1.1.0 — 2026-11-01

### Team Mode

- **The team store syncs one step at a time.** Saving, pulling and
  publishing never overlap, and every change on this Mac is saved before the
  team’s changes are pulled in.
- **A pull that conflicts is undone.** This Mac’s changes are kept, and the
  app says: “This Mac and the team space both changed …, so nothing was
  synced. This Mac’s changes are kept, and previews, checks and deploys wait
  until the store syncs.” A store with an unfinished Git merge is never
  saved or synced; previews, checks and deploys wait until it’s resolved.
- **Nothing runs on a baseline that may be out of date.** When the team sync
  fails, Preview Changes, Check for Changes, deploys and Check All Tenants
  stop with “The team space couldn’t be synced, so nothing was started: this
  Mac may not have the team’s latest changes.”
- **Changes to a tenant are saved, and shared with the team, a moment after
  they’re made,** wherever in the app they’re made. Changes made since a
  preview are saved before its deploy starts.
- **Check All Tenants syncs once, before it starts,** instead of once per
  tenant.
- **The team passphrase is checked against the team space’s encrypted
  state.** A new team space stores a small encrypted check for it, and an
  existing one gets that check the next time the passphrase is confirmed.
  A wrong passphrase is refused (“That passphrase doesn’t open the team’s
  deployment state. Check it with a teammate.”), and one that couldn’t be
  checked isn’t accepted either.
- **Turning Team Mode on or off moves the state of every tenant that has
  any,** including tenants whose first deploy partly failed. Only state
  that actually moved is retired on this Mac.
- **Removing a tenant that was never deployed works in Team Mode.** There is
  no state in the team space to delete, so the removal no longer fails.
- **SSH keys protected by a passphrase need the SSH agent.** Instead of
  failing without explanation, the app says: “Your SSH key is protected by
  a passphrase, which the Team Mode state backend can’t ask for. Add the key
  to your SSH agent …, then try again.”
- **In Team Mode, a new client ID or username needs its own secret** in
  Update Client Secret…: “A new client ID needs its client secret.” or “A
  new username needs its password.”

### Tenants

- **Remove Tenant… is unavailable while a deploy, preview or check runs.**
  If one starts while the confirmation is open, the removal is refused with
  “Wait for the running deploy, preview or check to finish, then remove the
  tenant.”
- **Removing a tenant the app manages objects on asks for its name.** The
  confirmation says that the tenant’s deployment state (and, outside Team
  Mode, its passphrase) is deleted for good, that the app then no longer
  knows which objects it manages there, and points to Hand Over Tenant… or
  Export as Terraform… to keep them managed elsewhere.
- **Settings › Connections no longer removes a managed tenant.** It says:
  “This tenant has objects the app manages. Remove it with Remove Tenant…
  in the sidebar, which asks you to type its name.” It also refuses while
  a deploy, preview or check runs.
- **Force Unlock… is unavailable while any deploy, preview or check runs,**
  with the help text “Wait for the running deploy, preview or check to
  finish”.
- **Handed-over tenants can’t be previewed, checked or deployed:** “This
  tenant was handed over: this app no longer manages it, so it can’t be
  previewed, checked or deployed here.”
- **Demo mode waits for running work.** Try Demo Mode is unavailable, and
  the switch waits, while an export, Adopt’s search, a Day 0 step or a
  rollout is under way.
- **Editing the baseline keeps a check that just finished.** Checking or
  unchecking blocks and applying a preset no longer undoes the result of a
  check that completed while the screen was open.

### Deploy and preview

- **The ordered retry after a blocked delete applies only the approved
  changes.** When a delete fails because another object still uses it, the
  app finishes the deploy in order only if what remains is identical to the
  approved preview. Otherwise it stops: “The remaining changes are no longer
  the ones in the preview you approved, so they weren’t deployed. Preview
  the changes again.”
- **After a failed create, an object that already existed before the deploy
  is never adopted.** Only an object the deploy itself left behind is
  taken over, and nothing is adopted when the tenant’s state can’t be read.
- **Esc no longer closes the preview while a deploy runs,** so its result
  and errors always show.
- **Save Recovery Sheet… needs the passphrase on this Mac.** Without it, the
  button is unavailable and the app explains where to enter it: “This Mac
  doesn’t have the team passphrase, so there’s no recovery sheet to save.
  Enter it in Settings › Team, then preview again.” (outside Team Mode:
  with Update Client Secret… on the tenant page). A sheet counts as saved
  only when it holds the passphrase.

### Day 0

- **Production tenants ask first.** Uploading a server or location token,
  creating a branding and linking Jamf Protect show a confirmation, such as
  “Upload Server Token to “Tenant”?”, which notes that “Day 0 steps are
  written straight away, without a preview.”
- **The tenant is checked again after every step,** also when the step
  failed, since a call that timed out may still have reached Jamf.
- **The Day 0 buttons are unavailable while a step or that check runs,** so
  a second click can’t create a second branding or location.
- **The guided tour says which steps write without a preview:** only Day 0
  Setup’s one-time steps, when you start them.

### Rollouts

- **The order is fixed when the rollout starts.** A teammate renaming a
  tenant mid-rollout no longer reorders it.
- **A tenant removed since the rollout started stops its step** with “This
  tenant is no longer connected.”
- **Esc no longer closes the rollout while a tenant’s step runs,** so a
  staged release is always put back.

### Building blocks and capture

- **“Prefix all names” prefixes object names only.** Names inside smart
  group criteria, display fields and payloads are left alone.
- **Exported files with braces inside strings, heredocs or comments are read
  correctly.** A file the app can’t split cleanly stops the capture instead
  of losing lines: “The exported configuration has a block that never
  closes … Nothing was changed; export again, or leave that object out.”
- **A captured block records its origin tenant only as a hash,** so a block
  shared through a catalog doesn’t publish the tenant’s environment ID.
- **The Automated Device Enrollment instance and Apps and Books location
  names are required settings with no default.** Each tenant enters its own;
  the capture shows the origin tenant’s name as a hint.
- **A capture that stops leaves no half-written block behind,** so the same
  block can be captured again.
- **Exported values of every shape are kept:** multi-line text, numbers,
  true/false values, lists and maps, not only single-line text.
- **A choice setting outside the block’s list is refused** before anything
  is deployed: “The block … doesn’t offer … for its … setting. Open its
  settings and choose one of the listed values.”
- **An unreadable preset is skipped and listed** in the catalog, instead of
  hiding the whole catalog source.
- **An unreadable app list is never deployed.** The block settings warn
  “This block’s app list can’t be read. Choose the apps again.”, and closing
  the picker without choosing apps no longer empties the list.
- **Secret settings are saved when you finish typing** (Return, leaving the
  field, closing the settings or a short pause), not on every keystroke.
- **A local catalog folder is told apart from a folder whose name starts the
  same way.**

### App Store apps

- **Opening the App Store picker no longer changes the block’s Apps and
  Books location.** Only picking a location, or adding an app from it, does.
- **Apps without licenses in the shown location are flagged:** “No licenses
  in “Location”. Remove it, or pick the location that has them.”

### Export as Terraform and exports

- **Moving tenants to a repository needs a second acknowledgment:** “I
  understand that the state on GitHub isn’t encrypted”. The state holds the
  tenants’ secret settings in plain text.
- **In Team Mode, moved tenants’ state is deleted from the team space,** so
  it can’t be brought back and used against the repository.
- **Enrollment customization icons are downloaded only over HTTPS from the
  tenant’s own Jamf Cloud address,** and each download shows in the Activity
  Log.
- **A snapshot that fails to save leaves an earlier file with the same name
  untouched.**

### Security

- **The secret check finds more:** credentials passed with curl -u and
  similar options, Basic, Bearer and Token Authorization headers, passwords
  that start with a $ sign, quoted passphrases that contain spaces, and
  profile payloads in the stored plan history.
- **Exported variable values are checked before Adopt or a capture uses
  them.** In a capture, a value that looks like a secret becomes a secret
  setting entered per tenant, never a default.
- **Replacing a secret with a setting no longer changes object names** that
  happen to contain the same text.
- **The support bundle replaces device identifiers, usernames and IP
  addresses with placeholders.**

### Updates

- **The check for newer built-in tools runs again on the next launch when
  the Mac was offline,** and ignores prereleases.

### Accessibility and keyboard

- **Status and warning text is easier to read:** the colored symbol carries
  the status and the text stays in the normal label color. Token expiry in
  the fleet table also shows a warning symbol, not only a color.
- **Field changes in previews and drift show “−” and “+” lines,** which
  VoiceOver reads as “Before” and “After”.
- **Building-block cards open with the keyboard and VoiceOver.**
- **VoiceOver names the wizard’s steps, progress spinners, Remove buttons
  in the app pickers and the rollout’s Ring picker.**
- **Return confirms and Esc goes back in more sheets,** including the
  production confirmation in the preview.
- **Tenant › Preview Changes… has an ellipsis,** and disabled Export and Add
  Tenant buttons say why.

### Text

- **American English throughout, “Apple Business” instead of “Apple
  Business Manager”, and consistent names** for screens and commands.
- **The Jamf components listed under Settings › Advanced are called
  plugins.**
- **Clearer messages when Jamf refuses the sign-in or a secret is missing
  from the Keychain,** each saying where to enter it: Update Client Secret…
  or Update Password… in the tenant’s Connection section.
- **Clearer messages for a busy Jamf server, a temporary server problem and
  an error the app doesn’t recognize.**
