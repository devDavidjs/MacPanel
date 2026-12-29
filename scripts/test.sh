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
grep -hE 'error:|warning:|Executed [0-9]+ tests' "$OUT/app.log" "$OUT/tests.log" | grep -v appintents | sort -u
exit $status
