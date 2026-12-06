$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "chef"
require "chef/knife"
require "chef/knife/bootstrap"
require "chef/knife/bootstrap_tpm"

RSpec.configure do |config|
  config.disable_monkey_patching!
  config.order = :random
end
