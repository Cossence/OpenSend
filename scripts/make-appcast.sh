#!/bin/bash
# Signs build/OpenSend-$VERSION.dmg and writes build/appcast.xml, the feed
# installed copies check for updates. Needs SPARKLE_PRIVATE_KEY.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:?set VERSION}"
: "${SPARKLE_PRIVATE_KEY:?the SPARKLE_PRIVATE_KEY secret is missing; see docs/RELEASING.md}"
DMG="$ROOT/build/OpenSend-$VERSION.dmg"
SIGNATURE="$(printf '%s' "$SPARKLE_PRIVATE_KEY" \
  | "$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update" --ed-key-file - "$DMG")"
cat > "$ROOT/build/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>OpenSend</title>
    <item>
      <title>$VERSION</title>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/Cossence/OpenSend/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="https://github.com/Cossence/OpenSend/releases/download/v$VERSION/OpenSend-$VERSION.dmg"
                 type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML
echo "Wrote $ROOT/build/appcast.xml"
