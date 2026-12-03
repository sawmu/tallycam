#!/bin/sh
# Offline, loopback-only test fixtures. Never import a CA into a system trust store.
set -eu
cd "$(dirname "$0")/.."
swift build --product wss-smoke
binary="$(swift build --show-bin-path)/wss-smoke"
umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
name="$(uuidgen | tr '[:upper:]' '[:lower:]').tallycam.invalid"
make_ca() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3 -subj "/CN=$1" \
        -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
        -keyout "$1.key" -out "$1.pem" 2>/dev/null
    openssl x509 -in "$1.pem" -outform DER -out "$1.der"
}
make_leaf() {
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$name" -keyout leaf.key -out leaf.csr 2>/dev/null
    openssl x509 -req -in leaf.csr -CA host.pem -CAkey host.key -CAcreateserial -days 2 \
        -extfile leaf.ext -out leaf.pem 2>/dev/null
    openssl pkcs12 -export -inkey leaf.key -in leaf.pem -out leaf.p12 -passout pass:probe \
        -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
}
cat >leaf.ext <<EOF
subjectAltName=DNS:$name
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
EOF
make_ca host
make_ca other
make_leaf
pin="$(shasum -a 256 host.der | cut -d' ' -f1)"
other_pin="$(shasum -a 256 other.der | cut -d' ' -f1)"
"$binary" leaf.p12 host.der "$name" "$pin" accept
"$binary" leaf.p12 host.der "$name" "$pin" accept
make_leaf
"$binary" leaf.p12 host.der "$name" "$pin" accept
"$binary" leaf.p12 other.der "$name" "$other_pin" reject
"$binary" leaf.p12 host.der "$name" "$other_pin" reject
"$binary" leaf.p12 host.der wrong.tallycam.invalid "$pin" reject
