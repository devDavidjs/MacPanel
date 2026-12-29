#!/bin/sh
# Publie une version : tests et .dmg sur ce Mac, puis envoi du code et de la release avec le .dmg.
# Usage : scripts/release.sh 1.3
set -e
cd "$(dirname "$0")/.."
stop() { echo "$1" >&2; exit 1; }
VERSION=$1
TAG="v$VERSION"
echo "$VERSION" | grep -qE '^[0-9]+(\.[0-9]+)+$' || stop "Usage : scripts/release.sh 1.3"
[ "$(git branch --show-current)" = main ] || stop "Passe d'abord sur la branche main."
[ -z "$(git status --porcelain)" ] || stop "Enregistre d'abord tes changements dans un commit."
git fetch -q origin main
git merge-base --is-ancestor origin/main HEAD || stop "GitHub contient des commits absents d'ici : lance git pull."
if gh release view "$TAG" >/dev/null 2>&1; then stop "La version $VERSION est déjà publiée."; fi
# Le tag peut déjà exister ici si un envoi précédent a été interrompu.
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  [ "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse HEAD)" ] || stop "Le tag $TAG existe déjà sur un autre commit."
fi

scripts/test.sh
VERSION=$VERSION scripts/dmg.sh
(cd dist && shasum -a 256 "MacPanel-$VERSION.dmg" >SHA256.txt)

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git tag "$TAG"
git push --atomic origin main "$TAG"
gh release create "$TAG" "dist/MacPanel-$VERSION.dmg" dist/SHA256.txt --verify-tag --title "MacPanel $VERSION" --notes-file scripts/release-notes.md
