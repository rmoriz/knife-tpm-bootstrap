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

    Chef::Knife::Bootstrap.prepend(Hooks)
  end
end

KnifeTpmBootstrap.install!
