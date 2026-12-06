#!/bin/bash
# Build the plugin zip and the Lyrion repository file (repo.xml).
#
#   scripts/package.sh <version> <owner/repo>
#   e.g. scripts/package.sh 0.3.1 alice/lyrion-snapcast-bridge
#
# Output: dist/SnapcastBridge-<version>.zip and dist/repo.xml
set -euo pipefail

VERSION=${1:?version}
REPO=${2:?owner/repo}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST=$ROOT/dist
ZIP=SnapcastBridge-$VERSION.zip

rm -rf "$DIST" && mkdir -p "$DIST/stage"
cp -r "$ROOT/SnapcastBridge" "$DIST/stage/"

PLUGIN=$DIST/stage/SnapcastBridge
sed -i "s#<version>[^<]*</version>#<version>$VERSION</version>#" "$PLUGIN/install.xml"
chmod 755 "$PLUGIN"/squeezelite/*/squeezelite "$PLUGIN"/helper/*.pl

(cd "$DIST/stage" && zip -qrX "$DIST/$ZIP" SnapcastBridge)
SHA=$(sha1sum "$DIST/$ZIP" | cut -d' ' -f1)

cat > "$DIST/repo.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<extensions>
	<details>
		<title lang="EN">Snapcast Bridge</title>
	</details>
	<plugins>
		<plugin name="SnapcastBridge" version="$VERSION" minTarget="8.0" maxTarget="*">
			<title lang="EN">Snapcast Bridge</title>
			<desc lang="EN">Use Snapcast groups as Lyrion players. Includes squeezelite for x86_64, ARM64 and ARMv7.</desc>
			<changes lang="EN">https://github.com/$REPO/releases/tag/v$VERSION</changes>
			<creator>Snapcast Bridge contributors</creator>
			<category>hardware</category>
			<link>https://github.com/$REPO</link>
			<url>https://github.com/$REPO/releases/download/v$VERSION/$ZIP</url>
			<sha>$SHA</sha>
		</plugin>
	</plugins>
</extensions>
EOF

rm -rf "$DIST/stage"
echo "built $DIST/$ZIP (sha1 $SHA) and $DIST/repo.xml"
