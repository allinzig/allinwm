#!/bin/sh
set -eu

REPO="allinzig/allinwm"
VERSION="${ALLINWM_VERSION:-}"

usage() {
    cat <<'EOF'
Install AllinWM from a GitHub release.

Usage:
  curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh
  curl -fsSL https://raw.githubusercontent.com/allinzig/allinwm/master/install.sh | sh -s -- v0.0.5

Environment:
  ALLINWM_VERSION       Release tag to install (default: latest)
  ALLINWM_INSTALL_DIR   Destination directory (default: ~/.local/bin)

Supported: Linux x86_64.
EOF
}

case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
    '')
        ;;
    *)
        VERSION="$1"
        ;;
esac

if [ -z "${ALLINWM_INSTALL_DIR:-}" ]; then
    if [ -z "${XDG_BIN_HOME:-}" ]; then
        : "${HOME:?HOME is not set; set ALLINWM_INSTALL_DIR}"
        XDG_BIN_HOME="$HOME/.local/bin"
    fi
    INSTALL_DIR="$XDG_BIN_HOME"
else
    INSTALL_DIR="$ALLINWM_INSTALL_DIR"
fi

for cmd in curl tar uname mktemp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "error: required command not found: $cmd" >&2
        exit 1
    fi
done

SHA256_CMD=""
if command -v sha256sum >/dev/null 2>&1; then
    SHA256_CMD="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    SHA256_CMD="shasum"
fi
if [ -z "$SHA256_CMD" ]; then
    echo "error: required command not found: sha256sum (or shasum)" >&2
    exit 1
fi

os="$(uname -s)"
if [ "$os" != "Linux" ]; then
    echo "error: prebuilt AllinWM releases support Linux only (detected: $os)" >&2
    exit 1
fi

case "$(uname -m)" in
    x86_64|amd64)
        arch="x86_64"
        ;;
    *)
        echo "error: no prebuilt release for architecture $(uname -m) (currently x86_64 only)" >&2
        echo "Build from source instead: https://github.com/$REPO#build-and-run-one-command-try" >&2
        exit 1
        ;;
esac

if [ -z "$VERSION" ]; then
    # Prefer the API, but fall back to the web redirect: unauthenticated
    # api.github.com requests are limited to 60/hour per IP and can return 403.
    release_json="$(curl -fsSL -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null)" || release_json=""
    if [ -n "$release_json" ]; then
        VERSION="$(printf '%s\n' "$release_json" \
            | sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' \
            | head -n 1)"
    fi
    if [ -z "$VERSION" ]; then
        latest_url="$(curl -fsS -o /dev/null -w '%{redirect_url}' \
            "https://github.com/$REPO/releases/latest" 2>/dev/null)" || latest_url=""
        case "$latest_url" in
            */releases/tag/*)
                VERSION="${latest_url##*/}"
                ;;
        esac
    fi
    if [ -z "$VERSION" ]; then
        echo "error: failed to query the latest AllinWM release" >&2
        exit 1
    fi
fi

case "$VERSION" in
    v*)
        ;;
    *)
        VERSION="v$VERSION"
        ;;
esac

case "$VERSION" in
    *[!A-Za-z0-9._-]*)
        echo "error: invalid release version: $VERSION" >&2
        exit 1
        ;;
esac

asset="allinwm-${VERSION}-linux-${arch}.tar.gz"
download_base="${ALLINWM_DOWNLOAD_BASE:-https://github.com/${REPO}/releases/download}"
url="${download_base}/${VERSION}/${asset}"
checksum_asset="${asset}.sha256"
checksum_url="${url}.sha256"
tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/allinwm-install.XXXXXX")"
install_tmp=""
session_wrapper_tmp=""

cleanup() {
    rm -rf "$tmpdir"
    if [ -n "$install_tmp" ]; then
        rm -f "$install_tmp"
    fi
    if [ -n "$session_wrapper_tmp" ]; then
        rm -f "$session_wrapper_tmp"
    fi
}
trap cleanup 0

echo "Downloading AllinWM ${VERSION} (${arch})..."
curl -fsSL --retry 3 --connect-timeout 15 -o "$tmpdir/$asset" "$url" || {
    echo "error: failed to download $url" >&2
    exit 1
}

echo "Downloading checksum..."
curl -fsSL --retry 3 --connect-timeout 15 -o "$tmpdir/$checksum_asset" "$checksum_url" || {
    echo "error: failed to download checksum $checksum_url" >&2
    echo "If you are installing an older release without checksum metadata, download the archive manually and verify it before installing." >&2
    exit 1
}

expected_checksum="$(awk 'NF >= 1 { print $1; exit }' "$tmpdir/$checksum_asset" | tr 'A-F' 'a-f')"
case "$expected_checksum" in
    ''|*[!0-9a-f]*)
        echo "error: invalid checksum file: $checksum_url" >&2
        exit 1
        ;;
esac
if [ "${#expected_checksum}" -ne 64 ]; then
    echo "error: invalid SHA256 checksum in $checksum_url" >&2
    exit 1
fi

if [ "$SHA256_CMD" = "sha256sum" ]; then
    actual_checksum="$(sha256sum "$tmpdir/$asset" | awk '{print $1}' | tr 'A-F' 'a-f')"
else
    actual_checksum="$(shasum -a 256 "$tmpdir/$asset" | awk '{print $1}' | tr 'A-F' 'a-f')"
fi

if [ "$actual_checksum" != "$expected_checksum" ]; then
    echo "error: checksum verification failed for $asset" >&2
    echo "expected: $expected_checksum" >&2
    echo "actual:   $actual_checksum" >&2
    exit 1
fi
echo "Checksum verified (SHA256)."

tar -xzf "$tmpdir/$asset" -C "$tmpdir"
if [ ! -f "$tmpdir/allinwm" ]; then
    echo "error: release archive did not contain the allinwm binary" >&2
    exit 1
fi

if ! "$tmpdir/allinwm" --version >/dev/null 2>&1; then
    echo "error: downloaded allinwm binary does not run on this system" >&2
    echo "(it may need X11/EGL runtime libraries or a CPU instruction set not available here)" >&2
    echo "You can build from source instead: https://github.com/$REPO#build-and-run-one-command-try" >&2
    exit 1
fi

mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(CDPATH= cd -P -- "$INSTALL_DIR" && pwd)"
if [ ! -w "$INSTALL_DIR" ]; then
    echo "error: install directory is not writable: $INSTALL_DIR" >&2
    echo "Set ALLINWM_INSTALL_DIR to a writable directory or rerun with sufficient permissions." >&2
    exit 1
fi

install_tmp="$(mktemp "$INSTALL_DIR/.allinwm.XXXXXX")"
cp "$tmpdir/allinwm" "$install_tmp"
chmod 0755 "$install_tmp"
mv -f "$install_tmp" "$INSTALL_DIR/allinwm"
install_tmp=""

# Session wrapper: SDDM often uses a temp XAUTHORITY; some apps expect ~/.Xauthority.
session_wrapper_tmp="$(mktemp "$INSTALL_DIR/.allinwm-session.XXXXXX")"
cat > "$session_wrapper_tmp" <<'WRAP'
#!/bin/sh
# Session wrapper for AllinWM under SDDM/Xinit.
self_dir=$(CDPATH= cd "$(dirname "$0")" 2>/dev/null && pwd) || self_dir=""
allinwm_bin="allinwm"
if [ -n "$self_dir" ] && [ -x "$self_dir/allinwm" ]; then
    allinwm_bin="$self_dir/allinwm"
fi
# SDDM often sets XAUTHORITY to a temp file; some apps expect ~/.Xauthority.
# Merge only this display cookie into ~/.Xauthority atomically so other sessions'
# cookies are preserved.
if [ -n "${HOME:-}" ] && [ -n "${DISPLAY:-}" ] && [ -n "${XAUTHORITY:-}" ] && [ "${XAUTHORITY}" != "${HOME}/.Xauthority" ] && command -v xauth >/dev/null 2>&1; then
    lock="${HOME}/.Xauthority.allinwm.lock"
    locked=0
    if mkdir "$lock" 2>/dev/null; then
        locked=1
    else
        now=$(date +%s 2>/dev/null || echo 0)
        mtime=$(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null || echo 0)
        if [ "$now" -gt 0 ] && [ "$mtime" -gt 0 ] && [ $((now - mtime)) -gt 60 ]; then
            rmdir "$lock" 2>/dev/null || true
            if mkdir "$lock" 2>/dev/null; then
                locked=1
            fi
        fi
    fi
    if [ "$locked" -eq 1 ]; then
        target="${HOME}/.Xauthority"
        if command -v readlink >/dev/null 2>&1; then
            resolved=$(readlink -f "$target" 2>/dev/null || true)
            if [ -n "$resolved" ]; then target="$resolved"; fi
        fi
        tmp=$(mktemp "${TMPDIR:-/tmp}/allinwm-xauth.XXXXXX" 2>/dev/null) || tmp=""
        merged=$(mktemp "${HOME}/.Xauthority.allinwm.XXXXXX" 2>/dev/null) || merged=""
        if [ -n "$tmp" ] && [ -n "$merged" ] && xauth -f "$XAUTHORITY" nextract - "$DISPLAY" >"$tmp" 2>/dev/null && [ -s "$tmp" ]; then
            merge_ready=1
            if [ -f "$target" ]; then
                if ! cp "$target" "$merged" 2>/dev/null; then
                    merge_ready=0
                fi
            else
                if ! : >"$merged" 2>/dev/null; then
                    merge_ready=0
                fi
            fi
            if [ "$merge_ready" -eq 1 ]; then
                chmod 600 "$merged" 2>/dev/null || true
                if xauth -f "$merged" nmerge - <"$tmp" 2>/dev/null; then
                    chmod 600 "$merged" 2>/dev/null || true
                    if mv -f "$merged" "$target" 2>/dev/null; then
                        export XAUTHORITY="$target"
                        merged=""
                    fi
                fi
            fi
        fi
        [ -z "$tmp" ] || rm -f "$tmp" 2>/dev/null || true
        [ -z "$merged" ] || rm -f "$merged" 2>/dev/null || true
        rmdir "$lock" 2>/dev/null || true
    fi
fi
export XDG_SESSION_TYPE="${XDG_SESSION_TYPE:-x11}"

start_comp=1
case "${ALLINWM_START_COMP:-1}" in
    0|false|no|off)
        start_comp=0
        ;;
esac
comp_extra=""
for arg in "$@"; do
    if [ "$arg" = "--" ]; then
        break
    fi
    case "$arg" in
        comp|ctl|shell|help|version|--help|-h|--version|-V)
            start_comp=0
            ;;
        --replace)
            comp_extra="--replace"
            ;;
    esac
done

comp_pid=""
wm_pid=""
wait_pid_timeout() {
    _wpid="$1"
    _timeout="$2"
    _i=0
    while kill -0 "$_wpid" 2>/dev/null; do
        if [ "$_i" -ge "$_timeout" ]; then
            kill -KILL "$_wpid" 2>/dev/null || true
            break
        fi
        sleep 1
        _i=$((_i + 1))
    done
    wait "$_wpid" 2>/dev/null || true
}
cleanup() {
    if [ -n "$wm_pid" ]; then
        kill "$wm_pid" 2>/dev/null || true
    fi
    if [ -n "$comp_pid" ]; then
        kill "$comp_pid" 2>/dev/null || true
    fi
    if [ -n "$wm_pid" ]; then
        wait_pid_timeout "$wm_pid" 5
        wm_pid=""
    fi
    if [ -n "$comp_pid" ]; then
        wait_pid_timeout "$comp_pid" 5
        comp_pid=""
    fi
}
on_signal() {
    trap - EXIT INT TERM HUP
    cleanup
    exit "$1"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

if [ "$start_comp" -eq 1 ]; then
    log_dir="${XDG_STATE_HOME:-$HOME/.local/state}/allinwm"
    if mkdir -p "$log_dir" 2>/dev/null; then
        chmod 700 "$log_dir" 2>/dev/null || true
        comp_log="$log_dir/comp.log"
    else
        comp_log="/dev/null"
    fi
    if [ -n "$comp_extra" ]; then
        "$allinwm_bin" comp "$comp_extra" >"$comp_log" 2>&1 &
    else
        "$allinwm_bin" comp >"$comp_log" 2>&1 &
    fi
    comp_pid=$!
fi

"$allinwm_bin" "$@" &
wm_pid=$!
wait "$wm_pid"
status=$?
wm_pid=""
cleanup
trap - EXIT
exit "$status"
WRAP
chmod 0755 "$session_wrapper_tmp"
if ! mv -f "$session_wrapper_tmp" "$INSTALL_DIR/allinwm-session"; then
    echo "error: failed to install session wrapper to $INSTALL_DIR/allinwm-session" >&2
    exit 1
fi
session_wrapper_tmp=""

echo "Installed allinwm to $INSTALL_DIR/allinwm"
echo "Installed session wrapper to $INSTALL_DIR/allinwm-session"

session_tmp="$tmpdir/allinwm.desktop"
exec_path="$INSTALL_DIR/allinwm-session"
# Desktop entry quoting rules: quote arguments and escape special characters.
desktop_quote_exec() {
    q_escaped=$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/`/\\`/g' -e 's/\$/\\$/g' -e 's/%/%%/g')
    printf '"%s"' "$q_escaped"
}
exec_escaped=$(desktop_quote_exec "$exec_path")
cat > "$session_tmp" <<EOF
[Desktop Entry]
Name=AllinWM
Comment=Modular Zig X11 window manager
Exec=$exec_escaped
Type=Application
DesktopNames=AllinWM
X-GDM-SessionRegisters=true
EOF

install_session_file() {
    _dest="$1"
    _dir=$(dirname "$_dest")
    mkdir -p "$_dir" 2>/dev/null || return 1
    cp "$session_tmp" "$_dest" 2>/dev/null || return 1
    chmod 0644 "$_dest" 2>/dev/null || return 1
}

installed_system_session=""
user_session_dir="${XDG_DATA_HOME:-$HOME/.local/share}/xsessions"

if [ -n "${ALLINWM_SESSION_DIR:-}" ]; then
    session_dir="$ALLINWM_SESSION_DIR"
    if install_session_file "$session_dir/allinwm.desktop" && [ -f "$session_dir/allinwm.desktop" ]; then
        echo "Installed X11 session entry to $session_dir/allinwm.desktop"
        case "$session_dir" in
            /usr/share/xsessions|/usr/local/share/xsessions) installed_system_session="$session_dir/allinwm.desktop" ;;
        esac
    else
        echo "error: failed to install X11 session entry to $session_dir/allinwm.desktop" >&2
        exit 1
    fi
else
    # Prefer the system location SDDM reads.
    for session_dir in /usr/share/xsessions /usr/local/share/xsessions; do
        if [ -n "$installed_system_session" ]; then
            break
        fi
        if mkdir -p "$session_dir" 2>/dev/null && [ -w "$session_dir" ]; then
            if install_session_file "$session_dir/allinwm.desktop" && [ -f "$session_dir/allinwm.desktop" ]; then
                installed_system_session="$session_dir/allinwm.desktop"
                echo "Installed X11 session entry to $installed_system_session"
                break
            fi
        elif command -v sudo >/dev/null 2>&1; then
            echo "Installing SDDM session entry to $session_dir/allinwm.desktop (sudo password may be required)..."
            if (: </dev/tty) 2>/dev/null; then
                if sudo mkdir -p "$session_dir" </dev/tty && sudo cp "$session_tmp" "$session_dir/allinwm.desktop" </dev/tty && sudo chmod 0644 "$session_dir/allinwm.desktop" </dev/tty; then
                    installed_system_session="$session_dir/allinwm.desktop"
                    echo "Installed X11 session entry to $installed_system_session"
                    break
                fi
            else
                if sudo -n mkdir -p "$session_dir" && sudo -n cp "$session_tmp" "$session_dir/allinwm.desktop" && sudo -n chmod 0644 "$session_dir/allinwm.desktop"; then
                    installed_system_session="$session_dir/allinwm.desktop"
                    echo "Installed X11 session entry to $installed_system_session"
                    break
                fi
            fi
        fi
    done

    # Also install a user-local copy for non-SDDM setups.
    if mkdir -p "$user_session_dir" 2>/dev/null && cp "$session_tmp" "$user_session_dir/allinwm.desktop" 2>/dev/null; then
        chmod 0644 "$user_session_dir/allinwm.desktop" 2>/dev/null || true
        echo "Installed X11 session entry to $user_session_dir/allinwm.desktop"
    fi

    if [ -z "$installed_system_session" ]; then
        echo "warning: could not install system SDDM session entry automatically (sudo unavailable or declined)." >&2
        echo "warning: a user-local session entry was installed when possible, but SDDM may require /usr/share/xsessions/allinwm.desktop." >&2
    fi
fi

case ":${PATH:-}:" in
    *":$INSTALL_DIR:"*)
        ;;
    *)
        echo "Note: $INSTALL_DIR is not on your PATH. Add it, for example:"
        echo "  export PATH=\"$INSTALL_DIR:\$PATH\""
        ;;
esac
