#!/bin/sh
# Construit dist/MacPanel-<version>.dmg, à partager ou à joindre à une release GitHub.
set -e
cd "$(dirname "$0")/.."
# Signature locale : un certificat « Apple Development » n'est pas fait pour la
# distribution, et il inscrirait le nom de son titulaire dans l'app partagée.
IDENTITY=- scripts/build.sh
VERSION=$(plutil -extract CFBundleShortVersionString raw dist/MacPanel.app/Contents/Info.plist)
DMG="dist/MacPanel-$VERSION.dmg"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
# Les symboles de débogage contiennent les chemins du Mac de construction, donc le nom de l'utilisateur.
strip -S -x dist/MacPanel.app/Contents/MacOS/MacPanel 2>/dev/null
codesign --force --options runtime --timestamp=none --sign - dist/MacPanel.app
if grep -rqa "/Users/$(id -un)" dist/MacPanel.app; then echo "L'app contient encore le nom de l'utilisateur : .dmg non créé." >&2; exit 1; fi
# mktemp crée un dossier privé : sans ce droit, l'image ne s'ouvrirait que pour son auteur.
chmod 755 "$STAGE"
# mv et non cp : une seconde app de même identifiant troublerait les autorisations de macOS.
mv dist/MacPanel.app "$STAGE/MacPanel.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname MacPanel -srcfolder "$STAGE" -format UDZO "$DMG"
hdiutil verify -quiet "$DMG"
echo "Prêt : $DMG"
