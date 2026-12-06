require "chef/knife/bootstrap"
require_relative "bootstrap_tpm/version"
require_relative "bootstrap_tpm/hooks"
require_relative "bootstrap_tpm/context"
require_relative "bootstrap_tpm/provision"

module KnifeTpmBootstrap
  def self.install!
    return if Chef::Knife::Bootstrap.ancestors.include?(Hooks)

    Chef::Knife::Bootstrap.option :tpm_agent,
      long: "--tpm-agent",
      description: "Register a client key generated in the node's TPM and run cinc-client through ssh-tpm-agent",
      boolean: true

    Chef::Knife::Bootstrap.option :tpm_agent_url,
      long: "--tpm-agent-url URL",
      description: "Override the ssh-tpm-agent tarball URL (internal mirror)"
    Chef::Knife::Bootstrap.option :tpm_agent_sha256_amd64,
      long: "--tpm-agent-sha256-amd64 HEX",
      description: "SHA-256 of the ssh-tpm-agent amd64 tarball"
    Chef::Knife::Bootstrap.option :tpm_agent_sha256_arm64,
      long: "--tpm-agent-sha256-arm64 HEX",
      description: "SHA-256 of the ssh-tpm-agent arm64 tarball"
    Chef::Knife::Bootstrap.option :tpm_no_install,
      long: "--tpm-no-install",
      description: "Assume ssh-tpm-agent binaries and systemd units are already installed",
      boolean: true

    Chef::Knife::Bootstrap.prepend(Hooks)
  end
end

KnifeTpmBootstrap.install!
