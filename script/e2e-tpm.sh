#!/bin/sh
# End-to-end check for `knife bootstrap --tpm-agent`.
#
# Manual and environment-gated: it needs a running Chef Infra Server
# implementation (Microwave is enough) and a fresh Debian node with a TPM 2.0.
# It is deliberately not part of CI and skips unless TPM_E2E=1.
#
# Required environment:
#   TPM_E2E_HOST        SSH target (hostname or IP; user is TPM_E2E_SSH_USER)
#   TPM_E2E_NODE        Chef node/client name to bootstrap
#   TPM_E2E_SERVER_URL  Chef server base URL, without /organizations/...
#   TPM_E2E_ORG         organization name appended to the server URL
#   TPM_E2E_USER        knife user name (client_name in the temporary config)
#   TPM_E2E_USER_KEY    path to that user's private key (used in place)
#
# Optional environment:
#   TPM_E2E_SSH_USER    SSH login user (also passed to knife as -x)
#   TPM_E2E_SSH_KEY     SSH identity file (also passed to knife as -i)
#   TPM_E2E_SSH_PORT    SSH port (also passed to knife as -p)
#   TPM_E2E_RUN_LIST    run list for the bootstrap; omitted when empty
#   TPM_E2E_SSL_VERIFY_MODE  "none" to disable TLS verification
#
# The operator key is never copied or printed. The generated knife config is
# written with mode 0600 inside a private temporary directory and removed by
# the exit trap.

set -eu

if [ "${TPM_E2E:-0}" != "1" ]; then
  printf 'SKIP: set TPM_E2E=1 and the TPM_E2E_* variables to run the end-to-end harness\n'
  exit 0
fi

: "${TPM_E2E_HOST:?TPM_E2E_HOST must be set}"
: "${TPM_E2E_NODE:?TPM_E2E_NODE must be set}"
: "${TPM_E2E_SERVER_URL:?TPM_E2E_SERVER_URL must be set}"
: "${TPM_E2E_ORG:?TPM_E2E_ORG must be set}"
: "${TPM_E2E_USER:?TPM_E2E_USER must be set}"
: "${TPM_E2E_USER_KEY:?TPM_E2E_USER_KEY must be set}"

die() {
  printf 'TPM E2E: FAIL: %s\n' "$*" >&2
  exit 1
}

for tool in bundle ssh mktemp tail grep tee; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"
done

script_dir=$(CDPATH='' cd "$(dirname "$0")" && pwd) || die "cannot resolve the script directory"
repo_root=$(CDPATH='' cd "$script_dir/.." && pwd) || die "cannot resolve the repository root"
cd "$repo_root" || die "cannot enter $repo_root"
[ -f Gemfile ] || die "$repo_root does not look like the plugin checkout (no Gemfile)"

# Resolve the operator key once so the temporary config does not depend on the
# working directory. The file is referenced, not read or copied.
case "$TPM_E2E_USER_KEY" in
  /*) ;;
  *)
    key_dir=$(CDPATH='' cd "$(dirname "$TPM_E2E_USER_KEY")" && pwd) \
      || die "cannot resolve the directory of TPM_E2E_USER_KEY"
    TPM_E2E_USER_KEY="$key_dir/$(basename "$TPM_E2E_USER_KEY")"
    ;;
esac
[ -f "$TPM_E2E_USER_KEY" ] || die "TPM_E2E_USER_KEY does not exist"
[ -r "$TPM_E2E_USER_KEY" ] || die "TPM_E2E_USER_KEY is not readable"

case "$TPM_E2E_ORG" in
  */*) die "TPM_E2E_ORG must be a single organization name" ;;
esac

server_url=${TPM_E2E_SERVER_URL%/}
case "$server_url" in
  */organizations/"$TPM_E2E_ORG") ;;
  */organizations/*)
    die "TPM_E2E_SERVER_URL names a different organization than TPM_E2E_ORG"
    ;;
  *) server_url="$server_url/organizations/$TPM_E2E_ORG" ;;
esac

ssl_mode=${TPM_E2E_SSL_VERIFY_MODE:-verify_peer}
case "$ssl_mode" in
  none | verify_none) ssl_mode=verify_none ;;
  verify_peer) ;;
  *) die "TPM_E2E_SSL_VERIFY_MODE must be verify_peer or none" ;;
esac

# ---------------------------------------------------------------- temp files

umask 077
tmp_base=${TMPDIR:-/tmp}
tmp_base=${tmp_base%/}
tmpdir=$(mktemp -d "$tmp_base/knife-tpm-e2e.XXXXXX") || die "mktemp failed"
config="$tmpdir/knife.rb"
bootstrap_log="$tmpdir/bootstrap.log"
node_log="$tmpdir/node.log"
status_file="$tmpdir/status"
bootstrap_started=0

cleanup() {
  status=$?
  trap - EXIT
  if [ "$status" -ne 0 ] && [ "$bootstrap_started" -eq 1 ]; then
    if [ -f "$bootstrap_log" ]; then
      printf '\n--- knife bootstrap output ---\n' >&2
      cat "$bootstrap_log" >&2 || true
    fi
    printf '\n--- journalctl -u chef-tpm-agent (last 100 lines) ---\n' >&2
    remote_ssh "sudo -n journalctl -u chef-tpm-agent -n 100 --no-pager" 1>&2 2>&1 || true
  fi
  rm -rf "$tmpdir"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# config_value rejects characters that would need escaping inside a
# double-quoted Chef config string. URLs, names and paths do not contain them.
config_value() {
  case "$2" in
    *'"'* | *\\* | *[[:cntrl:]]*)
      die "$1 contains a quote, backslash or control character"
      ;;
  esac
  printf '%s "%s"\n' "$1" "$2" >>"$config"
}

: >"$config"
config_value chef_server_url "$server_url"
config_value node_name "$TPM_E2E_USER"
config_value client_key "$TPM_E2E_USER_KEY"
if [ "$ssl_mode" = "verify_none" ]; then
  printf 'ssl_verify_mode :verify_none\n' >>"$config"
fi
chmod 600 "$config"

# ------------------------------------------------------------------ helpers

# remote_ssh runs one command string remotely over SSH. Every remote command
# in this harness needs root: the agent socket is 0600 and /etc/cinc is
# root-owned.
remote_ssh() {
  [ "$#" -eq 1 ] || die "internal error: remote_ssh expects exactly one command"
  remote_command=$1
  set -- -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new
  if [ -n "${TPM_E2E_SSH_KEY:-}" ]; then
    set -- -i "$TPM_E2E_SSH_KEY" "$@"
  fi
  if [ -n "${TPM_E2E_SSH_USER:-}" ]; then
    set -- -l "$TPM_E2E_SSH_USER" "$@"
  fi
  if [ -n "${TPM_E2E_SSH_PORT:-}" ]; then
    set -- -p "$TPM_E2E_SSH_PORT" "$@"
  fi
  # shellcheck disable=SC2029 # the command is intentionally expanded locally
  ssh "$@" "$TPM_E2E_HOST" "$remote_command"
}

run_bootstrap() {
  set -- "$TPM_E2E_HOST" -N "$TPM_E2E_NODE" --tpm-agent -c "$config" --no-color
  if [ -n "${TPM_E2E_RUN_LIST:-}" ]; then
    set -- "$@" -r "$TPM_E2E_RUN_LIST"
  fi
  if [ -n "${TPM_E2E_SSH_USER:-}" ]; then
    set -- "$@" -x "$TPM_E2E_SSH_USER"
  fi
  if [ -n "${TPM_E2E_SSH_KEY:-}" ]; then
    set -- "$@" -i "$TPM_E2E_SSH_KEY"
  fi
  if [ -n "${TPM_E2E_SSH_PORT:-}" ]; then
    set -- "$@" -p "$TPM_E2E_SSH_PORT"
  fi
  bundle exec knife bootstrap "$@"
}

check_after_bootstrap() {
  remote_ssh "sudo -n sh -s" <<'EOS'
set -eu
fail() { printf 'node check failed: %s\n' "$*" >&2; exit 1; }

[ ! -e /etc/cinc/client.pem ] || fail "/etc/cinc/client.pem must not exist"
[ -f /etc/cinc/client.pub.pem ] || fail "/etc/cinc/client.pub.pem is missing"
[ -f /etc/cinc/client.rb ] || fail "/etc/cinc/client.rb is missing"
[ -S /run/chef-tpm/agent.sock ] || fail "/run/chef-tpm/agent.sock is missing"

SSH_AUTH_SOCK=/run/chef-tpm/agent.sock timeout 10 ssh-add -l >/dev/null 2>&1 \
  || fail "ssh-add -l failed over /run/chef-tpm/agent.sock"

cinc=/usr/bin/cinc-client
if [ ! -x "$cinc" ]; then
  cinc=$(command -v cinc-client) || fail "cinc-client is not installed"
fi
version=$("$cinc" -v 2>&1) || fail "cinc-client -v failed"
printf '%s\n' "$version" | grep -Eq 'Cinc Client: 19\.' \
  || fail "expected Cinc Client 19, got: $version"

printf 'node checks: OK (%s)\n' "$version"
EOS
}

restart_agent_and_rerun() {
  printf 'restarting chef-tpm-agent.service on %s\n' "$TPM_E2E_HOST"
  remote_ssh "sudo -n systemctl restart chef-tpm-agent.service"

  remote_ssh "sudo -n sh -s" <<'EOS'
set -eu
fail() { printf 'post-restart check failed: %s\n' "$*" >&2; exit 1; }

waited=0
while [ ! -S /run/chef-tpm/agent.sock ]; do
  [ "$waited" -lt 20 ] || fail "/run/chef-tpm/agent.sock did not reappear"
  sleep 1
  waited=$((waited + 1))
done

SSH_AUTH_SOCK=/run/chef-tpm/agent.sock timeout 10 ssh-add -l >/dev/null 2>&1 \
  || fail "ssh-add -l failed after the agent restart"

cinc=/usr/bin/cinc-client
if [ ! -x "$cinc" ]; then
  cinc=$(command -v cinc-client) || fail "cinc-client is not installed"
fi

printf 'second cinc-client run after the agent restart\n'
SSH_AUTH_SOCK=/run/chef-tpm/agent.sock "$cinc" \
  --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json
EOS
}

# -------------------------------------------------------------------- run

printf 'bootstrapping %s as %s with --tpm-agent\n' "$TPM_E2E_HOST" "$TPM_E2E_NODE"
bootstrap_started=1
{
  set +e
  run_bootstrap
  rc=$?
  set -e
  printf '%s\n' "$rc" >"$status_file"
} 2>&1 | tee "$bootstrap_log"
knife_status=$(cat "$status_file")
[ "$knife_status" -eq 0 ] || die "knife bootstrap exited with status $knife_status"

check_after_bootstrap

printf 'checking knife node show %s\n' "$TPM_E2E_NODE"
if ! bundle exec knife node show "$TPM_E2E_NODE" -c "$config" --no-color >"$node_log" 2>&1; then
  cat "$node_log" >&2 || true
  die "knife node show failed"
fi
if ! grep -Fq "$TPM_E2E_NODE" "$node_log"; then
  cat "$node_log" >&2 || true
  die "knife node show did not mention $TPM_E2E_NODE"
fi

restart_agent_and_rerun

printf 'TPM E2E: PASS\n'
