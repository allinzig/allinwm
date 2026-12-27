# AllinWM

Modular X11 window manager & compositor (single binary).

- `allinwm wm` — X11 window manager (libxcb). Works standalone or alongside external compositors (picom) and DE panels (Xfce4/MATE/LXQt).
- `allinwm comp` — X11 compositor (XComposite/XDamage/XRender/DRI3+EGL). Runs independently; works with other WMs too.

## Build

Requires libxcb (+ xcb-composite/damage/xfixes/render/shape/dri3/present) and EGL/GLESv2.

```sh
zig build test
zig build
```

## Try

```sh
Xephyr :1 -screen 1280x720 &
DISPLAY=:1 ./zig-out/bin/allinwm wm --replace
DISPLAY=:1 ./zig-out/bin/allinwm comp --replace
DISPLAY=:1 xterm   # in another shell
```

Keybinds: `Mod4+Return` (terminal), `Mod4+Q` (close), `Mod4+M` (minimize), `Mod4+Tab` (cycle), `Mod4+1..4` (desktops).
