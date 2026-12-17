#!/bin/bash
# Запускает тесты. Xcode не нужен: Swift Testing есть и в Command Line Tools,
# но SwiftPM без Xcode не находит его сам — подсказываем, где лежит.
# -disable-cross-import-overlays: в Command Line Tools нет модуля _Testing_Foundation,
# и без этого флага тест с `import Foundation` не собирается.
#   ./test.sh                 — все тесты
#   ./test.sh --filter Config — только подходящие по имени
set -euo pipefail
cd "$(dirname "$0")"

F="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ ! -d "$F/Testing.framework" ]]; then
    F="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
fi
exec swift test \
    -Xswiftc -F -Xswiftc "$F" \
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
    -Xlinker -F -Xlinker "$F" \
    -Xlinker -rpath -Xlinker "$F" \
    "$@"
