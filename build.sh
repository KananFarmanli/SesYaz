#!/bin/bash
# Собирает SesYaz.app. Xcode не нужен — хватит Command Line Tools (xcode-select --install).
#   ./build.sh           — собрать в ./build/SesYaz.app
#   ./build.sh install   — собрать и положить в /Applications
# Подпись: если есть сертификат из ./make-cert.sh, приложение подписывается им —
# тогда разрешения macOS не слетают после пересборки. Иначе — разовая подпись (ad-hoc).
# Свой сертификат из «Связки ключей»: SIGN_IDENTITY="Имя сертификата" ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Компиляция (release)…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/SesYaz.app"
echo "==> Собираю $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SesYaz" "$APP/Contents/MacOS/SesYaz"
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="${SIGN_IDENTITY:--}"
KEYCHAIN_ARGS=()
LOCAL_KC="$HOME/Library/Keychains/sesyaz-signing.keychain-db"
if [[ -z "${SIGN_IDENTITY:-}" && -f "$LOCAL_KC" ]]; then
    security unlock-keychain -p sesyaz "$LOCAL_KC"
    IDENTITY="SesYaz Local"
    KEYCHAIN_ARGS=(--keychain "$LOCAL_KC")
fi
echo "==> Подпись (${IDENTITY})"
codesign --force --sign "$IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"

if [[ "${1:-}" == "install" ]]; then
    echo "==> Копирую в /Applications"
    pkill -x SesYaz 2>/dev/null || true
    rm -rf /Applications/SesYaz.app
    ditto "$APP" /Applications/SesYaz.app
    echo "Готово: /Applications/SesYaz.app"
    echo "Запуск: open /Applications/SesYaz.app"
else
    echo "Готово: $(pwd)/$APP"
    echo "Запуск: open \"$(pwd)/$APP\""
fi
