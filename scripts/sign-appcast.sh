#!/bin/bash
set -euo pipefail

: "${GITHUB_REPOSITORY:?Required}" "${RUNNER_TEMP:?Required}"
: "${APPLE_TEAM_ID:?Missing Developer ID team}" "${SPARKLE_PRIVATE_KEY:?Missing Sparkle signing key}"
if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
    echo 'Invalid Developer ID team' >&2
    exit 1
fi

work=$(mktemp -d "$RUNNER_TEMP/sparkle-appcast.XXXXXX")
mount="$work/mount"
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        hdiutil detach "$mount" >&2 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

tag=${RELEASE_TAG:?Missing release tag}
[[ "$GITHUB_REPOSITORY" == HuaWorks/ContextWeave ]]
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
name="ContextWeave-${tag#v}-macOS-arm64.dmg"
dmg="dist/final/$name"
url="https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/$name"
published=$(date -u +%Y-%m-%dT%H:%M:%SZ)

requirement="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\""
codesign --verify --strict -R="$requirement" "$dmg"
xcrun stapler validate "$dmg"
mkdir "$mount"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg" >/dev/null
mounted=true
app="$mount/ContextWeave.app"
codesign --verify --strict -R="$requirement" "$app"
./scripts/verify-keychain-identity.sh "$app"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
minimum=$(plutil -extract LSMinimumSystemVersion raw "$plist")
public_key=$(plutil -extract SUPublicEDKey raw "$plist")
feed_url="https://github.com/$GITHUB_REPOSITORY/releases/latest/download/appcast.xml"
[[ "$version" == "${tag#v}" && "$build" =~ ^[1-9][0-9]*$ ]]
[[ "$(plutil -extract SUFeedURL raw "$plist")" == "$feed_url" ]]
[[ "$(plutil -extract SUVerifyUpdateBeforeExtraction raw "$plist")" == true ]]
[[ "$(plutil -extract SURequireSignedFeed raw "$plist")" == true ]]
hdiutil detach "$mount" >/dev/null
mounted=false

# Resolve the same pinned Sparkle distribution used to build the app.
SPARKLE_KEY_FOR_SIGNING=$SPARKLE_PRIVATE_KEY
unset SPARKLE_PRIVATE_KEY
swift package resolve
sign_update=$(find .build/artifacts/sparkle -type f -path '*/bin/sign_update' -print -quit)
test -x "$sign_update"
signature=$(printf '%s' "$SPARKLE_KEY_FOR_SIGNING" | "$sign_update" --ed-key-file - -p "$dmg")

# Check against the public key actually embedded in the distributed application.
cat > "$work/verify.swift" <<'SWIFT'
import CryptoKit
import Foundation

let args = CommandLine.arguments
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: args[2]) ?? Data())
let signature = Data(base64Encoded: args[3]) ?? Data()
let message = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
guard key.isValidSignature(signature, for: message) else {
    fatalError("Sparkle signing key does not match the public key in the release DMG")
}
SWIFT
xcrun --sdk macosx swift "$work/verify.swift" "$dmg" "$public_key" "$signature"

python3 - "$work/appcast.xml" "$version" "$build" "$minimum" "$url" "$published" "$signature" "$(stat -f %z "$dmg")" <<'PYTHON'
import sys
from datetime import datetime
from email.utils import format_datetime
from xml.etree import ElementTree as ET

path, version, build, minimum, url, published, signature, size = sys.argv[1:]
namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", namespace)
rss = ET.Element("rss", version="2.0")
channel = ET.SubElement(rss, "channel")
ET.SubElement(channel, "title").text = "ContextWeave Updates"
item = ET.SubElement(channel, "item")
ET.SubElement(item, "title").text = f"ContextWeave {version}"
ET.SubElement(item, "pubDate").text = format_datetime(datetime.fromisoformat(published.replace("Z", "+00:00")))
for name, value in (
    ("version", build),
    ("shortVersionString", version),
    ("minimumSystemVersion", minimum),
    ("hardwareRequirements", "arm64"),
):
    ET.SubElement(item, f"{{{namespace}}}{name}").text = value
ET.SubElement(item, "enclosure", {
    "url": url,
    "length": size,
    "type": "application/octet-stream",
    f"{{{namespace}}}edSignature": signature,
})
ET.indent(rss)
ET.ElementTree(rss).write(path, encoding="utf-8", xml_declaration=True)
PYTHON
printf '%s' "$SPARKLE_KEY_FOR_SIGNING" | "$sign_update" --ed-key-file - "$work/appcast.xml"
printf '%s' "$SPARKLE_KEY_FOR_SIGNING" | "$sign_update" --verify --ed-key-file - "$work/appcast.xml"
unset SPARKLE_KEY_FOR_SIGNING
cp "$work/appcast.xml" dist/final/appcast.xml
