# ServeIt

A small macOS app for serving folders as local websites. Each row is one web server with its own port and an on/off switch. Under the hood it runs Python's `http.server`. Claude can register the sites it makes, and ServeIt can tell you when a site in one of your git repositories changes.

![ServeIt running two servers, with the pages open in a browser](docs/example.png)

## Features

- One switch per server to start and stop it
- Ports assigned automatically, so several servers can run side by side
- Open any running server in your browser with one click
- Favorites that are always on, at the same address every time
- A list of sites registered by Claude, cleared after a day unless you star them
- An alert in the menu bar when a site changed in git recently, which you can turn off
- Live console logs for each server, in a tabbed Logs window
- A menu bar item to control servers while the window is closed

## Quick start

Requires macOS 13 or newer and Apple's Command Line Tools (`xcode-select --install`).

```bash
./build.sh
open build/ServeIt.app
```

Then click **Add New Server**, choose a folder, flip the switch on, and click **Open in Browser**.

## Connect Claude

ServeIt includes an MCP server with two tools: `register_site` serves a folder or page and returns its URL, and `list_sites` lists what ServeIt has. Choose **Copy Claude Setup Command** from the menu bar item and run it in Terminal once. It looks like this:

```bash
claude mcp add --scope user serveit -- /Applications/ServeIt.app/Contents/MacOS/ServeIt mcp
```

New Claude Code sessions then register the websites they make. If ServeIt is closed, it opens in the background. Move the app to its permanent place first, because the command contains its path.

## Watch for changes

Click **Choose Folder to Watch…** at the bottom of the window. Once a minute, ServeIt looks through every git repository up to four folders below it for web files that changed recently, committed or not. A folder counts as a site if it has an `index.html` that works without a build step. It only reads.

## Documentation

The full getting-started guide is in [docs/index.html](docs/index.html). It covers setup, every control in the window, the menu bar item, logs, and troubleshooting.

GitHub shows that file as source, so open it locally to read it:

```bash
open docs/index.html
```

Or serve the `docs` folder with ServeIt itself, as in the screenshot above.

## Project layout

| Path | Purpose |
| --- | --- |
| `Sources/ServeIt/` | SwiftUI app source |
| `Sources/ServeItCore/` | List model, git scanner and MCP server, without any UI |
| `Tests/` | Tests for the core: `swift test` (needs Xcode) |
| `Resources/` | `Info.plist` and the app icon |
| `scripts/make-icon.sh` | Regenerates the app icon |
| `build.sh` | Builds and packages `build/ServeIt.app` |
| `docs/` | Getting-started guide and screenshot |

## Notes

- Servers listen on `127.0.0.1` only, so they are not reachable from other devices on your network.
- Quitting ServeIt stops all of its servers. Favorites and sites from Claude start again when it opens; servers you added by hand start switched off.
- Removing or clearing a site only takes it off the list. ServeIt never changes or deletes your files.
- Claude reaches the app through a socket in `~/Library/Application Support/ServeIt` that only your user account can open.
- This is a development server. Don't use it to host a public site.

## License

See [LICENSE](LICENSE).
