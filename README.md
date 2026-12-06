# knife-tpm-bootstrap

Bootstrap Debian nodes with a Cinc client identity whose private key lives in
the node's TPM 2.0 and nowhere else.

`knife bootstrap --tpm-agent` runs a small provisioning step on the node before
the client is registered: the node generates an RSA-2048 key inside its TPM and
returns only the public half. The client is then created on the server with that
public key, and `cinc-client` signs its API requests through `ssh-tpm-agent` via
`SSH_AUTH_SOCK`. No private key is generated on the server, transmitted, or
written to the node's filesystem.

This is a spike for Debian + TPM 2.0 + Cinc only. The `mwc` (Rust) port is
planned separately and is not part of this repository.

## Status

The plugin is implemented and covered by unit tests. An end-to-end run against
a real Microwave server and a TPM-equipped node is a manual, environment-gated
step (see [Acceptance](#acceptance)).

## Prerequisites

Workstation:

- Ruby `knife` 19.0.x with this plugin loaded. The plugin prepends
  `Chef::Knife::Bootstrap`, so pin knife and re-run the specs on upgrade.
- A connection to the node where phase A can run under `sudo -n` (the default;
  it is skipped only when `use_sudo` is explicitly disabled).

Node:

- Debian 12 or 13, `amd64` or `arm64`, POSIX `sh`, systemd.
- A TPM 2.0 device at `/dev/tpmrm0`, with an owner hierarchy that has no
  password (v1 does not support an owner password).
- `openssh-client` (`ssh-keygen`); `curl` or `wget`, or `apt-get` can install
  `curl` when neither is present.
- No existing `/etc/cinc/client.pem`. TPM mode refuses to replace an existing
  file-based identity; this flow is for fresh nodes.

Server:

- Microwave or another Chef Infra Server API implementation that accepts
  `X-Ops-Sign` 1.3 and RSA verification.
- The knife user needs permission to create clients (`create` on the clients
  container). There is no validator-key fallback; a missing permission surfaces
  as a 403 on the client POST.

## Installation

Build and install the gem into the same Ruby as `knife`:

```sh
gem build knife-tpm-bootstrap.gemspec
gem install knife-tpm-bootstrap-*.gem
```

The plugin registers itself when `chef/knife/bootstrap_tpm` is loaded, which
`knife` does for gems under `chef/knife/`. Verify with:

```sh
knife bootstrap --help | grep tpm
```

## Usage

Bootstrap a fresh node with a run list:

```sh
knife bootstrap --tpm-agent node01.example.com -N node01 -r 'role[base]'
```

With an internal mirror for the `ssh-tpm-agent` tarball and its checksum:

```sh
knife bootstrap --tpm-agent node01.example.com -N node01 \
  --tpm-agent-url https://mirror.example.com/ssh-tpm-agent-v0.9.0-linux-amd64.tar.gz \
  --tpm-agent-sha256-amd64 <hex>
```

When the base image already contains `ssh-tpm-agent`, `ssh-tpm-keygen` and the
systemd units, skip the download:

```sh
knife bootstrap --tpm-agent node01.example.com -N node01 --tpm-no-install
```

TPM mode is opt-in: `knife bootstrap` without `--tpm-agent` behaves exactly as
before.

## Options

| Option | Meaning | Default |
|---|---|---|
| `--tpm-agent` | Enable TPM mode | off |
| `--tpm-agent-url URL` | Override the `ssh-tpm-agent` tarball URL (internal mirror) | pinned GitHub release |
| `--tpm-agent-sha256-amd64 HEX` | SHA-256 of the amd64 tarball | embedded for v0.9.0 |
| `--tpm-agent-sha256-arm64 HEX` | SHA-256 of the arm64 tarball | embedded for v0.9.0 |
| `--tpm-no-install` | Assume binaries and units are already installed | off |

`--tpm-agent` also works with the usual bootstrap flags (`-x`, `-P`, `-i`,
`--sudo`, `-r`, `-E`, `--secret-file`, ...). It cannot be combined with
chef-vault.

## What happens on the node

Phase A runs over the existing knife connection, before `POST /clients`:

1. Preflight: root, Debian, systemd, `/dev/tpmrm0`, `ssh-keygen`, and
   `amd64`/`arm64`. Any mismatch aborts.
2. Install `ssh-tpm-agent` v0.9.0 from the pinned release tarball (or keep an
   existing installation). Phase A refuses any non-HTTPS download URL,
   including an overridden mirror, and verifies the tarball against the pinned
   SHA-256; the mirror URL and hashes are overridable.
3. Write and enable `chef-tpm-agent.socket` and `chef-tpm-agent.service`.
4. Create `/var/lib/chef-tpm` (`0700`) and generate a TPM-sealed RSA-2048 key at
   `/var/lib/chef-tpm/client.tpm` if absent; reuse it otherwise.
5. Start the agent socket at `/run/chef-tpm/agent.sock` (`0600`) and wait until
   `ssh-add -l` lists the key.
6. Print exactly one line on stdout: `MWC-TPM-PUBKEY <base64 PEM>`. All
   diagnostics go to stderr.

The plugin then registers the client with that public key and no `create_key`;
the response contains no private key. An existing client with the same key is
reused. An existing client with a different key triggers the standard overwrite
confirmation, then delete and recreate; a pre-existing node with the same name is
deleted after confirmation as well. The node object is not created here: the
first `cinc-client` run creates it, so the node ACL is owned by its own client.

Phase B is the normal bootstrap script, using a vendored Cinc template:

1. Install Cinc through `https://omnitruck.cinc.sh/install.sh` (product `cinc`).
2. Write `/etc/cinc/client.pub.pem`, `/etc/cinc/client.rb`, and
   `/etc/cinc/first-boot.json`. No `/etc/cinc/client.pem` is written.
3. `client.rb` contains `client_key "/etc/cinc/client.pub.pem"`,
   `ssh_agent_signing true`, and
   `ENV["SSH_AUTH_SOCK"] ||= "/run/chef-tpm/agent.sock"`.
4. Run `cinc-client --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json`
   with `SSH_AUTH_SOCK` exported. Later systemd, timer, and cron runs read the
   environment from `client.rb`; no unit drop-in is required.

The flow is idempotent apart from the overwrite confirmations: an existing
agent install, systemd units, and TPM key are reused, and an existing client
with the same public key is left in place.

## Failure modes

The bootstrap aborts (non-zero, no fallback to a file key) when:

- the target is not Linux, `-N` is missing, chef-vault is in use, or the server
  rejects an `X-Ops-Sign` 1.3 request;
- the node is not Debian, has no systemd, has no `/dev/tpmrm0`, lacks
  `ssh-keygen`, or runs an architecture other than `amd64`/`arm64`;
- the tarball download fails, its URL is not HTTPS, its SHA-256 does not match,
  or a binary is missing from the archive;
- `--tpm-no-install` is set but the agent binaries are absent;
- `/etc/cinc/client.pem` already exists on the node;
- the client POST is rejected, for example because the knife user lacks
  `create` permission on clients (403);
- the TPM key cannot be created, the socket does not appear within 10 seconds,
  or `ssh-add -l` cannot list the key.

No failure path writes a private key on the node. Re-running after fixing the
cause is safe.

## Security model

- The private key is generated inside the TPM and never leaves it. The TPM key
  file (`client.tpm`) is TPM-wrapped and useless on another machine.
- Protects against disk/image theft, backups, and filesystem exfiltration, and
  prevents reuse of the identity on another host.
- Does **not** protect against root on the live node: root can ask the running
  agent to sign, just as it could read `client.pem` today. v1 keys are PIN-less
  and not PCR-gated; PIN/PCR policy is a later variant.
- The agent socket is root-owned, mode `0600`; the key directory is `0700`.
- Only the public key crosses the SSH channel. The bootstrap script contains no
  private key.

## Rollback

Per node, stop the agent and either re-bootstrap with plain `knife bootstrap`
(which writes a conventional private key) or add a file-based key with
`knife client key create`. The TPM key remains in `/var/lib/chef-tpm` until
removed; deleting it does not affect a conventionally bootstrapped client.

## Acceptance

Two manual, environment-gated scripts exercise the plugin against a real node.
Neither is part of CI; both skip unless explicitly enabled.

`script/acceptance.sh` is the short smoke test. It bootstraps the node, then
asserts that `/etc/cinc/client.pem` is absent, the agent socket exists,
`ssh-add -l` works over it, and `knife node show` returns the node:

```sh
TPM_ACCEPTANCE=1 TPM_HOST=node01.example.com TPM_NODE=node01 \
  TPM_RUN_LIST='recipe[base]' script/acceptance.sh
```

`script/e2e-tpm.sh` is the full end-to-end harness. It builds a temporary knife
config (mode `0600`) for `TPM_E2E_USER`/`TPM_E2E_USER_KEY`, runs
`knife bootstrap --tpm-agent`, and then checks on the node that
`/etc/cinc/client.pem` is absent, `/etc/cinc/client.pub.pem` and
`/etc/cinc/client.rb` exist, `ssh-add -l` lists a key over
`/run/chef-tpm/agent.sock`, and `cinc-client -v` reports Cinc 19. It then runs
`knife node show`, restarts `chef-tpm-agent.service`, and runs `cinc-client` a
second time to prove that the TPM key still authenticates after an agent
restart. On failure it prints the bootstrap output and the last 100
`chef-tpm-agent` journal lines; an exit trap removes the temporary config. The
operator key is referenced by the config and never copied or printed.

Prerequisites:

- a running Microwave (or other Chef Infra Server API) with an organization and
  a knife user allowed to create clients;
- a fresh Debian 12/13 node with TPM 2.0, SSH and passwordless `sudo`;
- the operator's private key readable on the workstation.

```sh
TPM_E2E=1 \
  TPM_E2E_HOST=node01.example.com \
  TPM_E2E_NODE=node01 \
  TPM_E2E_SERVER_URL=https://chef.example.com \
  TPM_E2E_ORG=test \
  TPM_E2E_USER=operator \
  TPM_E2E_USER_KEY="$HOME/.chef/operator.pem" \
  script/e2e-tpm.sh
```

`TPM_E2E_SERVER_URL` is the base URL; `/organizations/$TPM_E2E_ORG` is appended
unless it is already present. Optional variables are `TPM_E2E_SSH_USER`,
`TPM_E2E_SSH_KEY`, `TPM_E2E_SSH_PORT`, `TPM_E2E_RUN_LIST` (no run list is
passed when empty), and `TPM_E2E_SSL_VERIFY_MODE=none` for a test server with an
untrusted certificate. The harness exits 0 with `TPM E2E: PASS` and non-zero
otherwise; without `TPM_E2E=1` it prints `SKIP` and exits 0.

## Development

The Gemfile points at sibling checkouts of `chef` and `knife`:

```sh
bundle install
bundle exec rspec
bundle exec rubocop lib spec
```

## Layout

- `lib/chef/knife/bootstrap_tpm.rb` — option registration and plugin entry point
- `lib/chef/knife/bootstrap_tpm/hooks.rb` — `register_client` and context hooks
- `lib/chef/knife/bootstrap_tpm/context.rb` — Cinc `client.rb` additions
- `lib/chef/knife/bootstrap_tpm/provision.rb` — marker parsing and Train runner
- `lib/chef/knife/bootstrap_tpm/tpm-provision.sh` — node-side phase A
- `lib/chef/knife/bootstrap/chef-full-cinc.erb` — vendored Cinc template
- `spec/` — unit specs with a fake Train connection
- `script/acceptance.sh`, `script/e2e-tpm.sh` — manual, environment-gated checks
- `docs/2026-12-06-design.md` — design and rationale

## Context

- Chef/knife sources live in the sibling checkouts `../chef` and `../knife`.
- Upstream issue: [chef/chef#9017](https://github.com/chef/chef/issues/9017)
- Agent used: [Foxboron/ssh-tpm-agent](https://github.com/Foxboron/ssh-tpm-agent) (v0.9.0)
- Node OS target: Debian 12/13, TPM 2.0, RSA-2048
