#!/bin/sh
# Construit dist/MacPanel.app. Avec --install, la place dans /Applications.
# La version vient de VERSION, sinon du dernier tag Git, sinon de project.yml.
set -e
cd "$(dirname "$0")/.."
[ -n "$VERSION" ] || VERSION=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//')
xcodegen -q
xcodebuild build -project MacPanel.xcodeproj -scheme MacPanel -configuration Release -derivedDataPath "${DERIVED:-build}/release" -quiet ${VERSION:+MARKETING_VERSION="$VERSION"}
mkdir -p dist
ditto "${DERIVED:-build}/release/Build/Products/Release/MacPanel.app" dist/MacPanel.app
# Une signature stable évite de redonner l'accès complet au disque à chaque version.
[ -n "$IDENTITY" ] || IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')
codesign --force --options runtime --timestamp=none --sign "${IDENTITY:--}" dist/MacPanel.app
codesign --verify --strict dist/MacPanel.app
echo "Prête : dist/MacPanel.app"
if [ "$1" = "--install" ]; then
  osascript -e 'quit app id "fr.mymacpanel.MacPanel"' >/dev/null 2>&1 || true
  # La fermeture n'est pas immédiate : on attend avant de remplacer l'app.
  tries=0
  while pgrep -f "^/Applications/MacPanel.app/Contents/MacOS/MacPanel" >/dev/null; do
    tries=$((tries + 1))
    [ $tries -gt 20 ] && { echo "Quitte MacPanel puis relance l'installation."; exit 1; }
    sleep 0.5
  done
  # Remplacement complet, et une seule copie sur le disque : deux apps de même
  # identifiant troubleraient les autorisations de macOS.
  rm -rf /Applications/MacPanel.app
  mv dist/MacPanel.app /Applications/MacPanel.app
  open /Applications/MacPanel.app
  echo "Installée : /Applications/MacPanel.app"
fi
