# Device management

An organization can manage **Grid OS** (not the iPhone) with a JSON profile, added in Settings > Device management from a file or an https address. Grid OS lists what the profile will do before anyone agrees to it.

```json
{
  "organization": "Example School",
  "message": "Questions? Ask the front desk.",
  "settings": {"network.httpsOnly": true, "home.columns": 5},
  "blockedCapabilities": ["camera.capture"],
  "blockedApps": ["mellors.snake"],
  "allowedApps": ["mellors.calculator"],
  "allowInstall": true,
  "allowUninstall": true,
  "allowScripts": false,
  "requirePasscode": true,
  "removalCode": "4821",
  "url": "https://example.com/grid-profile.json"
}
```

Only `organization` is required. A misspelled rule or setting is refused, so a mistake cannot look like it is in force. Check a file on a computer with `swift run mlx profile file.json`.

- **settings** locks settings to a value. Terminal's `set` command lists every key.
- **blockedCapabilities** applies to system apps too.
- **allowedApps** blocks every other installed app. Preinstalled apps stay, except those in `blockedApps`. Settings can never be blocked.
- **requirePasscode** shows a reminder on the Home Screen until a passcode is set, and then prevents removing it.
- **url** lets **Check for changes** fetch a newer profile. A profile there with `"erase": true` erases Grid OS.

If an iOS MDM server manages the app itself, its configuration is available to Mellorix through `mdm.iosManaged()`.
