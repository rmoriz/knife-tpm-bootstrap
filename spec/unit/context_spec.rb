require "spec_helper"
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
end
