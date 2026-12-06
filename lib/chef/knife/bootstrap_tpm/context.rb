require "chef/knife/core/bootstrap_context"

module KnifeTpmBootstrap
  class Context < Chef::Knife::Core::BootstrapContext
    attr_reader :tpm_public_key

    def initialize(config, run_list, chef_config, secret, tpm_public_key)
      config[:bootstrap_url] ||= "https://omnitruck.cinc.sh/install.sh"
      config[:bootstrap_product] ||= "cinc"
      super(config, run_list, chef_config, secret)
      @tpm_public_key = tpm_public_key
    end

    def config_content
      inherited = super.gsub("/etc/chef", "/etc/cinc").gsub("/var/chef", "/var/cinc")
      inherited = inherited.lines.grep_v(/\A\s*chef_license\b/).join

      inherited + <<~RUBY
        client_key "/etc/cinc/client.pub.pem"
        ssh_agent_signing true
        ENV["SSH_AUTH_SOCK"] ||= "/run/chef-tpm/agent.sock"
      RUBY
    end

    def client_d
      super.gsub("/etc/chef", "/etc/cinc")
    end

    def trusted_certs
      super.gsub("/etc/chef", "/etc/cinc")
    end

    def validation_key
      false
    end

    def start_chef
      command = +"export SSH_AUTH_SOCK=/run/chef-tpm/agent.sock\n"
      command << "cinc-client --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json"
      command << " -E #{bootstrap_environment}" if bootstrap_environment
      command
    end
  end
end
