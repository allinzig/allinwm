# Contributing to AllinWM

Small, focused contributions are easiest to review.

## Before you change code

- Read [`AGENTS.md`](AGENTS.md) first — it defines hard architecture boundaries and the verification loop.
- Keep `src/wm/` and `src/comp/` separate (no cross-imports; only `src/main.zig` dispatches). WM/compositor coordination is X11-only.
- No GPU/EGL/OpenGL imports in `src/wm/`. No WM logic (`SubstructureRedirect`, focus, tiling/reparenting) in `src/comp/`.
- X11 bindings use `libxcb`/`@cImport` only (no Xlib).
- Zig version is pinned by `build.zig.zon` (`minimum_zig_version = "0.16.0"`). Do not use deprecated pre-0.16 `std` APIs.

## Build and test

Run after every change:

```sh
zig build
zig build test
```

Both must pass with zero errors/warnings and all pure unit tests green.

## Safe local testing (Xephyr)

Do not start on your real desktop first. Use a nested X server:

```sh
zig build
Xephyr :1 -screen 1280x720 &
DISPLAY=:1 ./zig-out/bin/allinwm --replace
DISPLAY=:1 ./zig-out/bin/allinwm comp --replace   # optional, separate process
DISPLAY=:1 xterm
```

Automated Xephyr regression suites (requires Xephyr + suite dependencies such as xcb tools/xterm/ImageMagick used by the tests):

```sh
bash tests/xephyr/run.sh
# targeted examples:
bash tests/xephyr/suite-config.sh
bash tests/xephyr/suite-compositor.sh
```

See [`docs/debugging-and-recovery.md`](docs/debugging-and-recovery.md) for recovery and manual real-session checks.

## Scope / style

- Implement one small feature/fix at a time in the requested role only.
- Keep changes minimal and root-cause focused; no unrelated refactors/formatting/deps.
- Every `xcb_*_reply()` pointer must be freed with `defer c.free(reply);`.
- Check extension presence before extension-specific version requests; missing extensions must fail gracefully/fallback.
- Release builds use: `zig build -Doptimize=ReleaseSafe -Dcpu=baseline`.

## Reporting bugs

Open an issue using the bug report template. Include:

- X11 session/WM/compositor details (`allinwm` / `allinwm comp` / other WM or compositor)
- distro, GPU/driver, and how you launched it (Xephyr/startx/display manager)
- expected vs actual behavior and reproduction steps
- relevant logs/config (`~/.config/allinwm/config`, `~/.config/allinwm/compositor.conf` when relevant)
- whether it reproduces under Xephyr (`tests/xephyr/run.sh` or a minimal manual repro)

## Pull requests

- Describe the problem, root cause, and exact verification commands/results.
- If you changed `install.sh` or `.github/workflows/release.yml`, also run:

```sh
sh -n install.sh
zig build -Doptimize=ReleaseSafe -Dcpu=baseline
```

  and do a temp-dir mock-asset pipe-install check confirming the installed binary's `--version` exits 0 (see the existing installer workflow/docs for the local mock pattern).

- Do not claim verification you did not run. If hardware/GitHub Actions/manual desktop validation is required, mark it as blocked with the exact command/prerequisite.
