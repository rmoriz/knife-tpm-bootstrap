require "spec_helper"

RSpec.describe "knife-tpm-bootstrap gemspec" do
  gemspec = Gem::Specification.load(File.expand_path("../../knife-tpm-bootstrap.gemspec", __dir__))

  it "loads" do
    expect(gemspec).not_to be_nil
  end

  # The plugin prepends Chef::Knife::Bootstrap, whose hook surface is only
  # verified against knife 19. An open-ended requirement would let a knife 20
  # co-install resolve and break that contract silently.
  {
    "chef" => "~> 19.1",
    "knife" => "~> 19.0"
  }.each do |name, requirement|
    it "pins #{name} to #{requirement}" do
      dependency = gemspec.dependencies.find { |dep| dep.name == name }
      expect(dependency).not_to be_nil
      expect(dependency.type).to eq(:runtime)
      expect(dependency.requirement.to_s).to eq(requirement)
    end
  end
end
