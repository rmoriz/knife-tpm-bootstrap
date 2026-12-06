module KnifeTpmBootstrap
  # Prepended onto Chef::Knife::Bootstrap. In TPM mode the node's own TPM
  # generates the client key, so the client is registered with the returned
  # public key and no private key ever leaves the node.
  module Hooks
    def register_client
      return super unless config[:tpm_agent]

      validate_tpm_mode!
      @tpm_public_key = Provision.new(self).run
      ensure_client!
    end

    def bootstrap_context
      return super unless config[:tpm_agent]

      @bootstrap_context ||= Context.new(
        config, config[:run_list], Chef::Config, secret, tpm_public_key
      )
    end

    def default_bootstrap_template
      config[:tpm_agent] ? "chef-full-cinc" : super
    end

    attr_reader :tpm_public_key

    private

    def validate_tpm_mode!
      abort_with("The --tpm-agent option requires a Linux target") if connection.windows?
      abort_with("--tpm-agent cannot be combined with chef-vault") if chef_vault_handler.doing_chef_vault?
      abort_with("You must pass a node name with -N when bootstrapping with --tpm-agent") unless config[:chef_node_name]

      config[:bootstrap_url] ||= "https://omnitruck.cinc.sh/install.sh"
      config[:bootstrap_product] ||= "cinc"
      assert_server_supports_1_3!
    end

    def assert_server_supports_1_3!
      previous = Chef::Config[:authentication_protocol_version]
      Chef::Config[:authentication_protocol_version] = "1.3"
      rest.get("clients/#{config[:chef_node_name]}")
    rescue Net::HTTPClientException => e
      if %w[400 401 403].include?(e.response.code.to_s)
        abort_with("The server rejected an X-Ops-Sign 1.3 request: #{e.message}")
      end
    ensure
      Chef::Config[:authentication_protocol_version] = previous
    end

    def ensure_client!
      name = config[:chef_node_name]

      existing = get_or_nil("clients/#{name}")
      if existing
        return if same_key?(existing)

        confirm!("Client #{name} exists, overwrite it")
        rest.delete("clients/#{name}")
      end

      if get_or_nil("nodes/#{name}")
        confirm!("Node #{name} exists, overwrite it")
        rest.delete("nodes/#{name}")
      end

      rest.post("clients", { name: name, public_key: tpm_public_key })
    end

    def get_or_nil(path)
      rest.get(path)
    rescue Net::HTTPClientException => e
      raise unless e.response.code == "404"

      nil
    end

    def same_key?(existing)
      existing["public_key"] && normalize(existing["public_key"]) == normalize(tpm_public_key)
    end

    def confirm!(message)
      return if ui.confirm(message)

      abort_with("Aborted")
    end

    def normalize(pem)
      OpenSSL::PKey::RSA.new(pem).public_key.to_pem
    rescue OpenSSL::PKey::PKeyError
      pem.to_s
    end

    def abort_with(message)
      ui.error(message)
      exit 1
    end
  end
end
