#!/bin/sh
# Phase A of knife-tpm-bootstrap: give a fresh Debian node a Cinc client
# identity whose private key lives only in the node's TPM 2.0.
#
# POSIX sh, `set -eu`. Every diagnostic goes to stderr; the single line
#   MWC-TPM-PUBKEY <base64 PEM>
# is the only thing ever written to stdout, so the knife plugin can capture
# the public key unambiguously over the Train connection.
#
# The renderer in provision.rb prepends single-quoted assignments for
# TPM_AGENT_VERSION, TPM_AGENT_SHA256_AMD64, TPM_AGENT_SHA256_ARM64,
# TPM_AGENT_URL and TPM_NO_INSTALL before this file.
#
# Idempotent: an existing agent installation, systemd units and TPM key are
# reused, and their public key is printed again.

set -eu

KEY_DIR=/var/lib/chef-tpm
KEY_FILE="$KEY_DIR/client.tpm"
SOCKET=/run/chef-tpm/agent.sock
UNIT_DIR=/etc/systemd/system
INSTALL_DIR=/usr/local/bin
AGENT_URL_BASE="https://github.com/Foxboron/ssh-tpm-agent/releases/download"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# Defaults so the script also runs standalone; the renderer always sets all
# five variables.
: "${TPM_AGENT_VERSION:=}"
: "${TPM_AGENT_SHA256_AMD64:=}"
: "${TPM_AGENT_SHA256_ARM64:=}"
: "${TPM_AGENT_URL:=}"
: "${TPM_NO_INSTALL:=0}"

# Keep the real stdout on fd 3 and redirect everything else to stderr.
exec 3>&1 1>&2

# ---------------------------------------------------------------- preflight

[ "$(id -u)" -eq 0 ] || fail "this script must run as root"

[ -f /etc/debian_version ] || fail "/etc/debian_version is missing; TPM mode supports Debian only"

command -v systemctl >/dev/null 2>&1 || fail "systemctl not found; systemd is required"

[ -c /dev/tpmrm0 ] || fail "/dev/tpmrm0 not found; no TPM 2.0 device is available"

command -v ssh-keygen >/dev/null 2>&1 || fail "ssh-keygen not found; openssh-client is required"

arch="$(dpkg --print-architecture)" || fail "dpkg --print-architecture failed"
case "$arch" in
  amd64 | arm64) ;;
  *)
    fail "unsupported architecture '$arch'; TPM mode supports amd64 and arm64 only"
    ;;
esac

# ------------------------------------------------- ssh-tpm-agent installation

ensure_download_tool() {
  command -v curl >/dev/null 2>&1 && return 0
  command -v wget >/dev/null 2>&1 && return 0

  # Neither downloader is present: install curl and the CA bundle it needs
  # so the tarball below can be fetched over verified HTTPS. apt output
  # lands on stderr through the global redirect above.
  apt-get update || fail "apt-get update failed"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl \
    || fail "could not install ca-certificates and curl"
  command -v curl >/dev/null 2>&1 && return 0
  command -v wget >/dev/null 2>&1 && return 0
  fail "no HTTPS download tool available (need curl or wget)"
}

install_agent_binaries() {
  if [ -n "$TPM_AGENT_URL" ]; then
    url="$TPM_AGENT_URL"
  else
    [ -n "$TPM_AGENT_VERSION" ] || fail "TPM_AGENT_VERSION is not set; cannot build the download URL"
    url="$AGENT_URL_BASE/v$TPM_AGENT_VERSION/ssh-tpm-agent-v$TPM_AGENT_VERSION-linux-$arch.tar.gz"
  fi

  case "$url" in https://*) ;; *) fail "refusing non-HTTPS agent URL: $url" ;; esac

  case "$arch" in
    amd64) sha256="$TPM_AGENT_SHA256_AMD64" ;;
    arm64) sha256="$TPM_AGENT_SHA256_ARM64" ;;
  esac
  [ -n "$sha256" ] || fail "no pinned SHA-256 provided for $arch; refusing an unverified download"

  ensure_download_tool

  tarball="$(mktemp)" || fail "mktemp failed"
  unpack_dir="$(mktemp -d)" || fail "mktemp -d failed"

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --proto '=https' --proto-redir '=https' -o "$tarball" "$url" \
      || fail "download failed: $url"
  else
    wget -q -O "$tarball" "$url" || fail "download failed: $url"
  fi

  printf '%s  %s\n' "$sha256" "$tarball" | sha256sum -c - >/dev/null \
    || fail "SHA-256 mismatch for $url"

  tar -xzf "$tarball" -C "$unpack_dir" || fail "could not extract the ssh-tpm-agent tarball"

  for binary in ssh-tpm-agent ssh-tpm-keygen ssh-tpm-add; do
    if [ -f "$unpack_dir/$binary" ]; then
      src="$unpack_dir/$binary"
    elif [ -f "$unpack_dir/ssh-tpm-agent/$binary" ]; then
      # upstream release tarballs nest the binaries in a directory
      src="$unpack_dir/ssh-tpm-agent/$binary"
    else
      fail "$binary not found in the tarball"
    fi
    install -m 0755 "$src" "$INSTALL_DIR/$binary" || fail "could not install $binary to $INSTALL_DIR"
  done

  rm -rf "$tarball" "$unpack_dir"
}

case "$TPM_NO_INSTALL" in
  1)
    command -v ssh-tpm-agent >/dev/null 2>&1 \
      || fail "TPM_NO_INSTALL is set but ssh-tpm-agent is not installed"
    command -v ssh-tpm-keygen >/dev/null 2>&1 \
      || fail "TPM_NO_INSTALL is set but ssh-tpm-keygen is not installed"
    ;;
  *)
    if ! command -v ssh-tpm-agent >/dev/null 2>&1 \
      || ! command -v ssh-tpm-keygen >/dev/null 2>&1; then
      install_agent_binaries
    fi
    ;;
esac

# ------------------------------------------------------ key dir and units

install -d -m 0700 "$KEY_DIR" || fail "could not create $KEY_DIR"

cat > "$UNIT_DIR/chef-tpm-agent.socket" <<'EOF' || fail "could not write $UNIT_DIR/chef-tpm-agent.socket"
[Unit]
Description=Chef TPM ssh-agent socket

[Socket]
ListenStream=/run/chef-tpm/agent.sock
SocketMode=0600
DirectoryMode=0700
Service=chef-tpm-agent.service

[Install]
WantedBy=sockets.target
EOF

cat > "$UNIT_DIR/chef-tpm-agent.service" <<'EOF' || fail "could not write $UNIT_DIR/chef-tpm-agent.service"
[Unit]
Description=Chef TPM ssh-agent
Requires=chef-tpm-agent.socket

[Service]
ExecStart=/usr/local/bin/ssh-tpm-agent --key-dir /var/lib/chef-tpm
Restart=on-failure
EOF

systemctl daemon-reload || fail "systemctl daemon-reload failed"

# ----------------------------------------------------------- TPM client key

# TPM mode is for fresh nodes: a leftover identity file means another
# identity already owns this host, and it must not be replaced silently.
if [ -f /etc/cinc/client.pem ]; then
  fail "/etc/cinc/client.pem exists; refusing to replace an existing identity"
fi

if [ ! -f "$KEY_FILE" ]; then
  if [ ! -f "$KEY_DIR/client" ]; then
    # ssh-tpm-keygen -f DIR/client writes DIR/client.tpm (TPM-sealed, 0600)
    # and DIR/client.pub. -N '' with no TTY on stdin yields a PIN-less key.
    ssh-tpm-keygen -t rsa -b 2048 -N '' -f "$KEY_DIR/client" </dev/null \
      || fail "ssh-tpm-keygen could not create the client TPM key"
  fi
  # Normalize: if the key was written without the .tpm extension, rename it.
  if [ ! -f "$KEY_FILE" ] && [ -f "$KEY_DIR/client" ]; then
    mv "$KEY_DIR/client" "$KEY_FILE" || fail "could not rename $KEY_DIR/client to $KEY_FILE"
  fi
fi

[ -f "$KEY_FILE" ] || fail "$KEY_FILE is missing; key generation failed"

# ------------------------------------------------------------ agent readiness

systemctl enable --now chef-tpm-agent.socket \
  || fail "could not enable and start chef-tpm-agent.socket"

waited=0
while [ ! -S "$SOCKET" ]; do
  [ "$waited" -lt 10 ] || fail "$SOCKET did not appear within 10 seconds"
  sleep 1
  waited=$((waited + 1))
done

# `timeout` (coreutils) bounds the probe: when chef-tpm-agent.service fails
# to start, the socket keeps listening but nothing ever answers, and
# ssh-add would otherwise block forever.
SSH_AUTH_SOCK="$SOCKET" timeout 10 ssh-add -l >/dev/null 2>&1 \
  || fail "ssh-tpm-agent did not list any key over $SOCKET"

# ------------------------------------------------------------- marker output

pem="$(ssh-tpm-keygen --print-pubkey "$KEY_FILE" | ssh-keygen -e -m pem)" \
  || fail "could not export the client public key as PEM"

printf 'MWC-TPM-PUBKEY %s\n' "$(printf '%s' "$pem" | base64 | tr -d '\n')" >&3
