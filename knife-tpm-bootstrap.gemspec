require_relative "lib/chef/knife/bootstrap_tpm/version"

Gem::Specification.new do |s|
  s.name = "knife-tpm-bootstrap"
  s.version = KnifeTpmBootstrap::VERSION
  s.summary = "TPM-backed client identities for knife bootstrap"
  s.description = "Bootstraps Cinc clients whose private key lives in the node's TPM 2.0."
  s.authors = ["Roland Moriz"]
  s.email = ["roland@moriz.de"]
  s.license = "Apache-2.0"
  s.required_ruby_version = ">= 3.1"
  s.files = Dir["lib/**/*", "LICENSE", "README.md"]
  s.require_paths = ["lib"]
  s.add_dependency "chef", ">= 19.1"
  s.add_dependency "knife", ">= 19.0"
end
