# spec/unit/template_provenance_spec.rb
require "spec_helper"
require "digest"

RSpec.describe "upstream chef-full template" do
  let(:digest) { "c23f63fa90c4e63484a4749090517be00baf1a503c06140fa23e197e79d9b7a2" }

  it "matches the version this fork was derived from" do
    path = File.join(Gem.loaded_specs["knife"].full_gem_path,
      "lib/chef/knife/bootstrap/templates/chef-full.erb")
    expect(Digest::SHA256.file(path).hexdigest).to eq(digest)
  end
end
