#!/bin/sh
# Compile l'app et lance les tests du moteur, en parallèle (dossiers de compilation séparés).
cd "$(dirname "$0")/.." || exit 1
OUT="${DERIVED:-build}"
mkdir -p "$OUT"
xcodegen -q || exit 1
xcodebuild build -project MacPanel.xcodeproj -scheme MacPanel -derivedDataPath "$OUT/app" -quiet >"$OUT/app.log" 2>&1 &
app=$!
xcodebuild test -project MacPanel.xcodeproj -scheme MacPanelTests -derivedDataPath "$OUT/tests" >"$OUT/tests.log" 2>&1 &
tests=$!
status=0
wait $app && echo "App compilée" || { status=1; echo "Échec de compilation de l'app"; }
wait $tests && echo "Tests réussis" || { status=1; echo "Échec des tests"; }
# Un texte ajouté dans le code doit être dans le catalogue de traduction.
mkdir -p "$OUT/textes"
cp Resources/Localizable.xcstrings "$OUT/textes/"
set --
for file in "$OUT"/app/Build/Intermediates.noindex/MacPanel.build/Debug/MacPanel.build/Objects-normal/*/*.stringsdata; do set -- "$@" --stringsdata "$file"; done
xcrun xcstringstool sync "$OUT/textes/Localizable.xcstrings" "$@" || status=1
xcrun xcstringstool print Resources/Localizable.xcstrings | sort >"$OUT/textes/avant"
xcrun xcstringstool print "$OUT/textes/Localizable.xcstrings" | sort >"$OUT/textes/apres"
if diff "$OUT/textes/avant" "$OUT/textes/apres"; then echo "Textes traduits"; else status=1; echo "Textes absents ou en trop dans Resources/Localizable.xcstrings"; fi
grep -hE 'error:|warning:|Executed [0-9]+ tests' "$OUT/app.log" "$OUT/tests.log" | grep -v appintents | sort -u
exit $status
