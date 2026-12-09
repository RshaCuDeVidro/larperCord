#!/bin/sh
# Installs larperCord into ~/.local (no sudo) from the latest published version.
#   curl -fsSL https://raw.githubusercontent.com/RshaCuDeVidro/larperCord/main/install.sh | sh
#   sh install.sh --uninstall
#   sh install.sh --purge    removes it and deletes settings, cache, FFmpeg, sounds and saved accounts
#   (through the pipe: curl -fsSL .../install.sh | sh -s -- --purge)
set -eu
repo="RshaCuDeVidro/larperCord"
bin_dir="${HOME}/.local/bin"
app_dir="${HOME}/.local/share/applications"
icon_dir="${HOME}/.local/share/icons/hicolor/128x128/apps"

if [ "${1:-}" = "--uninstall" ] || [ "${1:-}" = "--purge" ]; then
    if [ "$1" = "--purge" ] && command -v pkill >/dev/null; then
        # An open app would write its settings back on the way out.
        pkill -x larpercord 2>/dev/null && sleep 1 || true
    fi
    rm -f "$bin_dir/larpercord" "$bin_dir/larpercord.old" "$app_dir/dev.larpercord.desktop" "$app_dir/larpercord.desktop" "$icon_dir/larpercord.png"
    # "Open larperCord when the computer starts" (Settings → Advanced) leaves this behind.
    rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/dev.larpercord.desktop"
    if [ "$1" = "--purge" ]; then
        rm -rf "${XDG_CONFIG_HOME:-$HOME/.config}/larpercord" "${XDG_CACHE_HOME:-$HOME/.cache}/larpercord"
        # Saved accounts: one keyring entry each, plus the one from before multiple accounts.
        if command -v secret-tool >/dev/null; then
            secret-tool clear service larpercord-account 2>/dev/null || true
            secret-tool clear service larpercord 2>/dev/null || true
        fi
        echo "larperCord removed, with its settings, cache, FFmpeg, sounds and saved accounts."
    else
        echo "larperCord removed. Your settings are still in ~/.config/larpercord (sh install.sh --purge deletes them too)."
    fi
    exit 0
fi

[ "$(uname -s)" = "Linux" ] || { echo "This script is for Linux. On Windows, use install.ps1."; exit 1; }
[ "$(uname -m)" = "x86_64" ] || { echo "Only x86_64 builds are published. On other architectures, build from source (see the README)."; exit 1; }
for tool in curl sha256sum; do
    command -v "$tool" >/dev/null || { echo "Missing command: $tool"; exit 1; }
done

# Each release signs SHA256SUMS with this Ed25519 key (the same one the app's updater checks:
# release_key_hex in src/core/version.zig; a test keeps the two equal).
release_key="44f1bace054778757bc3f1eceb750bbfa9491b98f9c049063df080f971c3b229"

# Hex in, bytes out, with POSIX sh and printf only (xxd isn't everywhere).
hexbin() {
    h=$1
    while [ -n "$h" ]; do
        rest=${h#??}
        printf "\\$(printf '%03o' "0x${h%"$rest"}")"
        h=$rest
    done
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
base="https://github.com/$repo/releases/latest/download"
echo "Downloading the latest version..."
curl -fsSL --proto '=https' -o "$tmp/larpercord-linux-x86_64" "$base/larpercord-linux-x86_64"
curl -fsSL --proto '=https' -o "$tmp/SHA256SUMS" "$base/SHA256SUMS"
curl -fsSL --proto '=https' -o "$tmp/SHA256SUMS.sig" "$base/SHA256SUMS.sig"
# The signature first: SHA256SUMS is only trusted once it matches the release key.
sig="$(tr -d ' \r\n' < "$tmp/SHA256SUMS.sig")"
case "$sig" in
    *[!0-9a-fA-F]*|"") echo "SHA256SUMS.sig is not a signature. Nothing was installed."; exit 1 ;;
esac
[ "${#sig}" -eq 128 ] || { echo "SHA256SUMS.sig is not a signature. Nothing was installed."; exit 1; }
if command -v openssl >/dev/null && openssl version 2>/dev/null | grep -q '^OpenSSL [3-9]'; then
    # The raw key wrapped as a DER public key (the fixed Ed25519 prefix, then the 32 bytes).
    hexbin "302a300506032b6570032100$release_key" > "$tmp/key.der"
    hexbin "$sig" > "$tmp/sig.bin"
    if openssl pkeyutl -verify -pubin -inkey "$tmp/key.der" -keyform DER -rawin -in "$tmp/SHA256SUMS" -sigfile "$tmp/sig.bin" >/dev/null 2>&1; then
        echo "SHA256SUMS signature: OK"
    else
        echo "The SHA256SUMS signature does not match the release key. Nothing was installed."
        exit 1
    fi
    signed=1
else
    signed=0
fi
(cd "$tmp" && grep ' larpercord-linux-x86_64$' SHA256SUMS | sha256sum -c --quiet -) || { echo "The download does not match SHA256SUMS. Nothing was installed."; exit 1; }

mkdir -p "$bin_dir" "$app_dir" "$icon_dir"
install -m 755 "$tmp/larpercord-linux-x86_64" "$bin_dir/larpercord"
curl -fsSL --proto '=https' -o "$icon_dir/larpercord.png" "https://raw.githubusercontent.com/$repo/main/docs/assets/icon-180.png" || true
# Taskbars find the icon through the window's app ID, so the file carries that name.
rm -f "$app_dir/larpercord.desktop"
# %u and MimeType: larperCord can open discord:// links. It only becomes the app for them
# when you pick it (Settings > Advanced > "Open discord:// links with larperCord").
cat > "$app_dir/dev.larpercord.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=larperCord
Comment=Native Discord client
Exec="$bin_dir/larpercord" %u
Icon=larpercord
Terminal=false
Categories=Network;InstantMessaging;
MimeType=x-scheme-handler/discord;
StartupWMClass=dev.larpercord
DESK
command -v update-desktop-database >/dev/null && update-desktop-database "$app_dir" 2>/dev/null || true

# SDL3, curl and OpenSSL come inside the binary. The rest comes from the system:
# report what is missing and how to get it.
missing="$(ldd "$bin_dir/larpercord" 2>/dev/null | grep 'not found' || true)"
glibc="$(ldd "$bin_dir/larpercord" 2>&1 | grep 'GLIBC_' || true)"
"$bin_dir/larpercord" --help >/dev/null 2>"$tmp/err" || glibc="$(cat "$tmp/err")"
if [ -n "$missing" ]; then
    echo "Missing system libraries:"
    echo "$missing"
    cmd=""
    if command -v pacman >/dev/null; then cmd="sudo pacman -S --needed freetype2 fontconfig libwebp opus"
    elif command -v dnf >/dev/null; then cmd="sudo dnf install freetype fontconfig libwebp opus"
    elif command -v apt-get >/dev/null; then cmd="sudo apt-get install libfreetype6 libfontconfig1 libwebp7 libwebpdemux2 libopus0"
    elif command -v zypper >/dev/null; then cmd="sudo zypper install libfreetype6 fontconfig libwebp7 libwebpdemux2 libopus0"
    fi
    if [ -n "$cmd" ]; then
        echo "To install them: $cmd"
        if [ -t 0 ]; then
            printf "Run it now? [y/N] "
            read -r answer
            case "$answer" in y|Y) $cmd ;; esac
        fi
    fi
elif [ -n "$glibc" ]; then
    echo "The published build does not run on this system:"
    echo "$glibc" | head -3
    echo "Build from source: https://github.com/$repo#building"
    exit 1
fi

case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) echo "Add $bin_dir to PATH to run it from a terminal." ;;
esac
if [ "$signed" = 0 ]; then
    echo "OpenSSL 3 isn't installed, so the signature of SHA256SUMS wasn't checked (the file's hash was)."
    echo "To check that the file was built from this repository, with the GitHub CLI:"
    echo "  gh attestation verify \"$bin_dir/larpercord\" --repo $repo"
fi
echo "Done. Open it from your app menu or with: larpercord"
