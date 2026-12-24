#!/bin/bash
# Один раз создаёт постоянную подпись для HandControl. С ней macOS помнит выданные разрешения
# после пересборки. Ключ лежит в отдельной связке на этом компьютере, в репозиторий не попадает.
set -euo pipefail
dir="$HOME/Library/Application Support/HandControl/signing"
chain="$dir/handcontrol.keychain-db"
[ -e "$chain" ] && { echo "Подпись уже есть: $chain"; exit 0; }
umask 077
mkdir -p "$dir"
tmp=$(mktemp -d)
trap 'rm -f "$tmp"/key.pem "$tmp"/cert.pem "$tmp"/id.p12 "$tmp"/conf; rmdir "$tmp"' EXIT
/usr/bin/openssl rand -hex 24 > "$dir/password"
pass=$(cat "$dir/password")
cat > "$tmp/conf" <<'C'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = HandControl Local Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/conf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -out "$tmp/id.p12" -passout "file:$dir/password"
security create-keychain -p "$pass" "$chain"
security set-keychain-settings "$chain"
security import "$tmp/id.p12" -k "$chain" -P "$pass" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$chain" >/dev/null
/usr/bin/openssl x509 -in "$tmp/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' > "$dir/identity"
echo "Подпись создана: $chain"
