require "spec_helper"
require "erubis"
require "chef/knife/core/bootstrap_context"
require "chef/knife/bootstrap_tpm/context"

RSpec.describe "chef-full-cinc template" do
  let(:pem) { "-----BEGIN RSA PUBLIC KEY-----\nMIIB\n-----END RSA PUBLIC KEY-----\n" }
  let(:context) do
    KnifeTpmBootstrap::Context.new(
      { chef_node_name: "web1", run_list: [] },
      [],
      { chef_server_url: "https://chef.example.com/organizations/test",
        validation_client_name: "test-validator" },
      nil,
      pem
    )
  end

  let(:template) do
    path = File.expand_path("../../lib/chef/knife/bootstrap/chef-full-cinc.erb", __dir__)
    Erubis::Eruby.new(File.read(path)).evaluate(context)
  end

  it "writes the Cinc paths and binary" do
    expect(template).to include("/etc/cinc")
    expect(template).to include("cinc-client --config /etc/cinc/client.rb")
    expect(template).to include("omnitruck.cinc.sh")
  end

  it "never uses Chef paths or the chef-client binary" do
    expect(template).not_to include("/etc/chef")
    expect(template).not_to include("chef-client")
    expect(template).not_to include("validation.pem")
  end

  it "writes the TPM public key" do
    expect(template).to include("/etc/cinc/client.pub.pem")
    expect(template).to include(pem)
  end
end
