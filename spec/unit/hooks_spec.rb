require "spec_helper"
require "ostruct"
require "chef/knife/bootstrap_tpm/context"
require "chef/knife/bootstrap_tpm/provision"

RSpec.describe KnifeTpmBootstrap::Hooks do
  let(:pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
  let(:ui) { double("ui", confirm: true, error: nil, info: nil) }
  let(:rest) { double("rest") }
  let(:connection) { double("connection", windows?: false) }
  let(:vault) { double("chef_vault_handler", doing_chef_vault?: false) }

  let(:bootstrap) do
    Chef::Knife::Bootstrap.new(["web1.example.com"]).tap do |b|
      b.config[:tpm_agent] = true
      b.config[:chef_node_name] = "web1"
      allow(b).to receive(:ui).and_return(ui)
      allow(b).to receive(:rest).and_return(rest)
      allow(b).to receive(:connection).and_return(connection)
      allow(b).to receive(:chef_vault_handler).and_return(vault)
    end
  end

  before do
    allow(KnifeTpmBootstrap::Provision).to receive(:new).and_return(
      instance_double(KnifeTpmBootstrap::Provision, run: pem)
    )
    allow(rest).to receive(:get).and_raise(
      Net::HTTPClientException.new("404", OpenStruct.new(code: "404"))
    )
    # Default permission for the client POST; examples that assert the exact
    # payload (or forbid the POST) set their own expectation on top of it.
    allow(rest).to receive(:post)
  end

  it "creates the client with a public key and skips node creation" do
    expect(rest).to receive(:post).with("clients", { name: "web1", public_key: pem })
    expect(rest).not_to receive(:post).with("nodes", anything)

    bootstrap.register_client
    expect(bootstrap.tpm_public_key).to eq(pem)
  end

  it "uses the TPM context and Cinc template" do
    bootstrap.register_client
    expect(bootstrap.bootstrap_context).to be_a(KnifeTpmBootstrap::Context)
    expect(bootstrap.bootstrap_context.tpm_public_key).to eq(pem)
    expect(bootstrap.default_bootstrap_template).to eq("chef-full-cinc")
  end

  it "reuses an existing client with the same key" do
    allow(rest).to receive(:get).with("nodes/web1").and_raise(
      Net::HTTPClientException.new("404", OpenStruct.new(code: "404"))
    )
    allow(rest).to receive(:get).with("clients/web1").and_return({ "public_key" => pem })
    expect(rest).not_to receive(:post)
    expect(rest).not_to receive(:delete)
    bootstrap.register_client
  end

  it "deletes and recreates a client with a different key after confirmation" do
    allow(rest).to receive(:get).with("nodes/web1").and_raise(
      Net::HTTPClientException.new("404", OpenStruct.new(code: "404"))
    )
    allow(rest).to receive(:get).with("clients/web1").and_return({ "public_key" => "old" })
    expect(ui).to receive(:confirm).with(/Client web1 exists/).and_return(true)
    expect(rest).to receive(:delete).with("clients/web1")
    expect(rest).to receive(:post).with("clients", { name: "web1", public_key: pem })
    bootstrap.register_client
  end

  it "aborts on a Windows target" do
    allow(connection).to receive(:windows?).and_return(true)
    expect(ui).to receive(:error).with(/Linux target/)
    expect { bootstrap.register_client }.to raise_error(SystemExit)
  end

  it "aborts when chef-vault is in use" do
    allow(vault).to receive(:doing_chef_vault?).and_return(true)
    expect(ui).to receive(:error).with(/chef-vault/)
    expect { bootstrap.register_client }.to raise_error(SystemExit)
  end

  it "accepts a server that answers 1.3-signed requests" do
    allow(rest).to receive(:get).with("clients/web1").and_raise(
      Net::HTTPClientException.new("404", OpenStruct.new(code: "404"))
    )
    bootstrap.register_client
  end

  it "aborts when the server rejects the 1.3 preflight" do
    allow(rest).to receive(:get).with("clients/web1").and_raise(
      Net::HTTPClientException.new("401", OpenStruct.new(code: "401"))
    )
    expect(ui).to receive(:error).with(/1\.3/)
    expect { bootstrap.register_client }.to raise_error(SystemExit)
  end

  it "leaves non-TPM bootstrap untouched" do
    base = Class.new do
      def config
        {}
      end

      def register_client
        :original
      end
    end
    base.prepend(described_class)
    expect(base.new.register_client).to eq(:original)
  end
end
