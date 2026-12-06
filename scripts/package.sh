#!/bin/bash
# Build the plugin zip and the Lyrion repository file (repo.xml).
#
#   scripts/package.sh <version> <owner/repo>
#   e.g. scripts/package.sh 0.3.1 attiamohammedali-byte/lms-snapcast-bridge
#
# Writes releases/SnapcastBridge-<version>.zip and repo.xml. Commit both to
# main: Lyrion downloads the zip straight from the repository.
set -euo pipefail

VERSION=${1:?version}
REPO=${2:?owner/repo}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST=$ROOT/dist
OUT=$ROOT/releases
ZIP=SnapcastBridge-$VERSION.zip

rm -rf "$DIST" && mkdir -p "$DIST/stage" "$OUT"
cp -r "$ROOT/SnapcastBridge" "$DIST/stage/"

PLUGIN=$DIST/stage/SnapcastBridge
sed -i "s#<version>[^<]*</version>#<version>$VERSION</version>#" "$PLUGIN/install.xml"
chmod 755 "$PLUGIN"/squeezelite/*/squeezelite "$PLUGIN"/helper/*.pl

(cd "$DIST/stage" && zip -qrX "$OUT/$ZIP" SnapcastBridge)
SHA=$(sha1sum "$OUT/$ZIP" | cut -d' ' -f1)

cat > "$ROOT/repo.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<extensions>
	<details>
		<title lang="EN">Snapcast Bridge</title>
	</details>
	<plugins>
		<plugin name="SnapcastBridge" version="$VERSION" minTarget="8.0" maxTarget="*">
			<title lang="EN">Snapcast Bridge</title>
			<desc lang="EN">Use Snapcast groups as Lyrion players. Includes squeezelite for x86_64, ARM64 and ARMv7.</desc>
			<changes lang="EN">https://github.com/$REPO/commits/main</changes>
			<creator>Snapcast Bridge contributors</creator>
			<category>hardware</category>
			<link>https://github.com/$REPO</link>
			<url>https://raw.githubusercontent.com/$REPO/main/releases/$ZIP</url>
			<sha>$SHA</sha>
		</plugin>
	</plugins>
</extensions>
EOF

rm -rf "$DIST"
sed -i "s#<version>[^<]*</version>#<version>$VERSION</version>#" "$ROOT/SnapcastBridge/install.xml"
echo "built releases/$ZIP (sha1 $SHA) and repo.xml"
