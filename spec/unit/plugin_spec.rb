require "spec_helper"

RSpec.describe "knife-tpm-bootstrap plugin" do
  it "registers the --tpm-agent option on knife bootstrap" do
    expect(Chef::Knife::Bootstrap.options).to include(:tpm_agent)
  end

  describe "TPM override options" do
    {
      tpm_agent_url: "--tpm-agent-url URL",
      tpm_agent_sha256_amd64: "--tpm-agent-sha256-amd64 HEX",
      tpm_agent_sha256_arm64: "--tpm-agent-sha256-arm64 HEX"
    }.each do |name, long|
      it "registers #{long}" do
        expect(Chef::Knife::Bootstrap.options[name]).to include(long: long)
      end
    end

    it "registers --tpm-no-install as a boolean flag" do
      expect(Chef::Knife::Bootstrap.options[:tpm_no_install])
        .to include(long: "--tpm-no-install", boolean: true)
    end
  end

  it "prepends the hooks module exactly once" do
    count = Chef::Knife::Bootstrap.ancestors.count { |mod| mod == KnifeTpmBootstrap::Hooks }
    expect(count).to eq(1)
  end
end
