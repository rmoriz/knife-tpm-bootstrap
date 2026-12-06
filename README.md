# knife-tpm-bootstrap (spike)

Bootstrap Debian nodes with a Cinc client identity held in the node's TPM 2.0:
`knife bootstrap --tpm-agent` creates the client with a public key only, and
`cinc-client` signs its API requests through `ssh-tpm-agent` via `SSH_AUTH_SOCK`.
No private key is ever written to the node.

Status: **in development**. The gem skeleton registers the opt-in `--tpm-agent`
flag on `knife bootstrap`; the TPM behaviour is being implemented.

## Layout

- `docs/` — design documents and research notes
  - [2026-12-06-design.md](docs/2026-12-06-design.md)
- `plans/` — implementation plans, written after the design is approved

## Context

- Chef/knife sources live in the sibling checkouts `../chef` and `../knife`.
- Upstream issue: [chef/chef#9017](https://github.com/chef/chef/issues/9017)
- Agent used: [Foxboron/ssh-tpm-agent](https://github.com/Foxboron/ssh-tpm-agent) (v0.9.0)
- Node OS target: Debian 12/13, TPM 2.0, RSA-2048
