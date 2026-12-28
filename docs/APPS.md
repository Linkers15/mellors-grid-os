# App packages and GridStore

## `.mgapp`

An `.mgapp` file is a zip with at least two files:

```
manifest.json
main.mlx
```

```json
{
  "id": "com.example.todo",
  "name": "To Do",
  "version": "1.0.0",
  "author": "Ann",
  "summary": "A short list.",
  "entry": "main.mlx",
  "icon": {"symbol": "checklist", "colors": ["#34C759", "#0B6E2E"]},
  "permissions": ["http.request"],
  "opens": ["todo"]
}
```

`icon` can name a picture in the package with `"file": "icon.png"` instead. `opens` lists file types the app can handle; it gets `{path}` from `system.args()` or the `open` event. Permissions are the names in [ACCESS.md](ACCESS.md) marked *Ask*.

To build a package on the phone, open a project or a single `.mlx` file in the IDE and tap the hammer. It checks the code, offers to add missing permissions, and saves the `.mgapp` in Downloads, ready to install or send to iOS. You can also build in Terminal (`pack <folder> <out.mgapp>`), or on a computer:

```
swift run mlx pack my-app my-app.mgapp
```

## Publish in GridStore

1. Put the app's folder in `Store/Sources/`. Its manifest may also have `category` and `description`.
2. Run `scripts/generate.sh`. It writes the package to `Store/apps/` and updates `Store/index.json`, including the SHA-256 that every device checks.
3. Commit and push to `main`.

For an update, raise `version` first. If an update asks for more permissions, people are asked again before it opens.
