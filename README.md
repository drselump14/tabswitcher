# tabswitcher

Vertical, keyboard-driven window switcher for macOS (a Contexts-style clone).

![The switcher list with app windows and kitty sessions](docs/screenshot.png)

> [!WARNING]
> tabswitcher uses private macOS APIs (SkyLight and Accessibility internals) to
> see and focus windows on other Spaces. A macOS update can break it.

## Keys

| Mode | Key | Action |
|---|---|---|
| — | `cmd+tab` (`cmd+shift+tab`) | open, select previous window (last window) |
| — | `alt+tab` (`alt+shift+tab`) | same, but only running Claude Code sessions (see below); hold `alt` instead of `cmd` |
| hold `cmd` | `tab` / `j` / `n` / `↓` | next |
| hold `cmd` | `shift+tab` / `k` / `p` / `↑` / `` ` `` | previous |
| hold `cmd` | `i` | pin: stays open after releasing `cmd`; same keys work without `cmd` (`i` again unpins) |
| hold `cmd` / search | `cmd+,` | open config.yaml |
| hold `cmd` | `s` | search mode |
| hold `cmd` / search | `cmd+shift+p` | toggle preview (until `preview:` in the config changes) |
| hold `cmd` / search | `cmd+w` | close selected window (switcher stays open) |
| hold `cmd` / search | `cmd+m` | minimize selected window (switcher stays open) |
| hold `cmd` / search | `cmd+q` | quit selected window's app: asks first, `cmd+q` again quits, any other key cancels (switcher stays open) |
| hold `cmd` | release `cmd`, `return` | switch |
| any | `esc` | cancel |
| search | type | fuzzy filter (app name + title, space-separated terms) |
| search | `cmd`/`ctrl` + `j`/`k`/`n`/`p`, `↑`/`↓`, `tab` | move |
| search | `return` | switch |
| search | `backspace` (`opt`/`ctrl` = word) | delete |

Clicking a row also switches.

kitty windows are titled by what runs in their active tab instead of kitty's own (often fixed) window title: a Claude session's title (see below), a tmux pane's title or command, or the program. The right side reads `kitty · <folder>`, plus `· working` while Claude is busy. Same kitty remote-control setup as the Claude list.

## Claude, Antigravity & opencode sessions (`alt+tab`)

Lists running Claude Code, Antigravity CLI (`agy`), and opencode sessions in kitty, directly or inside tmux. Each row shows the session title, a color-coded badge icon + tag (`agy`, `cwk` for `~/.claude-work`, `cpr` for `~/.claude-personal`, `oc` for opencode), the folder on the right, and `· working` while busy. Claude titles come from `/rename` or your latest message (`~/.claude*/sessions/<pid>.json`); `agy` titles come from `~/.gemini/antigravity-cli/conversation_summaries.db` matched via the process's open `presence/<id>.lock` FD; opencode titles and busy state come from `~/.local/share/opencode/opencode.db` matched by the window's folder. Switching raises the kitty OS window and focuses the right kitty tab. All keys work as in the window list, with `alt` held instead of `cmd`.

The agent list, process names, tags, colors and icons come from the shared `~/.config/agents.json`, with `~/.config/tabswitcher/agents.json` merged on top (same `id` overrides, field by field). Adding an agent of an existing kind is a config edit, and `"exclude": ["id"]` or `"enabled": false` drops one; set `AGENTS_CONFIG` / `AGENTS_LOCAL_CONFIG` to use different files.

kitty needs remote control (`allow_remote_control yes`, `listen_on unix:/tmp/mykitty` in kitty.conf). Every kitty instance's socket matching `claude_kitty_sockets` (default `/tmp/mykitty*`, `/tmp/kitty*`) is asked; a window running a tmux client is looked up on that tmux server. `tabswitcher --claude` prints what it finds. Change the key with `keys.claude_activate` (`[]` turns it off).

A kitty window running `spotify_player` inside tmux is titled Spotify, with a Spotify icon and the current track (`▶ Track • Artists`) on the line below. The track is read from the player's Playback box each time the switcher opens, so it needs that box on screen and a `playback_format` with `{status} {track} • {artists}` on one line.

## Custom kitty window protocol (`user_vars`)

Any script or TUI inside kitty can customize how its window appears in tabswitcher using kitty `user_vars`:

| User var | Effect |
|---|---|
| `tabswitcher_title` | Override the row's main title |
| `tabswitcher_subtitle` | Override the right-hand label |
| `tabswitcher_badge` | Short badge icon + label tag: `k8s` or `k8s:#326CE5` |
| `tabswitcher_icon` | Custom icon: image path (`~/icon.png`), `.app` path, `app:<bundleID>`, SF Symbol (`sf:terminal.fill:#2563EB`), `sketchybar-app-font` (`sbar:whats_app:#25D366`, `sbar:slack:#4A154B`), or Nerd Font (`nf::#25D366`) |

Set via kitty remote control:

```sh
kitty @ set-user-vars tabswitcher_title="Prod DB" tabswitcher_badge="db:#0D9488"
```

Or via OSC 1337 escape sequence (works without remote control CLI):

```sh
printf '\033]1337;SetUserVar=%s=%s\007' tabswitcher_title "$(printf 'Prod DB' | base64)"
```

Clear a variable by setting it to an empty value (`kitty @ set-user-vars tabswitcher_title=`).

## Config

`~/.config/tabswitcher/config.yaml` (created on first run, re-read when the switcher
opens; a broken file keeps the last good config and logs the error):

```yaml
preview: false        # thumbnail of the selected window (Screen Recording permission)
preview_width: 1100   # points; every window gets the area of a 16:10 window this wide (own panel beside the list)
list_opacity: 0.85    # background only; text stays crisp
accent_color: "#2F62D8"     # selected row (default flat blue)
background_color: "#2B2B2E" # panel (default graphite)
preview_opacity: 1.0
max_rows: 12
show_minimized: false
show_hidden: true

icons:                # replace an app's icon: image file, "app:<bundle id>" or "sf:<symbol>:#RRGGBB"
  org.mozilla.firefox: ~/.config/tabswitcher/icons/firefox.png
  mpv: "app:io.mpv"   # no bundle id (Homebrew binary): use the app name

ignore:               # every field given in a rule must match
  - bundle_id: com.apple.finder
  - app: Karabiner-Elements
  - bundle_id: com.google.Chrome
    title: '^DevTools'          # regex on the window title
```

### Key bindings

Override any action under `keys:`; a list replaces that action's defaults, `[]`
disables it. `tabswitcher --keys` prints the effective bindings.

```yaml
keys:
  activate: cmd+tab            # +shift opens from the bottom; releasing cmd switches
  claude_activate: alt+tab     # Claude sessions only; [] = off
  next: [cmd+tab, cmd+j, cmd+n, down, ctrl+n, ctrl+j]
  prev: [cmd+shift+tab, cmd+k, cmd+p, "cmd+`", up, ctrl+p, ctrl+k]
  pin: cmd+i
  search: cmd+s
  preview: cmd+shift+p
  close_window: cmd+w
  minimize_window: cmd+m
  quit_app: cmd+q
  open_config: "cmd+,"
  switch: [return, enter]
  cancel: escape
```

While the list is open the activate modifier is optional, so `cmd+j` also works
as `j` when pinned. In search mode letter keys need their modifier, so plain
typing still filters.

## Build / install

```sh
make install                # builds, signs, copies to /Applications, launches
make app SIGN_ID=<identity> # sign with your own identity (default: ad-hoc)
make icon                   # rebuild Resources/AppIcon.icns from AppIcon.svg (needs rsvg-convert)
.build/release/tabswitcher --list   # print the window list and exit (debug)
.build/release/tabswitcher --demo [query|pin]   # show the panel for 3s (styling)
TABSWITCHER_DEBUG=1 ...     # log slow per-app scans
```

Ad-hoc builds lose the Accessibility grant on every rebuild. To keep it, put
`SIGN_ID := <identity>` in `local.mk` (not tracked).

Needs **Accessibility** permission (keyboard hook, window control). Turn off any
other app's `cmd+tab` (Contexts: Preferences → Switchers) so they don't both grab it.

## How it works

- Window list: Accessibility API per app, plus brute-forced AX element tokens
  (`_AXUIElementCreateWithRemoteToken`) for windows on other Spaces. Scans run on a
  background queue, apps in parallel, so the panel opens from a cached list.
- MRU order: `AXObserver` focus notifications + app activation.
- Focus: `_SLPSSetFrontProcessWithOptions` + synthetic key-window event + `AXRaise`,
  which also jumps to other Spaces.
- Keys: a session `CGEventTap`; the panel is a non-activating `NSPanel`, so
  search typing is captured by the tap and focus never leaves your app.
- Preview: ScreenCaptureKit single-window screenshot, debounced and cached per open.

## License

[MIT](LICENSE)
