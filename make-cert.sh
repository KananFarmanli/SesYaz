#!/bin/bash
# Один раз создаёт локальный сертификат «SesYaz Local» для подписи приложения.
#
# Зачем: macOS привязывает разрешения (Мониторинг ввода, Универсальный доступ, Микрофон)
# к подписи приложения. Без сертификата каждая пересборка получает новую подпись,
# и разрешения приходится выдавать заново. С сертификатом подпись всегда одна и та же.
#
# Сертификат лежит в отдельной связке ключей (не в «Входе»), в ней больше ничего нет.
# Удалить: security delete-keychain ~/Library/Keychains/sesyaz-signing.keychain-db
set -euo pipefail

NAME="SesYaz Local"
KC="$HOME/Library/Keychains/sesyaz-signing.keychain-db"
PASS="sesyaz" # пароль этой отдельной связки; build.sh открывает её им же

if [[ -f "$KC" ]]; then
    echo "Сертификат уже есть: $KC"
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

echo "==> Создаю сертификат «${NAME}»"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/cert.p12" -passout "pass:$PASS" -name "$NAME"

echo "==> Кладу его в отдельную связку ключей"
security create-keychain -p "$PASS" "$KC"
security set-keychain-settings "$KC" # без автоматической блокировки
security unlock-keychain -p "$PASS" "$KC"
security import "$TMP/cert.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KC" >/dev/null

echo "Готово. Теперь ./build.sh install подписывает приложение этим сертификатом."
