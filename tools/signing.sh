#!/bin/zsh
# Clodex's own code-signing identity on this Mac (owner 30.11.2026): tools/signing.sh BUNDLE_ID → prints its SHA-1;
# tools/build-clt.sh signs every build with it (`codesign --keychain "$(tools/signing.sh --keychain)" --sign <SHA-1>`).
# Why: macOS keeps the Accessibility, Microphone and Speech Recognition permissions for the app's designated
# requirement. Signed ad hoc, that is the build's own hash (cdhash), new with every build, so each update lost them;
# signed with the same certificate it is «identifier … and certificate leaf = H"…"», the same for every build.
# The certificate is self-signed (no Apple ID; macOS does not trust it, which signing does not need) and lives in a
# keychain of its own, ~/Library/Application Support/Clodex/Signing/signing.keychain-db, never in the login keychain's
# search list; its random password is the file beside it (0600), so nothing asks for a password. Made once; when it is
# made, Clodex's old permissions (granted to an ad hoc hash) are reset, so macOS asks again once instead of refusing
# quietly. Removing Clodex keeps this folder: a reinstall keeps the permissions.
set -eu
DIR="$HOME/Library/Application Support/Clodex/Signing"
KC="$DIR/signing.keychain-db"
PASS="$DIR/password"
NAME="Clodex Local Signing"
if [[ ${1:-} == --keychain ]]; then print -r -- "$KC"; exit 0; fi
BUNDLE_ID=${1:-com.robrogurus.Clodex}
SSL=/usr/bin/openssl   # LibreSSL: Homebrew's OpenSSL 3+ writes a PKCS#12 that `security import` refuses

find_identity() { security find-identity -p codesigning "$KC" 2>/dev/null | awk -v n="\"$NAME\"" 'index($0, n) { print $2; exit }' }

made=0
if [[ ! -s $PASS || ! -f $KC ]]; then
  mkdir -p "$DIR"
  chmod 700 "$DIR"
  [[ -f $KC ]] && mv "$KC" "$DIR/signing-$(date +%s).keychain-db"   # its password is gone: kept aside, not used
  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  (umask 077; $SSL rand -hex 24 > "$PASS")
  p12pass=$($SSL rand -hex 16)
  print -r -- "[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning" > "$tmp/cert.cnf"
  $SSL req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  $SSL pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" -out "$tmp/id.p12" -passout "pass:$p12pass"
  security create-keychain -p "$(<"$PASS")" "$KC"
  security set-keychain-settings "$KC"   # no lock after a timeout or on sleep: a long build must still sign
  security unlock-keychain -p "$(<"$PASS")" "$KC"
  security import "$tmp/id.p12" -k "$KC" -P "$p12pass" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$(<"$PASS")" "$KC" >/dev/null
  made=1
fi
security unlock-keychain -p "$(<"$PASS")" "$KC"
hash=$(find_identity)
[[ -n $hash ]] || { print -u2 "signing: no «$NAME» identity in $KC"; exit 1; }
if (( made )); then
  print -u2 "signing: made «$NAME» ($hash); Clodex's permissions are asked for once more"
  for service in Accessibility Microphone SpeechRecognition; do tccutil reset $service "$BUNDLE_ID" >/dev/null 2>&1 || true; done
fi
print -r -- "$hash"
