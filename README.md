# AllinWM

Modular X11 window manager & compositor (single binary).

- `allinwm` — **window manager** (default). Claims `WM_S0` / manages windows.
- `allinwm comp` — **compositor** (separate process). Claims `_NET_WM_CM_S0` / draws effects.

Run them as **separate processes**. You can use either one without the other.

## Quick install (prebuilt Linux x86_64 release)

```sh
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh
```

Installs the latest `allinwm` binary to `~/.local/bin` (make sure it is on your `PATH`).
The installer also writes an X11 session entry (`allinwm.desktop`) pointing at the installed binary; if it cannot write `/usr/share/xsessions`, it prints the `sudo install ...` command needed for SDDM.
The installer verifies the release SHA256 checksum (`sha256sum` or `shasum`) before installing.
Runtime X11/EGL libraries are still required (see prerequisites below).

```sh
# Install a specific release tag
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh -s -- v0.0.5

# Install to a custom directory
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | ALLINWM_INSTALL_DIR="$HOME/bin" sh
```

### Uninstall (prebuilt install)

```sh
rm -f ~/.local/bin/allinwm
rm -f ~/.local/share/xsessions/allinwm.desktop
sudo rm -f /usr/share/xsessions/allinwm.desktop
# custom dir:
rm -f "$ALLINWM_INSTALL_DIR/allinwm"
```

Remove optional local config/state if you want a clean slate: `rm -f ~/.config/allinwm/config ~/.config/allinwm/compositor.conf` and `rm -rf ~/.local/state/allinwm`.

## Start here

1. Install deps for your distro (below) and run `./scripts/preflight.sh`.
2. Try safely in Xephyr: `./scripts/try-xephyr.sh` (or `zig build run -- --replace` on a test display).
3. Use `Mod4+Return` terminal, `Mod4+Tab` cycle, `Mod4+1..N` workspaces, `Mod4+F1` shortcuts, `Mod4+Shift+Q` quit.
4. Optional config: `./scripts/config-init.sh` then edit `~/.config/allinwm/config`.
5. For real session: log out and pick **AllinWM** (`session/allinwm.desktop`), or run `allinwm --replace` in an existing X11 session.

## Who it’s for

Linux users on X11 who want a small, hackable WM/compositor and are comfortable building from source.

## What it replaces

| Role | Replaces | Can run alongside |
|---|---|---|
| `allinwm` (wm) | your X11 window manager (e.g. xfwm4/openbox/marco) | external compositor like `picom`, or no compositor; DE panels (Xfce4/MATE/LXQt) |
| `allinwm comp` | your X11 compositor (e.g. picom) | other WMs (`xfwm4 --compositor=off`, `marco --no-composite`, `openbox`) or `allinwm` |

X11 only (no Wayland).

## Supported / tested environments

- **Targeted:** X11 sessions with Xfce4, MATE, or LXQt panels; also standalone X11.
- **Compositor fallback:** uses DRI3+EGL when available; falls back to `xcb_get_image` upload when DRI3 is missing (slower, e.g. Xephyr).
- **Distros:** no official packages yet. Use the prebuilt Linux x86_64 release or build from source on Linux distributions that provide the X11/EGL dev libraries below (Arch, Debian/Ubuntu, Fedora tested by package names).

## Verification matrix

Automated nested-Xephyr regression suites (`tests/xephyr/run.sh`) are the verified baseline for this repository:

| Suite | Verified behavior |
|---|---|
| `suite-foundation.sh` | EWMH surface, `WM_STATE`/frame extents/client state, minimize/restore, fullscreen, sticky, hidden/urgent, close |
| `suite-focus.sh` | Focus-stealing prevention, pager activation, urgency clearing, modal transients, focus fallbacks, `WM_HINTS.input` |
| `suite-configure.sh` | Min/max/increment/aspect hints, gravity, off-screen/oversized rescue, tiled configure rejection |
| `suite-docks.sh` | Partial/full struts, per-monitor work area, runtime strut updates, docks above normal windows, removal restore |
| `suite-startup.sh` | Duplicate startup error, failed `--replace` diagnostics, clean quit preservation, recovery after replacement failure, connection-loss exit |
| `suite-randr.sh` | Runtime RandR mode change updates `_NET_WORKAREA`, re-tiles maximized/fullscreen clients, rescues off-screen normal clients, restores mode |
| Existing suites | `suite-lifecycle.sh`, `suite-config.sh`, `suite-dialogs.sh`, `suite-shutdown.sh` |

**Real X11 sessions (Xfce4, MATE, LXQt panels, bare-metal, multi-monitor hotplug): `BLOCKED` in the current nested test environment.** Validate those manually in your own X11 session before treating them as verified.

## Prerequisites (plain language)

You need:
- the toolchain pinned by `build.zig.zon` (build tool) + `gcc` + `pkg-config`
- X11 development libraries (xcb, keysyms, randr, xinput, composite, damage, xfixes, render, shape, dri3, present, xkbcommon)
- EGL/GLES2/GBM/DRM development libraries (for the compositor)
- optional: `Xephyr` for a safe test window, `xterm` for the default terminal shortcut

## Install dependencies (copy-paste)

**Arch Linux**
```sh
sudo pacman -S --needed zig gcc pkgconf libxcb xcb-util-keysyms libxkbcommon mesa libdrm xorg-server-xephyr xterm
```

**Debian / Ubuntu**
```sh
sudo apt install gcc pkg-config libxcb1-dev libxcb-keysyms1-dev libxcb-randr0-dev libxcb-xinput-dev \
  libxcb-composite0-dev libxcb-damage0-dev libxcb-xfixes0-dev libxcb-render0-dev \
  libxcb-shape0-dev libxcb-dri3-dev libxcb-present-dev libxkbcommon-dev libxkbcommon-x11-dev \
  libegl1-mesa-dev libgles2-mesa-dev libgbm-dev libdrm-dev xserver-xephyr xterm
# plus the build toolchain pinned in build.zig.zon
```

**Fedora**
```sh
sudo dnf install gcc pkgconf-pkg-config libxcb-devel xcb-util-keysyms-devel \
  libxcb-devel libxkbcommon-devel libxkbcommon-x11-devel mesa-libEGL-devel \
  mesa-libGLES-devel mesa-libgbm-devel libdrm-devel xorg-x11-server-Xephyr xterm
# plus the build toolchain pinned in build.zig.zon
```

> Package names may vary slightly by distro release. Run the preflight check to confirm.

## Preflight check

```sh
./scripts/preflight.sh
```

It reports missing tools/libraries and exits non-zero with a clear message.

## Build and run (one command try)

Safe test inside Xephyr (builds, starts Xephyr + wm + comp):

```sh
./scripts/try-xephyr.sh
```

Open a client inside it from another terminal:

```sh
DISPLAY=:1 xterm
```

Stop with `Ctrl+C` in the script terminal (closes test session).

## Launch manually (temporary test)

```sh
zig build
Xephyr :1 -screen 1280x720 &
DISPLAY=:1 ./zig-out/bin/allinwm --replace
DISPLAY=:1 ./zig-out/bin/allinwm comp --replace   # optional
DISPLAY=:1 xterm
```

## Use in a real X11 session

- **Standalone (.xinitrc):** copy `session/xinitrc.allinwm` as `~/.xinitrc` (or adapt it), then start with `startx`.
- **With a display manager:** install a session entry to `/usr/share/xsessions/` and select “AllinWM” at login. If `allinwm` is in `~/.local/bin` (not on SDDM's system `PATH`), use an absolute `Exec`/`TryExec` path:
  ```sh
  sudo install -Dm644 /dev/stdin /usr/share/xsessions/allinwm.desktop <<EOF
  [Desktop Entry]
  Name=AllinWM
  Comment=Modular Zig X11 window manager
  Exec=$HOME/.local/bin/allinwm
  TryExec=$HOME/.local/bin/allinwm
  Type=Application
  DesktopNames=AllinWM
  EOF
  ```
  If installed system-wide (e.g. `/usr/local/bin/allinwm`), `session/allinwm.desktop` works as-is.
- **Replace WM inside Xfce:** run `allinwm --replace` (and optionally `allinwm comp --replace`).

## Startup applications

AllinWM does not manage autostart apps itself. Use your session method:

- **.xinitrc:** add commands before/around `exec allinwm` (background them with `&`), e.g. `picom &` or `allinwm comp &`.
- **Xfce/MATE/LXQt session:** use the desktop’s “Startup Applications” / autostart settings.
- **Compositor:** start `allinwm comp --replace &` if you want the built-in compositor. Add `--no-blur`, `--no-shadow`, `--no-animations`, `--no-round-corners`, or `--no-unredirect` to disable effects. Use `--reduced-effects` to disable blur/shadows/animations/rounded corners together while keeping fullscreen unredirect enabled (unless you also pass `--no-unredirect`); individual `--no-*` flags remain independent.

- **Compositor metrics:** `allinwm comp` logs periodic frame metrics; send `SIGUSR1` for an on-demand snapshot (e.g. `pkill -USR1 -x allinwm` while the compositor is running). Metrics include frame/paint/latency min/avg/max, idle no-paint wakes, CPU-time% (process delta / wall delta, one-core basis), and GPU timer stats when supported.

## Switch back

- **Xephyr test:** press `Ctrl+C` in the script terminal, or close the Xephyr window. Your normal desktop is unaffected.
- **startx session:** exit/quit the WM (or end the X session) to return to the TTY.
- **Display manager session:** log out and pick your previous session (Xfce/MATE/LXQt/etc.) at the login screen.

## Safe defaults (no config required)

Works out of the box with no config file. Defaults:
- terminal: `xterm -fa Monospace -fs 10`
- 4 workspaces
- keybinds (Mod4 = Super/Windows key):

| Key | Action |
|---|---|
| `Mod4+Return` | open terminal |
| `Mod4+Q` | close focused window |
| `Mod4+M` | minimize focused window |
| `Mod4+Shift+M` | toggle maximize |
| `Mod4+F` | toggle fullscreen |
| `Mod4+Tab` | cycle windows (MRU) |
| `Mod4+Shift+Tab` | cycle windows backward (MRU) |
| `Mod4+1..N` | switch workspace |
| `Mod4+Shift+1..N` | move focused window to workspace |
| `Mod4+Shift+Q` | quit window manager |
| `Mod4+F1` | show shortcuts in log |
| `Mod4+Shift+C` | reload config |

## Common actions menu

```sh
./scripts/menu.sh
```

## Keyboard shortcuts

Mod4 = Super/Windows key.

### Complete list

| Shortcut | Action | Notes |
|---|---|---|
| `Mod4+Return` | Open terminal | Runs configured `terminal` command (`xterm -fa Monospace -fs 10` by default) |
| `Mod4+Q` | Close focused window | Sends `WM_DELETE_WINDOW` when supported, else kills client |
| `Mod4+M` | Minimize focused window | Toggles hidden state |
| `Mod4+Shift+M` | Maximize focused window | Toggle maximized state |
| `Mod4+F` | Toggle fullscreen | Fullscreen on/off for focused window |
| `Mod4+Tab` | Cycle windows | MRU (most-recently-used) on current desktop |
| `Mod4+Shift+Tab` | Cycle windows backward | MRU reverse on current desktop |
| `Mod4+1..N` | Switch to workspace N | `N` = configured `desktops` (default 4, max 9) |
| `Mod4+Shift+1..N` | Move focused window to workspace N | Moves window and follows normal focus rules |
| `Mod4+Ctrl+Right` | Next workspace | Wrap-around |
| `Mod4+Ctrl+Left` | Previous workspace | Wrap-around |
| `Mod4+Ctrl+Shift+Right` | Move focused window to next workspace | Wrap-around |
| `Mod4+Ctrl+Shift+Left` | Move focused window to previous workspace | Wrap-around |
| `Mod4+Shift+Q` | Quit window manager | Exits `allinwm` (wm role) |
| `Mod4+F1` | Show shortcuts in log | Prints shortcut list to wm log output |
| `Mod4+Shift+C` | Reload config | Reloads `$XDG_CONFIG_HOME/allinwm/config` (or `~/.config/allinwm/config`) |

### Mouse

| Action | Result |
|---|---|
| Drag titlebar | Move window |
| `Mod4` + drag client area | Move window |
| Click red button (right) | Close |
| Click yellow button (middle) | Minimize |
| Click green button (left area of buttons) | Maximize toggle |

### Printable cheat sheet

```text
AllinWM shortcuts (Mod4 = Super)

Mod4+Return      Open terminal
Mod4+Q           Close focused window
Mod4+M           Minimize focused window
Mod4+Shift+M     Maximize focused window
Mod4+F           Toggle fullscreen
Mod4+Tab         Cycle windows (MRU)
Mod4+Shift+Tab   Cycle windows backward (MRU)
Mod4+1..N        Switch workspace 1..N
Mod4+Shift+1..N  Move focused window to workspace 1..N
Mod4+Ctrl+Right  Next workspace (wrap)
Mod4+Ctrl+Left   Previous workspace (wrap)
Mod4+Ctrl+Shift+Right  Move window to next workspace (wrap)
Mod4+Ctrl+Shift+Left   Move window to previous workspace (wrap)
Mod4+Shift+Q     Quit window manager
Mod4+F1          Show shortcuts in log
Mod4+Shift+C     Reload config

Mouse: drag titlebar (or Mod4 + drag anywhere) = move
       titlebar buttons = minimize / maximize / close
```

### Discoverable inside the running environment

Press `Mod4+F1` while AllinWM is running. The shortcut list is printed to the wm log (stdout/stderr where you launched it).

### Current shortcut limitations

- No keybind for move/resize by keyboard yet (bindings can be configured, but move/resize actions are planned for Slice B).
- Focus follows the managed focus model (click/focus handling is basic; MRU cycle available; optional `focus_follows_mouse=`).
- Alt-Tab style visual switcher is not implemented (cycle is MRU only).

## Configuration

### Location

AllinWM reads config on startup:

1. `$XDG_CONFIG_HOME/allinwm/config` (if `XDG_CONFIG_HOME` is set)
2. otherwise `~/.config/allinwm/config`

Missing file is OK — built-in defaults are used.

### Format

- One setting per line: `key=value`
- Lines starting with `#` are comments
- Empty lines ignored
- Unknown keys are ignored but logged with file + line number
- Invalid/empty values fall back to defaults (logged)

### Supported options

| Key | Default | Description | Example |
|---|---|---|---|
| `terminal` | `xterm -fa Monospace -fs 10` | Command launched by `Mod4+Return`. Runs via shell as `<terminal> &`. | `terminal=alacritty` |
| `desktops` | `4` | Number of workspaces (1-9). Applied immediately on reload. | `desktops=6` |
| `focus_color` | `4a90d9` | Focused frame color (hex RGB). | `focus_color=#4a90d9` |
| `normal_color` | `2d2d2d` | Unfocused frame color (hex RGB). | `normal_color=#2d2d2d` |
| `focus_follows_mouse` | `false` | Focus window on mouse enter (`true/false`). | `focus_follows_mouse=true` |
| `border_width` | `0` | Window/frame border width in pixels (0-32). | `border_width=2` |
| `gap` | `0` | Outer work-area gap in pixels (0-64). Insets usable work area; does not affect docks/struts. | `gap=8` |
| `snap_gap` | `0` | Extra gap applied to snap/max layout actions (0-64). | `snap_gap=8` |
| `bind_<action>` | (built-in defaults) | Keybinding as `Modifier+...+Key` (e.g. `Mod4+Return`, `Mod4+Shift+q`). Supported modifiers: `Mod4`/`Super`/`Win`, `Shift`, `Control`/`Ctrl`, `Mod1`/`Alt`, `Mod5`. Actions: `terminal`, `close`, `quit`, `minimize`, `toggle_maximize`, `fullscreen`, `cycle_next`, `cycle_prev`, `show_shortcuts`, `reload_config`, `ws_1`..`ws_9`, `move_to_ws_1`..`move_to_ws_9`, `ws_next`, `ws_prev`, `move_to_ws_next`, `move_to_ws_prev` `snap_left`, `snap_right`, `snap_top`, `snap_bottom`, `snap_max`, `snap_cycle`. Invalid/conflicting bindings are logged and the previous binding is kept. | `bind_terminal=Mod4+Return` |
| `rule=` | (none) | Per-window rule (`class`/`instance`/`name`/`type` match; `desktop`/`fullscreen`/`borderless`/`skip_focus`/`opacity`/`sticky` actions). First match wins per field. `type` is one of `normal,dock,desktop,notification,splash,dialog`. | `rule=class=Firefox desktop=2` |

### Defaults (when omitted)

If a key is missing or config file is absent, AllinWM uses built-in defaults. You only need to set values you want to change.

### Example config

Full sample:

```ini
# AllinWM config
# Location: $XDG_CONFIG_HOME/allinwm/config  (or ~/.config/allinwm/config)
#
# Format: key=value
# - Lines starting with # are comments
# - Empty lines ignored
# - Unknown keys are ignored (logged with file:line on startup)
# - Missing file = built-in defaults

# Terminal command used by Mod4+Return (or bind_terminal).
# Runs via shell as: <terminal> &
# Default: xterm -fa Monospace -fs 10
terminal=xterm -fa Monospace -fs 10

# Workspaces (1-9). Affects which ws_* bindings are active.
desktops=4

# Optional keybindings (defaults shown). Mod4 = Super/Windows key.
# bind_terminal=Mod4+Return
# bind_close=Mod4+q
# bind_minimize=Mod4+m
# bind_toggle_maximize=Mod4+Shift+m
# bind_fullscreen=Mod4+f
# bind_cycle_next=Mod4+Tab
# bind_cycle_prev=Mod4+Shift+Tab
# bind_show_shortcuts=Mod4+F1
# bind_reload_config=Mod4+Shift+c
# bind_ws_next=Mod4+Control+Right
# bind_ws_prev=Mod4+Control+Left
# bind_move_to_ws_next=Mod4+Control+Shift+Right
# bind_move_to_ws_prev=Mod4+Control+Shift+Left
# bind_quit=Mod4+Shift+q
# bind_ws_1=Mod4+1
# bind_move_to_ws_1=Mod4+Shift+1
```

More examples:

```ini
# Alacritty
terminal=alacritty
```

```ini
# Kitty
terminal=kitty
```

```ini
# GNOME Terminal
terminal=gnome-terminal
```

### Template / guided setup

Create the config:

```sh
mkdir -p ~/.config/allinwm
cat > ~/.config/allinwm/config << 'CFG'
# AllinWM config
# Terminal command used by Mod4+Return (runs via: <terminal> &)
terminal=xterm -fa Monospace -fs 10
CFG
```

Or generate one interactively:

```sh
./scripts/config-init.sh
```

### Reload after editing

- Press `Mod4+Shift+C` (or your configured `bind_reload_config`) to reload config while wm is running.
- Reload re-reads the config file, reapplies keybindings (grabs/ungrabs as needed), and applies desktop/color/border changes.
- Invalid bindings are logged with `config <path>:<line>: ...` and the previous/default binding is kept (no crash/partial apply).
- Or restart the wm.
- Check the wm log for `config reloaded (...)` or `config ...:LINE:` warnings.

### Validation and errors

On startup, config problems are reported in the wm log with location:

- unknown key: `config /path/config:LINE: unknown key (supported: terminal=, desktops=, focus_color=, normal_color=, focus_follows_mouse=, border_width=): ...`
- empty terminal value: `config /path/config:LINE: terminal is empty, using default`

Startup continues with defaults for invalid/missing values.

## Common tasks

### Move focus between windows
- Use `Mod4+Tab` / `Mod4+Shift+Tab` to cycle windows (MRU, current desktop).
- Clicking a window also focuses it (basic focus handling).
- Optional: set `focus_follows_mouse=true` in config.

### Move windows between workspaces
- `Mod4+Shift+1..N` moves the focused window to workspace N.
- You can also use EWMH-aware tools that set `_NET_WM_DESKTOP`.

### Resize and rearrange windows
- Drag the titlebar, or hold `Mod4` and drag anywhere in a window, to move.
- Titlebar buttons / `Mod4+Shift+M` toggle maximize; `Mod4+F` toggles fullscreen.
- Keyboard resize/rearrange is not implemented yet.

### Open applications and terminals
- `Mod4+Return` opens the configured terminal.
- Launch other apps from that terminal (e.g. `firefox &`).

### Workspaces
- 4 workspaces by default; set `desktops=` (1-9) in config.
- Switch with `Mod4+1..N`, move windows with `Mod4+Shift+1..N`.
- Workspace naming is not implemented yet.

### Monitors / multi-display
- RandR monitors are detected at startup and screen-change events.
- `_NET_WORKAREA` is recomputed after runtime RandR changes; maximized/fullscreen clients re-tile and normal clients that end up off-screen are rescued into the monitor work area.
- Monitor primary selection uses the RandR primary output when available, with a sensible fallback for single-output Xephyr setups.
- Manual monitor layout controls are not implemented; use your desktop's display settings or `xrandr` to change modes/layout.

### Animations / blur (compositor)
- The compositor (`allinwm comp`) includes animations, blur, shadows, and rounded corners.
- Disable effects with `--no-animations`, `--no-blur`, `--no-shadow`, `--no-round-corners`, or `--no-unredirect`, or use `--reduced-effects` for the non-unredirect visual effects (blur/shadows/animations/rounded corners).
- Live reload: edit `~/.config/allinwm/compositor.conf` (or `$XDG_CONFIG_HOME/allinwm/compositor.conf`) and send `SIGHUP` to `allinwm comp` (or update `_ALLINWM_CONFIG_STATUS` on the root window). Runtime flags keep precedence over config values.
- `_ALLINWM_*` X11 properties exist as optional hints (advanced/integration use).

## Implemented X11 behavior notes

### Focus, dialogs, and urgency
- Focus-stealing prevention blocks background `_NET_ACTIVE_WINDOW` source-1 requests unless the request carries a fresh user timestamp; pager/source-2 activation is allowed. Denied requests mark the client urgent/demands-attention instead of stealing focus.
- Explicit `_NET_WM_STATE_MODAL` transients block their transient ancestors; closing the modal restores parent focus. Non-modal transient dialogs do not block their parent.
- Transient dialogs are centered over their parent and clamped to the parent's monitor work area; other dialogs are centered in the active work area.
- `WM_HINTS.input` is honored: no-input clients without `WM_TAKE_FOCUS` do not receive X input focus, while clients using `WM_TAKE_FOCUS` receive the focus message instead of direct input focus.
- Urgent/attention windows use the warning frame color; focusing the client clears urgency.

### Size hints, configure requests, and geometry
- Min/max size, resize increments, aspect ratio, and window gravity hints are enforced on configure requests and rescues.
- Framed client configure coordinates are interpreted as frame position; off-screen or oversized geometry is clamped/rescued inside the monitor work area.
- Maximized/fullscreen clients ignore conflicting client geometry requests and follow their monitor/work area.

### Docks, struts, and work area
- `_NET_WM_STRUT` and `_NET_WM_STRUT_PARTIAL` are read from dock windows, including runtime property changes and dock removal.
- Partial struts only reduce the work area of monitors whose edge range they overlap. Docks stay above normal windows and are sticky/unfocused.

### Startup, replacement, and shutdown
- Starting `allinwm` without `--replace` while another WM owns `WM_S0` exits nonzero with an actionable message.
- `--replace` claims `WM_S0` and waits briefly for `SubstructureRedirect`. If that fails, `allinwm` logs the denial clearly and exits nonzero.
- X11 selection ownership belongs to the requesting client, so a failed `--replace` cannot restore another WM's previous `WM_S0` ownership. On failure `allinwm` explicitly releases `WM_S0` to unowned; restart the previous WM or stop the blocking WM and start `allinwm` again.
- On X connection loss, `allinwm` logs a recovery hint, exits nonzero without hanging or spinning, and skips cleanup when the connection is gone.

## Quick first-launch walkthrough

1. Run `./scripts/preflight.sh` and install anything missing.
2. Run `./scripts/try-xephyr.sh`.
3. In another terminal: `DISPLAY=:1 xterm`.
4. Try `Mod4+Return` (terminal), `Mod4+Tab` (cycle), `Mod4+1..N` (workspaces), `Mod4+Shift+1..N` (move window), `Mod4+Q` (close).
5. Press `Ctrl+C` in the script terminal to exit the test.
6. When ready, create `~/.config/allinwm/config` (see Configuration) and set `terminal=`.

## Troubleshooting

See also: [`docs/debugging-and-recovery.md`](docs/debugging-and-recovery.md) for safe Xephyr testing, real-session diagnostics, recovery, and uninstall details.

### Logs

AllinWM logs to stdout/stderr (where you launched it).

- **startx / .xinitrc:** logs appear on the TTY or in your X session log (depends on setup). Redirect manually if needed:
  ```sh
  allinwm --replace >> ~/.local/state/allinwm.log 2>&1
  ```
- **Xephyr test:** logs appear in the terminal running `./scripts/try-xephyr.sh`.
- **Display manager:** check your session logs (distro-specific), e.g. `~/.xsession-errors` or `journalctl --user -b`.

Look for lines like `info: ...`, `warn: ...`, `error: ...`.

### Common problems

#### Blank screen / failed startup

- Confirm you are on an **X11** session (not Wayland).
- Run preflight: `./scripts/preflight.sh`
- Test safely in Xephyr:
  ```sh
  ./scripts/try-xephyr.sh
  DISPLAY=:1 xterm
  ```
- If using real X session, make sure no other WM owns `WM_S0`.
- Check logs for `ConnectFailed`, `WmAlreadyRunning`, or missing library errors.

#### "error: wm exiting: ConnectFailed"
No X display. Set `DISPLAY` or run inside X/Xephyr.

#### "Another WM is running" / cannot claim selection
Another WM/compositor owns the selection. Stop it or use `--replace`. If `--replace` itself fails, another WM still owns the screen (for example one refusing replacement); check the log for `SubstructureRedirect denied` and stop the blocking WM first. A failed replace leaves `WM_S0` unowned because the previous owner cannot be restored from another client's connection.

#### Xephyr / session auth issues
- If `Xephyr` or `allinwm` cannot open the display, confirm `DISPLAY` and `XAUTHORITY` point to the active X session (SDDM/lightdm may use a temp auth file). The `allinwm-session` wrapper syncs the active auth cookie into `~/.Xauthority`; for manual tests export the same `XAUTHORITY` you used for the running X server.
- Safe nested test: `Xephyr :1 -screen 1280x720 -ac &` then `DISPLAY=:1 ./zig-out/bin/allinwm --replace`.

#### Compositor fallback / no DRI3
- `allinwm comp` prefers DRI3+EGL and falls back to `xcb_get_image` upload when DRI3 is unavailable (slower, common in Xephyr). Look for `using DRI3 zero-copy` or `DRI3 unavailable` in logs.
- If effects are unstable, start with `allinwm comp --replace --reduced-effects` or disable specific effects (`--no-blur --no-shadow --no-animations --no-round-corners --no-unredirect`).

#### X connection lost
If the X server/session dies, `allinwm` exits nonzero with `X connection lost` / `check the X server and rerun allinwm`. Start a new X session and relaunch it.

#### No terminal opens on Mod4+Return
- Install `xterm`, or set `terminal=` in `~/.config/allinwm/config`.
- Reload config with `Mod4+Shift+C` after editing.
- Check log for config warnings.

#### Config change not applied
- Config is loaded at startup. After editing, press `Mod4+Shift+C` to reload.
- Check logs for `config /path:LINE: ...` warnings.
- Invalid/unknown values are ignored; defaults remain.

#### Compositor warning: "DRI3 missing..."
Expected on Xephyr/systems without DRI3. AllinWM comp falls back to `xcb_get_image` upload (slower).

### Capture diagnostics for a bug report

Include:
1. What you expected / what happened.
2. How you launched it (Xephyr/startx/display manager) and command used.
3. Distro + X11/DE details:
   ```sh
   uname -a
   echo "$XDG_SESSION_TYPE $DESKTOP_SESSION"
   ```
4. Relevant log lines (copy from terminal/session log).
5. Config (if any): `~/.config/allinwm/config`
6. Build info: `git rev-parse --short HEAD` and whether `zig build test` passes.

Report bugs with the info above in the project issue tracker (use the bug report template). See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the contributor/test workflow.

### Restore defaults

```sh
./scripts/restore-default-config.sh
```

Or remove `~/.config/allinwm/config` manually. Then reload (`Mod4+Shift+C`) or restart.

### Exit / restart

- `Mod4+Shift+Q` — quit wm.
- In Xephyr test, `Ctrl+C` in the script terminal stops the test.
- In a display manager session, log out to return to session chooser.

## Known limitations (current)

### Platform
- X11 only (no Wayland).
- No official distro packages; use the prebuilt Linux x86_64 release or build from source.
- Real-session behavior depends on X11/DE setup; Xephyr is the safest test.

### Window manager
- No configurable keybinds (keybinds are fixed; some behavior is configurable).
- No keyboard window move/resize/rearrange.
- Workspace count is configurable (1-9) but workspaces cannot be named dynamically.
- Focus handling covers activation requests, modality, urgency, and input hints; optional `focus_follows_mouse=` remains basic.
- No window rules.
- Frame/titlebar is minimal (no title text/font rendering).
- Config supports `terminal=`, `desktops=`, `focus_color=`, `normal_color=`, `focus_follows_mouse=`, `border_width=` only.

### Compositor
- Effect toggles are CLI flags (`--no-blur`, `--no-shadow`, `--no-animations`, `--no-round-corners`, `--no-unredirect`, `--reduced-effects`). `--reduced-effects` is equivalent to `--no-blur --no-shadow --no-animations --no-round-corners` and does not disable unredirect; explicit `--no-*` flags also work independently.
- Optional compositor config file: `XDG_CONFIG_HOME/allinwm/compositor.conf` or `~/.config/allinwm/compositor.conf` (`blur=`, `shadow=`, `animations=`, `round_corners=`, `unredirect=`, `corner_radius=`). CLI flags override config values. Reload with `SIGHUP` or by updating root `_ALLINWM_CONFIG_STATUS`; invalid values warn and keep previous values.
- `SIGUSR1` logs an immediate compositor metrics snapshot (frame/paint/latency/CPU/GPU-availability counters); periodic summaries also log during runtime.
- DRI3 texture import path is preferred; without DRI3 falls back to `xcb_get_image` upload (slower).
- Blur is a simple whole-scene blur path (not per-region masked).
- Visual output may vary by GPU/driver; runtime verification is needed. Real-workload verification matrix: `docs/plans/comp-first-class-product.md` (Slice 5).

### Configuration / UX
- No GUI settings app (menu script provides common actions).
- Config reload applies supported values, including desktop count and key grabs; windows on removed desktops move to the last remaining desktop.
- Config reload is manual (`Mod4+Shift+C`); no file-watch auto reload.
- No desktop notifications for config errors (errors go to logs).
