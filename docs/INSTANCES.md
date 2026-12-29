# Instances and custom systems

Grid OS opens in the VM Manager. An instance is a complete Grid OS with its own disk, memory, apps, files, settings, passcode, notifications and website data. Instances cannot see each other.

If you used Grid OS before version 1.2, everything you had is the first instance. Nothing was moved.

## Leaving an instance

Once an instance starts, it fills the screen and nothing inside it leads back to the VM Manager. To leave, close Grid OS in the iOS app switcher and open it again.

With Guided Access (iOS Settings > Accessibility > Guided Access) iOS cannot be reached either, so Grid OS feels like the phone's own system:

1. Turn on Guided Access and set a passcode for it.
2. Open Grid OS and start an instance.
3. Press the side button three times and start Guided Access.

Turn on "Start when Grid OS opens" for an instance to go straight into it. A five second countdown lets you stop. If iOS closes Grid OS, for example after a restart, it opens in the VM Manager again.

## Memory and disk

| | Smallest | Default | Largest |
|---|---|---|---|
| Memory | 32 MB | 256 MB | 2 GB |
| Disk | 64 MB | 2 GB | 64 GB |

Memory counts the data Mellorix programs hold, plus 1 MB for each running program. It is counted about once a second. When it runs out, apps in the background close first, the longest open ones before the rest. If that is not enough, the app on screen closes with a message. The system's own programs never close. Web pages and pictures on screen use the iPhone's memory and are not counted. An amount is a limit, not a reservation: iOS decides how much there really is.

Space on the disk is only used when something is saved.

## Files

Files shows the whole disk of an instance that is not running. An instance with a passcode asks for it first, with the same limit on wrong tries as its Lock Screen. If an organization manages an instance, you can look but not change anything.

## Changing the system

System lists the five system programs and every system app. You can change any file in them, add files, leave apps out, and add a `.mgapp` as a system app.

| Program | What it does |
|---|---|
| `boot.mlx` | Runs first and starts the others |
| `home.mlx` | Home Screen |
| `lock.mlx` | Lock Screen. Passcodes are checked by the kernel, so changing this cannot get around one |
| `panel.mlx` | Notifications and controls |
| `nav.mlx` | The three buttons |

- Changes are kept on the instance's disk in `/System/Custom` and laid over the original at every start. Nothing running inside the instance can write there.
- Code is checked when you save. Code with a mistake in its grammar is refused.
- If a changed program stops while running, the original takes over until the next restart.
- Safe mode starts the original system once and leaves your changes saved.
- System apps run with full access inside the instance. Only add code you trust.

Mellorix, its APIs and the permission rules are part of Grid OS itself, below all of this. No change to an instance can alter them, so apps work the same on every custom system.

## Distributions

Export packs the changed programs, system apps and settings into a `.mgdistro` file. It leaves out apps from GridStore, files, the passcode, and settings that guard privacy and security. A new instance can start from such a file, or an existing one can switch to it and keep its apps and files.

It is a zip file:

```
distro.json          name, version, author, notes, removed, settings
kernel/<name>.mlx    changed system programs
apps/<id>/…          changed or added system apps
```

## Web pages on the disk

The Browser opens HTML files from Home, along with their styles, scripts, pictures, sound and video. Tap a page in Files, choose "Open a file" in the Browser, or type its path. Addresses look like `grid://files/Home/Documents/site/index.html`.

A page can load files from its own folder and the folders below it, and nothing else on the disk. Keep pages you do not trust in a folder of their own.
