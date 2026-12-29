# Who can access what

What runs the code decides the most it can ever do.

| Level | What it is |
|---|---|
| **Kernel** | Boot, Lock Screen, Home Screen and control panel. Ships inside the IPA |
| **System app** | The preinstalled apps. Ship inside the IPA |
| **User app** | Anything installed from GridStore or a `.mgapp` file |
| **Direct .mlx** | A `.mlx` file run from Files, Terminal or the IDE |

**Yes** means always available. **Ask** means you are warned before the program starts and choose yourself. **No** means never, whatever you choose. iOS may still ask for its own permission for camera, microphone, contacts and photos.

<!-- table -->
| Capability | What it covers | Kernel | System app | User app | Direct .mlx |
|---|---|---|---|---|---|
| `system.info` | Device information | Yes | Yes | Yes | Yes |
| `system.clipboard` | Clipboard | Yes | Yes | **Ask** | **Ask** |
| `system.power` | Lock and restart | Yes | Yes | No | No |
| `system.admin` | Passcode, logs and erase | Yes | Yes | No | No |
| `system.kernel` | Kernel functions | Yes | No | No | No |
| `instances.manage` | Virtual machines | Yes | No | No | No |
| `settings.read` | Read settings | Yes | Yes | Yes | Yes |
| `settings.write` | Change settings | Yes | Yes | **Ask** | **Ask** |
| `settings.admin` | Change protected settings | Yes | Yes | No | No |
| `apps.launch` | Open other apps | Yes | Yes | Yes | **Ask** |
| `apps.manage` | Manage running apps | Yes | Yes | No | No |
| `installer.install` | Install apps | Yes | Yes | **Ask** | **Ask** |
| `installer.manage` | Remove apps | Yes | Yes | No | No |
| `home.own` | Own badge and widget | Yes | Yes | Yes | No |
| `home.layout` | Home Screen layout | Yes | Yes | No | No |
| `popups.show` | Popups | Yes | Yes | Yes | Yes |
| `notifications.post` | Notifications | Yes | Yes | **Ask** | **Ask** |
| `notifications.manage` | All notifications | Yes | Yes | No | No |
| `web.view` | Web pages | Yes | Yes | **Ask** | **Ask** |
| `http.request` | Internet access | Yes | Yes | **Ask** | **Ask** |
| `ui.draw` | User interface | Yes | Yes | Yes | Yes |
| `gfx.draw` | Graphics | Yes | Yes | Yes | Yes |
| `mic.record` | Microphone | Yes | Yes | **Ask** | **Ask** |
| `camera.capture` | Camera | Yes | Yes | **Ask** | **Ask** |
| `photos.read` | View photos | Yes | Yes | **Ask** | **Ask** |
| `photos.write` | Add and delete photos | Yes | Yes | **Ask** | **Ask** |
| `files.own` | Own files | Yes | Yes | Yes | Yes |
| `fs.read` | Read all files | Yes | Yes | **Ask** | **Ask** |
| `fs.write` | Change all files | Yes | Yes | **Ask** | **Ask** |
| `messages.compose` | Messages | Yes | Yes | **Ask** | **Ask** |
| `contacts.read` | Read contacts | Yes | Yes | **Ask** | **Ask** |
| `contacts.write` | Add contacts | Yes | Yes | **Ask** | **Ask** |
| `mdm.status` | Management status | Yes | Yes | Yes | Yes |
| `mdm.manage` | Manage device policy | Yes | Yes | No | No |
<!-- /table -->

## How it is enforced

- **One gate.** Every API function is registered with the capability it needs, and all calls pass the same check.
- **Known before running.** Code must name its APIs with `use`, so Grid OS can list what a program can reach without running it. Code that hides which functions it calls is shown as using the whole API.
- **User apps** must list their *Ask* capabilities in `manifest.json`. You decide on each before the app first opens, and can change your mind in Settings > Apps. Using something that is not listed fails.
- **Direct .mlx files** show a warning on every run. Choices last until the program ends, and high-risk items start switched off.
- **Private files.** Apps cannot see each other's files. *All Files* covers `/Home` and `/tmp`; photos also need the photo capability. Nothing but the kernel can write to `/System` or `/Apps`.
- **Master switches** in Settings > Privacy and Settings > Network turn a capability off for every app at once, system apps included.
- **Access log.** Settings > Privacy > Access log shows which programs used sensitive features.
- **Protected settings.** An app allowed to change settings still cannot touch security, privacy, network or developer options.
- **App packages** cannot use IDs starting with `grid.`. GridStore apps must match the SHA-256 in the catalog.
