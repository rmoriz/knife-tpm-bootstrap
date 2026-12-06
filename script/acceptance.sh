#!/bin/sh
set -eu

[ "${TPM_ACCEPTANCE:-0}" = "1" ] || { echo "SKIP: set TPM_ACCEPTANCE=1"; exit 0; }

: "${TPM_HOST:?}" "${TPM_NODE:?}"

knife bootstrap --tpm-agent "$TPM_HOST" -N "$TPM_NODE" -r "${TPM_RUN_LIST:-recipe[base]}"

ssh "$TPM_HOST" "sudo -n sh -c 'test ! -e /etc/cinc/client.pem'"
ssh "$TPM_HOST" "sudo -n sh -c 'test -S /run/chef-tpm/agent.sock'"
ssh "$TPM_HOST" "sudo -n sh -c 'SSH_AUTH_SOCK=/run/chef-tpm/agent.sock ssh-add -l >/dev/null'"
knife node show "$TPM_NODE"
echo "TPM acceptance: PASS"
