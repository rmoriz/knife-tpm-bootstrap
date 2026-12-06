require "spec_helper"
require "chef/knife/bootstrap_tpm/provision"

RSpec.describe KnifeTpmBootstrap::Provision do
  let(:pem) { OpenSSL::PKey::RSA.new(2048).public_key.to_pem }
  let(:marker) { "MWC-TPM-PUBKEY #{Base64.strict_encode64(pem)}" }

  let(:result) { double("Train result", exit_status: 0, stdout: "#{marker}\n", stderr: "") }
  let(:connection) { double("Train connection") }
  let(:config) { { use_sudo: true } }
  let(:bootstrap) { double("knife bootstrap", connection: connection, config: config) }

  subject(:runner) { described_class.new(bootstrap) }

  it "uploads, runs with sudo, parses and cleans up" do
    expect(connection).to receive(:upload_file_content!)
      .with(a_string_starting_with("TPM_AGENT_VERSION=").and(include("MWC-TPM-PUBKEY")),
        %r{/tmp/knife-tpm-provision.*\.sh})
    expect(connection).to receive(:run_command).with(%r{sudo -n sh /tmp/knife-tpm-provision})
                                               .and_return(result)
    expect(connection).to receive(:del_file!).with(/knife-tpm-provision/)

    expect(runner.run).to eq(pem)
  end

  it "raises with stderr when the remote script fails" do
    allow(connection).to receive(:upload_file_content!)
    allow(connection).to receive(:run_command)
      .and_return(double("Train result", exit_status: 1, stdout: "", stderr: "ERROR: no tpm"))
    expect(connection).to receive(:del_file!)

    expect { runner.run }.to raise_error(KnifeTpmBootstrap::Error, /no tpm/)
  end

  it "does not use sudo when disabled" do
    config[:use_sudo] = false
    expect(connection).to receive(:upload_file_content!)
    expect(connection).not_to receive(:run_command).with(/sudo/)
    expect(connection).to receive(:run_command).with(%r{sh /tmp/knife-tpm-provision}).and_return(result)
    expect(connection).to receive(:del_file!)
    runner.run
  end
end
