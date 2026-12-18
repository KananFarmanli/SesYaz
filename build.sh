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
SEARCH_LIST=()
LOCAL_KC="$HOME/Library/Keychains/sesyaz-signing.keychain-db"
restore_search_list() {
    [[ ${#SEARCH_LIST[@]} -gt 0 ]] && security list-keychains -d user -s "${SEARCH_LIST[@]}"
    SEARCH_LIST=()
}
if [[ -z "${SIGN_IDENTITY:-}" && -f "$LOCAL_KC" ]]; then
    security unlock-keychain -p sesyaz "$LOCAL_KC"
    IDENTITY="SesYaz Local"
    KEYCHAIN_ARGS=(--keychain "$LOCAL_KC")
    # codesign находит сертификат только в связках из списка поиска, даже с --keychain.
    # Добавляем нашу связку на время подписи, потом возвращаем список как был.
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line#\"}"; line="${line%\"}"
        [[ -n "$line" ]] && SEARCH_LIST+=("$line")
    done < <(security list-keychains -d user)
    trap restore_search_list EXIT
    security list-keychains -d user -s ${SEARCH_LIST[@]+"${SEARCH_LIST[@]}"} "$LOCAL_KC"
fi
echo "==> Подпись (${IDENTITY})"
codesign --force --sign "$IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"
restore_search_list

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
