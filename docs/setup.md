# Uncreate+

An independent English-language Studio collaboration plugin and project server based on [Uncreate-roblox](https://github.com/proziom/Uncreate-roblox), revision 47ee310. MIT license. Preview release.

## Update from a previous Plus build

Wait for local edits to sync, save a local copy, disconnect and close Studio. Replace **UncreatePlus.rbxmx** in Studio's local Plugins folder. Keep just one copy. Restart Studio and check the version in Uncreate+ settings. Version 0.1.4 uses protocol 3 and the existing snapshot format. Hosts running a Plus protocol 3 server can keep it running. Keep your project data, keys and saved profiles private.

## Start here on Windows

1. Extract the Windows zip to a writable folder. Keep it together. The host starts **start-server.bat** and leaves its window open. The plugin alone is sufficient for a teammate.
2. Choose Lobby (7888), Main Game (7890) or Chapter 2 (7892). Start the launcher twice for two projects. Pick **This computer only** for a local session, or **Radmin VPN** for trusted teammates. On VPN both users use the host address printed in the console. With the local option use 127.0.0.1 and the selected port.
3. For a fresh install put **UncreatePlus.rbxmx** in Studio's local Plugins folder and reopen Studio. If already installed, do not install another copy. The previous Uncreate can stay installed. Disconnect it before using Plus on the same place.
4. Save your existing work. In Studio open **Plugins → Uncreate+ → Servers**. The host enters the displayed address, a friendly server name, a display name and the Owner value from `data/<project>/keys.local.json`. Allow Studio HTTP and script access for this plugin if prompted. For the first connection use the place containing the authoritative game. Check the preview and confirm upload only if this is the intended server.
5. The friend opens an empty place or saves their work first. Give them the plugin, address and the single Developer key privately. They use their own display name. Check the project and exclusions before confirming replacement. Connecting to an existing project replaces synced content and Terrain inside the configured box, and resets undo history. Wait for Live before editing.
6. The profile is saved on the first successful connection. **Remember key** is optional and stores the key as plain text in local Studio settings. Saved cards remember the display name, server, terrain bounds and exclusions. Connect from the card and review the prompt. Forget removes the stored profile.

## Project safeguards

- If you see **Sync interrupted**, save a separate local copy before reconnecting. Returning from a play test can leave sync off. Check the Live tab before continuing. Cancel a full reload if you have local changes you still need to save.

- Protocol 3 requires the Plus plugin and Plus server together. It does not import the old server database. To migrate, open the desired version of the original project, disconnect legacy sync, save a local copy, then host that place on an empty Plus project. Do not mix project data directories.
- Use only a trusted private network. The server uses plain HTTP, and anyone with a write key can change your project within their role. Developers can edit scripts. User-entered names in history are labels, not verified identities. Never send anyone your keys file or your live data folder. Do not expose ports to the public internet.
- Owner can host, write, take snapshots, back up, restore and release others' locks. Developer can edit scripts, build, lock and update Terrain. Builder can adjust selected spatial, material and physics properties of existing objects, with no create/delete or script edits. Viewer is read-only at the server. All roles can read the synced source.
- **Live → Lock** protects the selected synced object and descendants on the server. A disconnected user's locks expire after about 65 seconds or on normal disconnect. Restarting the server clears locks. Locks do not disable local Studio tools. A rejected edit pauses sync. Save your work locally, resolve the conflict, rejoin and reapply your changes. The outgoing retry queue is in memory only. Do not close Studio with pending edits.
- **Settings** excludes specific top-level trees, e.g. `ReplicatedStorage/Shared,ServerScriptService/Server,StarterPlayerScripts/Client`. Use the actual paths from your Rojo project on every machine. Rules must match the initial host. Do not rename or move trees across these boundaries while synced. Rojo and Plus should never own the same subtree.
- **Update Terrain** sends a manual scan of the host bounds. The automatic sync loop does not monitor voxel changes. **Save Snapshot** compacts changes into a network baseline. **History → Back up now** copies the entire persisted project including newer accepted operations. The server backs up on snapshot and by default every 5 minutes when changed. Backups are on the same disk. Keep separate recovery copies.
- **Restore** needs a solo Owner, current revision and confirmation. A backup is made before replacement. Reconnect for the restored state. Stop editing while joining or restoring. Staging protects against ordinary download failures. A Studio error or interrupted local apply can still leave partial content.
- Object IDs distinguish legitimate same-name siblings. Grouping and moving objects keeps their identity. Duplicating assigns fresh IDs. Existing duplicates are not deleted automatically.

## Advanced

```text
UncreatePlusServer.exe --bind 127.0.0.1 --port 7888 --data data/Lobby --minutes 5 --keep 24
```

The launcher selects the bind address, project and port for you. Double-clicking the EXE alone starts a different default project called Studio. One process per data folder. Backup interval accepts 5 through 10 minutes. Shut down with Ctrl+C.

## Source build

Python 3.12, Lune 0.11.2 for plugin tests, PyInstaller for Windows packaging. The original C server and its protocol tests are legacy v2 code and are not used in the Plus build.

```text
python server/test_plus.py
python tools/test_plus.py
python -m pip install pyinstaller
python -m PyInstaller --clean -y --onefile -n UncreatePlusServer server/plus.py
python tools/package_plus.py
```

Run these commands from the repository root with lune on PATH or set LUNE to its executable. Test projects live in temporary directories. The Studio screenshots under docs use fictional sample data for layout verification.
