# tabswitcher

Vertical, keyboard-driven window switcher for macOS (a Contexts-style clone).

## Keys

| Mode | Key | Action |
|---|---|---|
| — | `cmd+tab` (`cmd+shift+tab`) | open, select previous window (last window) |
| hold `cmd` | `tab` / `j` / `↓` | next |
| hold `cmd` | `shift+tab` / `k` / `↑` / `` ` `` | previous |
| hold `cmd` | `i` | pin: stays open after releasing `cmd`; same keys work without `cmd` (`i` again unpins) |
| hold `cmd` / search | `cmd+,` | open config.yaml |
| hold `cmd` | `s` | search mode |
| hold `cmd` / search | `cmd+p` | toggle preview (until `preview:` in the config changes) |
| hold `cmd` / search | `cmd+w` | close selected window (switcher stays open) |
| hold `cmd` / search | `cmd+m` | minimize selected window (switcher stays open) |
| hold `cmd` / search | `cmd+q` | quit selected window's app: asks first, `cmd+q` again quits, any other key cancels (switcher stays open) |
| hold `cmd` | release `cmd`, `return` | switch |
| any | `esc` | cancel |
| search | type | fuzzy filter (app name + title, space-separated terms) |
| search | `cmd`/`ctrl` + `j`/`k`, `ctrl` + `n`/`p`, `↑`/`↓`, `tab` | move |
| search | `return` | switch |
| search | `backspace` (`opt`/`ctrl` = word) | delete |

Clicking a row also switches.

## Config

`~/.config/tabswitcher/config.yaml` (created on first run, re-read when the switcher
opens; a broken file keeps the last good config and logs the error):

```yaml
preview: false        # thumbnail of the selected window (Screen Recording permission)
preview_width: 1100   # points; every window gets the area of a 16:10 window this wide (own panel beside the list)
list_opacity: 0.85    # background only; text stays crisp
accent_color: "#4A4A50"     # selected row (default graphite)
background_color: "#2B2B2E" # panel (default graphite)
preview_opacity: 1.0
max_rows: 12
show_minimized: false
show_hidden: true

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
  next: [cmd+tab, cmd+j, down, ctrl+n, ctrl+j]
  prev: [cmd+shift+tab, cmd+k, "cmd+`", up, ctrl+p, ctrl+k]
  pin: cmd+i
  search: cmd+s
  preview: cmd+p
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
make app SIGN_ID=-          # ad-hoc signing if you have no identity
make icon                   # rebuild Resources/AppIcon.icns from AppIcon.svg (needs rsvg-convert)
.build/release/tabswitcher --list   # print the window list and exit (debug)
.build/release/tabswitcher --demo [query|pin]   # show the panel for 3s (styling)
TABSWITCHER_DEBUG=1 ...     # log slow per-app scans
```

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
