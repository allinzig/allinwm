# AllinWM

Small X11 window manager and compositor in one binary.

- `allinwm` — window manager (default). Manages windows on `WM_S0`.
- `allinwm comp` — compositor (separate process). Effects on `_NET_WM_CM_S0`.

Run them as separate processes. Either works without the other. X11 only.

## Install (Linux x86_64 release)

```sh
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh
```

Installs to `~/.local/bin` and writes an X11 session entry. The installer verifies the release SHA256 checksum before installing. You still need the runtime X11/EGL libraries below.

```sh
# specific version
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh -s -- v0.0.5

# custom dir
curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | ALLINWM_INSTALL_DIR="$HOME/bin" sh
```

Uninstall:

```sh
rm -f ~/.local/bin/allinwm ~/.local/share/xsessions/allinwm.desktop
sudo rm -f /usr/share/xsessions/allinwm.desktop
# optional local state/config:
rm -f ~/.config/allinwm/allinwm.toml ~/.config/allinwm/compositor.conf
rm -rf ~/.local/state/allinwm
```

## Build from source

Needs the Zig toolchain pinned by `build.zig.zon`, plus `gcc`, `pkg-config`, and X11/EGL dev libs.

**Arch**
```sh
sudo pacman -S --needed zig gcc pkgconf libxcb xcb-util-keysyms libxkbcommon mesa libdrm xorg-server-xephyr xterm
```

**Debian / Ubuntu**
```sh
sudo apt install gcc pkg-config libxcb1-dev libxcb-keysyms1-dev libxcb-randr0-dev libxcb-xinput-dev \
  libxcb-composite0-dev libxcb-damage0-dev libxcb-xfixes0-dev libxcb-render0-dev \
  libxcb-shape0-dev libxcb-dri3-dev libxcb-present-dev libxkbcommon-dev libxkbcommon-x11-dev \
  libegl1-mesa-dev libgles2-mesa-dev libgbm-dev libdrm-dev xserver-xephyr xterm
# plus the Zig toolchain pinned in build.zig.zon
```

**Fedora**
```sh
sudo dnf install gcc pkgconf-pkg-config libxcb-devel xcb-util-keysyms-devel \
  libxkbcommon-devel libxkbcommon-x11-devel mesa-libEGL-devel mesa-libGLES-devel \
  mesa-libgbm-devel libdrm-devel xorg-x11-server-Xephyr xterm
# plus the Zig toolchain pinned in build.zig.zon
```

Check deps, then try it safely in Xephyr:

```sh
./scripts/preflight.sh
./scripts/try-xephyr.sh
# in another terminal:
DISPLAY=:1 xterm
```

Manual test:

```sh
zig build
Xephyr :1 -screen 1280x720 &
DISPLAY=:1 ./zig-out/bin/allinwm --replace
DISPLAY=:1 ./zig-out/bin/allinwm comp --replace   # optional
```

## Run it for real

- **Display manager:** install `session/allinwm.desktop` and pick “AllinWM” at login. If `allinwm` lives in `~/.local/bin`, use an absolute `Exec`/`TryExec` path (see `install.sh` behavior).
- **startx:** copy/adapt `session/xinitrc.allinwm` to `~/.xinitrc`, then `startx`.
- **Replace current WM (Xfce/MATE/LXQt):** `allinwm --replace` (and optionally `allinwm comp --replace`).
- **Switch back:** log out and pick your old session, or stop the Xephyr/startx session.

AllinWM does not manage autostart. Use `.xinitrc` or your desktop’s autostart settings.

## Keys (Mod4 = Super)

| Key | Action |
|---|---|
| `Mod4+Return` | Open terminal |
| `Mod4+Q` | Close window |
| `Mod4+M` / `Mod4+Shift+M` | Minimize / maximize |
| `Mod4+F` | Fullscreen |
| `Mod4+Tab` / `Mod4+Shift+Tab` | Cycle windows (MRU) |
| `Mod4+1..N` | Switch workspace |
| `Mod4+Shift+1..N` | Move window to workspace |
| `Mod4+Ctrl+Left/Right` | Prev/next workspace |
| `Mod4+Shift+C` | Reload config |
| `Mod4+F1` | Print shortcuts to log |
| `Mod4+Shift+Q` | Quit WM |

Mouse: drag titlebar (or `Mod4`+drag) to move; titlebar buttons minimize/maximize/close.

## Config

Optional. Defaults work with no config file.

- Path: `$XDG_CONFIG_HOME/allinwm/allinwm.toml` (or `~/.config/allinwm/allinwm.toml`).
- Format: TOML, strict validation (unknown/invalid/duplicate keys fail; bad reload keeps the old config).
- Create a starter config: `./scripts/config-init.sh`.

Minimal example:

```toml
[general]
terminal = "xterm -fa Monospace -fs 10"
desktops = 4
default_layout = "dwindle"   # dwindle | monocle | floating
focus_follows_mouse = false
border_width = 0
gap = 0

[binds]
terminal = "Mod4+Return"
close = "Mod4+q"
reload_config = "Mod4+Shift+c"
```

If `[binds]` is present, it replaces the default bind set (include the ones you still want).

Useful `[general]` keys: `terminal`, `launcher_cmd`, `desktops` (1-9), `focus_color`, `normal_color`, `focus_follows_mouse`, `mouse_wheel_desktop_switch`, `border_width`, `gap`/`inner_gap`/`outer_gap`, `default_layout`. Rules use `[[rule]]` (`class`/`instance`/`name`/`type` match; `desktop`/`floating`/`fullscreen`/`sticky`/`opacity` actions). Compositor config is separate: `~/.config/allinwm/compositor.conf` (`SIGHUP` reload).

## Troubleshooting

Logs go to stdout/stderr where you launched `allinwm`.

- **Not starting / blank screen:** confirm you are on X11 (not Wayland); run `./scripts/preflight.sh`.
- **“Another WM is running”:** another WM owns `WM_S0`; use `--replace` or stop it first.
- **`ConnectFailed`:** bad/missing `DISPLAY` or X auth; check `echo $DISPLAY` and run inside an X session.
- **No terminal on Mod4+Return:** install `xterm` or set `[general].terminal`.
- **Config not applied:** check log for `config reload failed; keeping previous config`; fix TOML and press `Mod4+Shift+C`.
- **Compositor fallback:** `DRI3 missing...` means slower `xcb_get_image` path (common in Xephyr).

Restore defaults / uninstall state:

```sh
./scripts/restore-default-config.sh
```

More: [`docs/debugging-and-recovery.md`](docs/debugging-and-recovery.md).

## Limits

- X11 only (no Wayland).
- No keyboard move/resize, no visual Alt-Tab switcher, no workspace names.
- No built-in autostart/session manager.
- Manual monitor layout via `xrandr`/DE tools (RandR events are handled).
- Real X11 desktop session behavior (Xfce/MATE/LXQt, bare metal, hotplug) should be validated on your machine; automated coverage is nested Xephyr suites (`tests/xephyr/run.sh`).
