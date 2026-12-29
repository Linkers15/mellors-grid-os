# Mellors Grid OS

A mobile operating system that runs as an iOS app (iOS 16.4 or later, iPhone and iPad). It has its own Home Screen, Lock Screen, filesystem, app store and permission system. Everything you see is a program written in **Mellorix** (Mellors Extended Runtime & Instruction eXchange), including the Home Screen and the program that starts the system.

| Folder | What is in it |
|---|---|
| `Core/` | The Mellorix language, the kernel, the filesystem and the 20 APIs. Plain Swift that also builds on Linux |
| `App/` | The iOS side: draws interfaces with SwiftUI and connects camera, microphone, WebKit and so on |
| `Kernel/` | Boot, Lock Screen, Home Screen and control panel, in Mellorix |
| `Manager/` | The VM Manager, in Mellorix |
| `SystemApps/` | Settings, Files, GridStore, Browser, Camera, Photos, Clock, Notes, Terminal and the IDE, in Mellorix |
| `Store/` | The GridStore catalog and the source of its apps |
| `CLI/` | `mlx`, a command line tool to run, check and package Mellorix |

## Get the IPA

1. Push this folder to a GitHub repository. **Actions → Build IPA** runs by itself.
2. Open the finished run, download **MellorsGridOS-ipa** and unzip it. Pushing a tag such as `v1.0.0` also publishes the IPA as a release.
3. The IPA is unsigned. Install it with a tool that signs it with your Apple ID, such as [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io).

GridStore reads from the repository that built the IPA. The repository must be public, because GridStore downloads without signing in. You can point it elsewhere in Settings > GridStore.

**Actions → UI tests** runs the app in a simulator and saves a screenshot of every screen.

## Write an app

Turn on **Settings > Developer > Developer Mode**, then open the Mellorix IDE and pick a template. For example:

```
use ui, popups

var name = "world"

ui.run(view() {
    ui.screen("Hello") {
        ui.input(name, fn(v) { name = v }, placeholder: "Your name")
        ui.button("Say hello", fn() { popups.alert("Hello, ${name}!") })
    }
})
```

Programs that only print and ask questions also run on a computer, with `swift run mlx run file.mlx`.

### With an AI model

Grid OS opens in the **VM Manager**. Each instance there is a complete Grid OS with its own disk, memory, apps, files and passcode. You can look at its files, change its system programs and apps, and share the result as a distribution file. See [Instances and custom systems](docs/INSTANCES.md).

[Run a model that knows Mellorix on your iPhone](docs/AI.md). It writes apps and device management profiles, and the IDE checks and repairs what you paste.

- [Mellorix for beginners](Store/Sources/learn/guide.md): make your first app, no experience needed. Also in GridStore as Learn Mellorix
- App Builder, in GridStore: put apps together from blocks, without writing code. It makes `.mgapp` and `.mlx` files, and checks each one before you get it
- [Mellorix language guide](docs/MELLORIX.md)
- [API reference](docs/API.md)
- [Who can access what](docs/ACCESS.md)
- [App packages and GridStore](docs/APPS.md)
- [Device management](docs/MDM.md)

## Working on Grid OS

`scripts/generate.sh` packs the system apps into `System/` (which Xcode needs before it can build), packs the store and rewrites the reference docs. Run it after changing Mellorix code, then open `MellorsGridOS.xcodeproj` in Xcode 16 or later.

`swift test` boots the real system without a screen and uses every app the way a person would. It works on macOS and Linux.

## What iOS does not allow

- **Messages.** iOS never lets an app read texts or send them silently. The `messages` API opens the iPhone message sheet, filled in, and you tap Send. iPhone chooses iMessage, RCS, MMS or SMS; an app cannot pick.
- **Device management** controls Grid OS only. It cannot change anything on the iPhone itself.
- **Background.** iOS suspends Grid OS when you leave it. Alarms and scheduled notifications still arrive, because they are handed to iOS.
- **Lock Screen.** The Grid OS passcode keeps people out of Grid OS on the screen. Files are protected by the iPhone's own encryption, not by this passcode.
