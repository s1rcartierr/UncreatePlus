<p align="center">
  <img src="docs/cover.png" width="100%" alt="Uncreate+ — Build together in Roblox Studio.">
</p>

<p align="center">
  <strong>Self-hosted collaboration for Roblox Studio</strong><br>
  <a href="docs/setup.md">Setup guide</a> ·
  <a href="#working-together">Features</a> ·
  <a href="#build-and-test">Build from source</a> ·
  <a href="#support">Support</a> ·
  <a href="LICENSE">MIT license</a>
</p>

Edit the same place with a small team. One person runs the server. Everyone works inside Roblox Studio, sees teammates' cameras and edits parts and Luau scripts together.

Uncreate+ is an independent fork of [proziom/Uncreate-roblox](https://github.com/proziom/Uncreate-roblox). This preview uses **protocol 3**. Use the Plus plugin and server together.

## Inside Studio

| Connect | History & backups |
| :---: | :---: |
| ![Connection form](docs/form.png) | ![Change list and restore controls](docs/demoHistory.png) |

Captured in Studio with sample profiles and activity.

## Quick start

| Download | Who needs it | What's inside |
| --- | --- | --- |
| [UncreatePlus-Windows.zip](https://github.com/s1rcartierr/UncreatePlus/releases/latest/download/UncreatePlus-Windows.zip) | Host | Launcher, Windows server and Studio plugin |
| [UncreatePlus-Friend.zip](https://github.com/s1rcartierr/UncreatePlus/releases/latest/download/UncreatePlus-Friend.zip) | Collaborator | Studio plugin and setup guide |

Use the archives attached to a release, or [build them locally](#build-and-test). GitHub's **Download ZIP** contains the source tree.

1. **Host** — Extract the Windows archive and run `start-server.bat`. Choose a project and a private network. Keep the console open.
2. **Everyone** — Install `UncreatePlus.rbxmx` in the local Studio Plugins folder and reopen Studio. Open **Plugins → Uncreate+ → Servers**.
3. **Host** — Enter the printed address and your Owner key. On an empty server, check the project name and confirm the initial upload from your authoritative place.
4. **Collaborators** — Use the host address and the single role key shared with you. Start in an empty place or save your work before confirming the download.

> [!WARNING]
> Joining an existing project replaces synced content in the open place and resets undo history. Use a trusted private network. The built-in server uses plain HTTP. Keep the Owner key and the project data directory private.

## Working together

- **Saved servers** — Return to a project from a saved card. Storing the access key locally is optional.
- **Live editing** — Move grouped parts and scripts while preserving their identities. Retry interrupted operations without replaying accepted changes.
- **Object locks** — Reserve a model and its descendants while you work. Choose Owner, Developer, Builder or Viewer access for each collaborator.
- **History and recovery** — See who changed what, take an on-demand backup or restore a previous revision. Changed projects back up every five minutes by default.
- **Rojo coexistence** — Exclude top-level source trees that Rojo manages. Use the same exclusions on every machine.

Read the [setup guide](docs/setup.md) for role limits, snapshots, Terrain, recovery and migration from the original server.

## Build and test

Use Windows, Python 3.12 and [Lune 0.11.2](https://github.com/lune-org/lune/releases/tag/v0.11.2) on PATH.

```powershell
python server/test_plus.py
python tools/test_plus.py
python -m pip install "pyinstaller>=6.10,<7"
python -m PyInstaller --clean -y --onefile -n UncreatePlusServer server/plus.py
python tools/package_plus.py
```

Find the resulting archives in `dist/`. The server and mocked Studio tests use temporary projects on loopback. A real team session still needs testing on the target network.

## Support

Have a question about Uncreate+ or need help getting started? Message me on Discord at **`6ircartier`**.

## Credits

Based on [Uncreate-roblox at 47ee310](https://github.com/proziom/Uncreate-roblox/tree/47ee310) by its contributors. Maintained independently by [s1rcartierr](https://github.com/s1rcartierr). Released under the [MIT license](LICENSE).
