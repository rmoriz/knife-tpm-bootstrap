require "spec_helper"
require "tmpdir"
require "chef/knife/core/bootstrap_context"
require "chef/knife/bootstrap_tpm/context"

RSpec.describe KnifeTpmBootstrap::Context do
  let(:pem) { "-----BEGIN RSA PUBLIC KEY-----\nMIIB\n-----END RSA PUBLIC KEY-----\n" }
  let(:config) { { chef_node_name: "web1" } }
  let(:chef_config) do
    { chef_server_url: "https://chef.example.com/organizations/test",
      validation_client_name: "test-validator" }
  end

  subject(:context) { described_class.new(config, [], chef_config, nil, pem) }

  it "points the client at the TPM public key and enables agent signing" do
    expect(context.config_content).to include('client_key "/etc/cinc/client.pub.pem"')
    expect(context.config_content).to include("ssh_agent_signing true")
    expect(context.config_content).to include('ENV["SSH_AUTH_SOCK"] ||= "/run/chef-tpm/agent.sock"')
  end

  it "starts cinc-client with the Cinc config and the TPM agent" do
    expect(context.start_chef).to include("export SSH_AUTH_SOCK=/run/chef-tpm/agent.sock")
    expect(context.start_chef).to include(
      "cinc-client --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json"
    )
  end

  it "exposes the public key" do
    expect(context.tpm_public_key).to eq(pem)
  end

  it "never ships a validator key" do
    expect(context.validation_key).to be(false)
  end

  it "defaults the install to Cinc" do
    expect(context.config[:bootstrap_url]).to eq("https://omnitruck.cinc.sh/install.sh")
    expect(context.config[:bootstrap_product]).to eq("cinc")
  end

  describe "Cinc paths for optional features" do
    it "points the data bag secret at /etc/cinc" do
      context = described_class.new(config, [], chef_config, "s3cret", pem)

      expect(context.config_content)
        .to include('encrypted_data_bag_secret "/etc/cinc/encrypted_data_bag_secret"')
      expect(context.config_content).not_to include("/etc/chef")
    end

    it "points trusted certs at /etc/cinc" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "root.crt"), "CERT\n")
        context = described_class.new(config, [], chef_config.merge(trusted_certs_dir: dir), nil, pem)

        expect(context.config_content).to include('trusted_certs_dir "/etc/cinc/trusted_certs"')
        expect(context.config_content).not_to include("/etc/chef")
      end
    end

    it "writes client.d files under /etc/cinc" do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "extra.rb"), "log_level :info\n")
        context = described_class.new(config, [], chef_config.merge(client_d_dir: dir), nil, pem)

        expect(context.client_d).to include("cat > /etc/cinc/client.d/extra.rb")
        expect(context.client_d).not_to include("/etc/chef")
      end
    end

    it "strips license acceptance and moves /var/chef paths to /var/cinc" do
      licensed_config = chef_config.merge(
        chef_license: "accept",
        unix_bootstrap_file_cache_path: "/var/chef/cache",
        unix_bootstrap_file_backup_path: "/var/chef/backup"
      )
      context = described_class.new(config, [], licensed_config, nil, pem)

      expect(context.config_content).not_to include("chef_license")
      expect(context.config_content).not_to include("/var/chef")
      expect(context.config_content).to include('file_cache_path "/var/cinc/cache"')
      expect(context.config_content).to include('file_backup_path "/var/cinc/backup"')
    end
  end
end
