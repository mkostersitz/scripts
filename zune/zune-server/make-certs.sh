#!/usr/bin/env bash
# Creates the private certificate authority and the HTTPS certificate for the Zune server.
# Run by deploy.sh; does nothing if the files already exist (pass --renew to replace the server
# certificate, --new-ca to start over with a new authority, which every PC must then trust again).
#
#   ~/zune-server/pki/zune-root-ca.key   authority's private key (stays on HomeServer, mode 600)
#   ~/zune-server/pki/zune-root-ca.crt   authority certificate: install on each Zune PC (Set-ZuneSignIn.ps1)
#   ~/zune-server/pki/zune-server.{key,crt}  certificate nginx serves on port 443
#
# The authority is name-constrained: it can only vouch for zune.net and its subdomains, so even if its
# key leaked it could not be used to impersonate any other site to a PC that trusts it.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
mkdir -p pki
cd pki

if [[ "${1:-}" == "--new-ca" ]]; then rm -f zune-root-ca.* zune-server.*; fi
if [[ "${1:-}" == "--renew" ]]; then rm -f zune-server.*; fi

if [[ ! -f zune-root-ca.key ]]; then
  cat > ca.cnf <<'EOF'
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_ca
[dn]
CN = Zune HomeServer private CA (zune.net only)
O = HomeServer
[v3_ca]
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
nameConstraints = critical, permitted;DNS:zune.net, permitted;DNS:.zune.net
EOF
  openssl req -x509 -new -newkey rsa:3072 -nodes -sha256 -days 3650 \
    -keyout zune-root-ca.key -out zune-root-ca.crt -config ca.cnf
  rm -f ca.cnf
  echo "make-certs: created new private CA."
fi

if [[ ! -f zune-server.key ]]; then
  cat > server.cnf <<'EOF'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = login.zune.net
[v3_srv]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:zune.net, DNS:*.zune.net, DNS:*.catalog.zune.net
authorityKeyIdentifier = keyid
subjectKeyIdentifier = hash
EOF
  openssl req -new -newkey rsa:2048 -nodes -sha256 -keyout zune-server.key -out zune-server.csr -config server.cnf
  openssl x509 -req -in zune-server.csr -CA zune-root-ca.crt -CAkey zune-root-ca.key -CAcreateserial \
    -sha256 -days 825 -extfile server.cnf -extensions v3_srv -out zune-server.crt
  rm -f zune-server.csr server.cnf zune-root-ca.srl
  echo "make-certs: created HTTPS certificate for zune.net, *.zune.net, *.catalog.zune.net."
fi

# nginx (root inside its container) reads these through a read-only mount.
chmod 600 zune-root-ca.key zune-server.key
chmod 644 zune-root-ca.crt zune-server.crt
openssl verify -CAfile zune-root-ca.crt zune-server.crt >/dev/null
echo "make-certs: CA fingerprint $(openssl x509 -in zune-root-ca.crt -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)"
echo "make-certs: server certificate valid until $(openssl x509 -in zune-server.crt -noout -enddate | cut -d= -f2)"
