require "spec_helper"
require "chef/knife/bootstrap_tpm/provision"

RSpec.describe KnifeTpmBootstrap::Provision do
  describe ".render_script" do
    subject(:script) do
      described_class.render_script(
        version: "0.9.0",
        sha256_amd64: "a" * 64,
        sha256_arm64: "b" * 64,
        no_install: false
      )
    end

    it "passes the pinned version and hashes to the script" do
      expect(script).to include("TPM_AGENT_VERSION='0.9.0'")
      expect(script).to include("TPM_AGENT_SHA256_AMD64='#{'a' * 64}'")
      expect(script).to include("TPM_AGENT_SHA256_ARM64='#{'b' * 64}'")
      expect(script).to include("TPM_NO_INSTALL='0'")
    end

    it "contains the key generation, units and marker protocol" do
      expect(script).to include("ssh-tpm-keygen -t rsa -b 2048")
      expect(script).to include("ListenStream=/run/chef-tpm/agent.sock")
      expect(script).to include("--key-dir /var/lib/chef-tpm")
      expect(script).to include("systemctl enable --now chef-tpm-agent.socket")
      expect(script).to include("MWC-TPM-PUBKEY")
      expect(script).to include("exec 3>&1 1>&2")
    end

    it "refuses to replace an existing Cinc identity" do
      expect(script).to include("/etc/cinc/client.pem")
      expect(script).to include("refusing to replace an existing identity")
    end

    it "refuses a non-HTTPS agent download URL" do
      expect(script).to include(
        'case "$url" in https://*) ;; *) fail "refusing non-HTTPS agent URL: $url" ;; esac'
      )
    end
  end

  describe ".parse_public_key" do
    let(:pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
    let(:line) { "MWC-TPM-PUBKEY #{Base64.strict_encode64(pem)}" }

    it "returns the PEM from the marker line" do
      expect(described_class.parse_public_key("noise\n#{line}\n")).to eq(pem)
    end

    it "raises when the marker is missing" do
      expect { described_class.parse_public_key("noise\n") }
        .to raise_error(KnifeTpmBootstrap::Error, /marker/)
    end

    it "raises for a private key" do
      private_pem = OpenSSL::PKey::RSA.new(2048).to_pem
      bad_line = "MWC-TPM-PUBKEY #{Base64.strict_encode64(private_pem)}"
      expect { described_class.parse_public_key(bad_line) }
        .to raise_error(KnifeTpmBootstrap::Error, /public/)
    end

    it "raises for a key that is not 2048-bit" do
      small_pem = OpenSSL::PKey::RSA.new(1024).public_key.to_pem
      bad_line = "MWC-TPM-PUBKEY #{Base64.strict_encode64(small_pem)}"
      expect { described_class.parse_public_key(bad_line) }
        .to raise_error(KnifeTpmBootstrap::Error, /2048/)
    end
  end
end
