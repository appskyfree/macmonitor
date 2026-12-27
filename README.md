# Mac Monitor

A small native Mac app that shows why your Mac is slow or full, and lets you do something about it.

## What it does

| Page | What you can do |
|---|---|
| **Running** | See apps, background and system processes with CPU and memory. Stop the ones that are safe to stop. Free memory by quitting apps. |
| **Storage** | See which folders are large, each marked *safe to delete*, *check first* or *do not delete*. Move files to the Trash. |
| **Brew tools** | See Homebrew installs, which ones nothing depends on, and uninstall them. |
| **MCP** | See the MCP servers of your AI apps. Add, edit, rename, delete, test, sign in, and copy a server from one app to another. |
| **CLI** | See command-line tools and where each came from (npm, Homebrew or another installer). |

It also has a small always-on-top widget and a menu bar item.

MCP settings are read from Claude Code, Claude Desktop, Codex, OpenCode, Kilo, VS Code, Cursor and Gemini CLI when they are installed.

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

It takes a minute or two and ends with `Installed /Applications/Mac Monitor.app`.

**4. Open it:**

```sh
open "/Applications/Mac Monitor.app"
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

Turn off **Open at login** if you turned it on, quit the app, and move `/Applications/Mac Monitor.app` to the Trash.

### Tests

```sh
sh test.sh
```

## Safety

This app can stop processes, move files to the Trash, uninstall tools and change the settings files of other apps. Read what a confirmation says before you accept it.

- Deleted files go to the Trash. Uninstalled tools must be installed again.
- Before changing an MCP settings file, the app keeps one backup beside it (`.macmonitor-backup`). The next change replaces that backup. Rewriting a JSON settings file removes its comments.
- Copying an MCP server copies its saved keys into the other app's settings file.
- **Test** contacts an online server with its saved headers, or runs a local server's command.
- The app sends no analytics and has no server of its own.

## Licence

[MIT](LICENSE)

Product names belong to their owners. This project is not affiliated with them.
