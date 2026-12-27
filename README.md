# Devyard

Previously called Mac Monitor.

A small native Mac app that shows why your Mac is slow or full, and lets you do something about it.

## What it does

| Page | What you can do |
|---|---|
| **Running** | See apps, background and system processes with CPU and memory. Stop the ones that are safe to stop. Free memory by quitting apps. |
| **Storage** | See which folders are large, each marked *safe to delete*, *check first* or *do not delete*. Move files to the Trash. |
| **Brew tools** | See Homebrew installs, which ones nothing depends on, and uninstall them. |
| **MCP** | See the MCP servers of your AI apps. Add, edit, rename, delete, test, sign in, and copy a server from one app to another. |
| **CLI** | See command-line tools and where each came from (npm, Homebrew or another installer). |
| **Git** | Your repositories with changed and unpushed work, and the accounts on this Mac (names only, never passwords or tokens) |

It also has a small always-on-top widget and a menu bar item.

MCP settings are read from Claude Code, Claude Desktop, Codex, OpenCode, Kilo, VS Code, Cursor and Gemini CLI when they are installed.

## Screenshots

Taken with sample data.

**Running**: what is using your Mac, with a Stop button

<img src="docs/screenshots/running.png" alt="Running apps with CPU, memory and Stop buttons" width="720">

**Storage**: large folders, and whether they are safe to delete

<img src="docs/screenshots/storage.png" alt="Folders with sizes and safety labels" width="720">

**MCP**: the servers of your AI apps

<img src="docs/screenshots/mcp.png" alt="MCP servers with sign-in status, Test and Connect" width="720">

**Brew tools**: what nothing depends on

<img src="docs/screenshots/brew.png" alt="Homebrew installs with sizes and uninstall buttons" width="720">

**CLI**: command-line tools and where they came from

<img src="docs/screenshots/cli.png" alt="Command-line tools marked npm, Brew or Other" width="720">

**Widget**: stays on top of other windows

<img src="docs/screenshots/widget.png" alt="Widget with rings for memory, disk and load" width="248">

## Install

You need macOS 15 or later. Xcode is not needed.

**1. Install Apple's Command Line Tools** (skip this if you already have them). Open Terminal and run:

```sh
xcode-select --install
```

**2. Download the project:**

```sh
git clone https://github.com/appskyfree/macmonitor.git
cd macmonitor
```

No Git? Press **Code → Download ZIP** on GitHub, unzip it, and `cd` into the folder.

**3. Build and install:**

```sh
sh build.sh
```

It takes a minute or two and ends with `Installed /Applications/Devyard.app`.

**4. Open it:**

```sh
open "/Applications/Devyard.app"
```

To start it when you log in, use the menu bar icon → **Open at login**.

### Update

Quit the app, then run:

```sh
git pull
sh build.sh
```

The app is signed only on your own machine, so macOS asks for folder permissions again after you rebuild it.

### Uninstall

Turn off **Open at login** if you turned it on, quit the app, and move `/Applications/Devyard.app` to the Trash.

### Tests

```sh
sh test.sh
```

## Release

To make a signed and notarized download, create a **Developer ID Application** certificate, save a notarization sign-in as `appnotary` with `xcrun notarytool store-credentials`, then run `sh release.sh`.

## Safety

This app can stop processes, move files to the Trash, uninstall tools and change the settings files of other apps. Read what a confirmation says before you accept it.

- Deleted files go to the Trash. Uninstalled tools must be installed again.
- Before changing an MCP settings file, the app keeps one backup beside it (`.macmonitor-backup`). The next change replaces that backup. Rewriting a JSON settings file removes its comments.
- Copying an MCP server copies its saved keys into the other app's settings file.
- **Test** contacts an online server with its saved headers, or runs a local server's command.
- The app sends no analytics and has no server of its own.

## Licence

[MIT](LICENSE)

Made by Sky Free Research Solutions LLC. Product names belong to their owners. This project is not affiliated with them.
