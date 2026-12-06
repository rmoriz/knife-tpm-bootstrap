require "spec_helper"

RSpec.describe "knife-tpm-bootstrap plugin" do
  it "registers the --tpm-agent option on knife bootstrap" do
    expect(Chef::Knife::Bootstrap.options).to include(:tpm_agent)
  end

  it "prepends the hooks module exactly once" do
    count = Chef::Knife::Bootstrap.ancestors.count { |mod| mod == KnifeTpmBootstrap::Hooks }
    expect(count).to eq(1)
  end
end
