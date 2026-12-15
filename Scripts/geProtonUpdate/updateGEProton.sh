#!/usr/bin/env bash
# Installs the latest GE-Proton into Steam's compatibilitytools.d. Never fails the caller.
# Usage: updateGEProton.sh [--check]
set -uo pipefail

DEST="${GE_DEST:-$HOME/.steam/root/compatibilitytools.d}"
API="https://api.github.com/repos/GloriousEggroll/proton-ge-custom/releases/latest"
CHECK=0
[[ "${1:-}" == "--check" ]] && CHECK=1

[[ -d "$DEST" ]] || exit 0

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if ! curl -fsSL --max-time 30 "$API" -o "$TMP/rel.json"; then
  echo "GE-Proton: could not reach GitHub, skipping"
  exit 0
fi

# Prints: tag, tarball url, checksum url (tab separated)
INFO="$(python3 -I - "$TMP/rel.json" <<'PY'
import json, re, sys
r = json.load(open(sys.argv[1]))
tag = r["tag_name"]
assets = {a["name"]: a["browser_download_url"] for a in r["assets"]}
tar = next((n for n in assets if re.fullmatch(r"GE-Proton[0-9-]+(-x86_64)?\.tar\.gz", n)), "")
sha = tar.replace(".tar.gz", ".sha512sum")
if not tar or sha not in assets:
    sys.exit(1)
print(tag, assets[tar], assets[sha], sep="\t")
PY
)" || { echo "GE-Proton: unexpected release format, skipping"; exit 0; }

IFS=$'\t' read -r TAG TAR_URL SHA_URL <<<"$INFO"

if [[ -d "$DEST/$TAG" || -d "$DEST/$TAG-x86_64" ]]; then
  echo "GE-Proton: $TAG already installed, keeping current version"
  exit 0
fi

if (( CHECK )); then
  echo "GE-Proton: $TAG available (not installed)"
  exit 0
fi

echo "GE-Proton: installing $TAG"
TAR="$TMP/$(basename "$TAR_URL")"
curl -fsSL --max-time 900 "$TAR_URL" -o "$TAR" && curl -fsSL --max-time 30 "$SHA_URL" -o "$TMP/sum" \
  || { echo "GE-Proton: download failed, skipping"; exit 0; }

# The checksum file names the tarball without a path
( cd "$TMP" && sha512sum -c sum >/dev/null 2>&1 ) || { echo "GE-Proton: checksum mismatch, not installing"; exit 0; }

if tar -tzf "$TAR" | grep -qE '(^/|(^|/)\.\.(/|$))'; then
  echo "GE-Proton: unsafe paths in archive, not installing"
  exit 0
fi

mkdir "$TMP/x" && tar -xzf "$TAR" -C "$TMP/x" || { echo "GE-Proton: extract failed"; exit 0; }
TOP="$(ls "$TMP/x")"
[[ "$(wc -l <<<"$TOP")" -eq 1 && -d "$TMP/x/$TOP" ]] || { echo "GE-Proton: unexpected archive layout"; exit 0; }

# Plain tag name matches the other installed builds
mv "$TMP/x/$TOP" "$DEST/.$TAG.partial" && mv "$DEST/.$TAG.partial" "$DEST/$TAG" \
  && echo "GE-Proton: installed $TAG" || echo "GE-Proton: install failed"
exit 0
