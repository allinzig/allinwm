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
    release_json="$(curl -fsSL -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/$REPO/releases/latest")" || {
        echo "error: failed to query the latest AllinWM release" >&2
        exit 1
    }
    VERSION="$(printf '%s\n' "$release_json" \
        | sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -n 1)"
    if [ -z "$VERSION" ]; then
        echo "error: could not determine the latest AllinWM release tag" >&2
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
url="https://github.com/${REPO}/releases/download/${VERSION}/${asset}"
tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/allinwm-install.XXXXXX")"
install_tmp=""

cleanup() {
    rm -rf "$tmpdir"
    if [ -n "$install_tmp" ]; then
        rm -f "$install_tmp"
    fi
}
trap cleanup 0

echo "Downloading AllinWM ${VERSION} (${arch})..."
curl -fsSL --retry 3 --connect-timeout 15 -o "$tmpdir/$asset" "$url" || {
    echo "error: failed to download $url" >&2
    exit 1
}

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

echo "Installed allinwm to $INSTALL_DIR/allinwm"
case ":${PATH:-}:" in
    *":$INSTALL_DIR:"*)
        ;;
    *)
        echo "Note: $INSTALL_DIR is not on your PATH. Add it, for example:"
        echo "  export PATH=\"$INSTALL_DIR:\$PATH\""
        ;;
esac
