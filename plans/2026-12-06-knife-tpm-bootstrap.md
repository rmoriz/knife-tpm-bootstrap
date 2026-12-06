# Knife TPM Bootstrap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an opt-in `--tpm-agent` mode to Ruby `knife bootstrap` that registers a Cinc client with a TPM-generated public key and runs `cinc-client` through `ssh-tpm-agent`, never writing a private key to the node.

**Architecture:** A small knife plugin gem prepends `Chef::Knife::Bootstrap`. In TPM mode `register_client` runs a POSIX provisioning script over the live Train connection (phase A) to create the TPM key and print its public PEM, creates the client with `POST /clients {public_key}` and skips node creation. `bootstrap_context` then returns a Cinc-aware context whose vendored template writes `/etc/cinc` and starts `cinc-client` with `SSH_AUTH_SOCK` set.

**Tech Stack:** Ruby 3.1+, RSpec, chef 19.5.x, knife 19.0.x, `ssh-tpm-agent` 0.9.0, systemd, Cinc Client 19.x, Microwave Server (Chef API, X-Ops-Sign 1.3).

**Spec:** `knife-tpm-bootstrap/docs/2026-12-06-design.md`

## Global Constraints

- Opt-in only: plain `knife bootstrap` must behave exactly as before.
- Never write a private key to the node; the TPM key is generated on the node and only its public PEM leaves.
- Cinc only on the node: `cinc-client`, `/etc/cinc`, `omnitruck.cinc.sh`; no `chef-client`, `/etc/chef`, `/opt/chef`, or license logic.
- Debian 12/13, amd64/arm64, POSIX `sh`, passwordless `sudo`, `/dev/tpmrm0`.
- TPM RSA-2048 key under the owner hierarchy, no owner password.
- `ssh-tpm-agent` v0.9.0 pinned; HTTPS download verified by SHA-256.
- `POST /clients` uses `public_key` and no `create_key`; the server is Microwave with X-Ops-Sign 1.3.
- The node object is created by `cinc-client` on first run; never by the plugin.
- Paths: socket `/run/chef-tpm/agent.sock`, key dir `/var/lib/chef-tpm`, public key `/etc/cinc/client.pub.pem`.
- Pin knife 19.0.x; the plugin prepends `Chef::Knife::Bootstrap` and must fail clearly if the expected hooks are gone.
- Gem license Apache-2.0.
- Deferred: `--tpm-rekey` / TPM-clear recovery from the design; this plan targets fresh nodes only.

## Review Focus

- **Re-run with a different existing client key.** A second bootstrap of the same node must prompt and delete/recreate the client, never leave two identities or an unusable client. Tested in Task 5.
- **Node with an existing Cinc identity.** If `/etc/cinc/client.pem` is already present, TPM mode must not silently replace that identity. Phase A refuses with a clear error; the server-side overwrite prompt covers a stale client. Tested in Tasks 3 and 5.
- **Partial failure between phase A and the API call.** If the node got a TPM key but the client POST failed, the next run must reuse the same TPM key and converge, not mint duplicates. Tested in Tasks 4 and 5.
- **Missing download prerequisites.** No `curl`/`wget`, no CA bundle, or blocked GitHub must fail in phase A with an actionable message before any server object is created. Tested in Task 3.
- **A TPM key already present from a failed run.** Phase A must reuse it and print its public key rather than regenerate or fail opaquely. Tested in Task 3.

---

## File Structure

```
knife-tpm-bootstrap/
  Gemfile
  knife-tpm-bootstrap.gemspec
  Rakefile
  .rspec
  .rubocop.yml
  .gitignore
  LICENSE
  README.md
  lib/chef/knife/bootstrap_tpm.rb
  lib/chef/knife/bootstrap_tpm/version.rb
  lib/chef/knife/bootstrap_tpm/hooks.rb
  lib/chef/knife/bootstrap_tpm/context.rb
  lib/chef/knife/bootstrap_tpm/provision.rb
  lib/chef/knife/bootstrap_tpm/tpm-provision.sh
  lib/chef/knife/bootstrap/chef-full-cinc.erb
  spec/spec_helper.rb
  spec/unit/plugin_spec.rb
  spec/unit/context_spec.rb
  spec/unit/template_spec.rb
  spec/unit/provision_spec.rb
  spec/unit/provision_runner_spec.rb
  spec/unit/hooks_spec.rb
  script/acceptance.sh
```

- `bootstrap_tpm.rb` is the knife plugin entry point (found by knife's gem glob loader as `chef/knife/*.rb`).
- `hooks.rb` holds the prepended module; `context.rb` the Cinc config/start commands; `provision.rb` renders and parses the phase-A script.
- `tpm-provision.sh` is embedded as a gem data file and read at runtime; it is not executed on the workstation.
- `chef-full-cinc.erb` lives at `lib/chef/knife/bootstrap/` because knife finds plugin templates with `Gem.find_files("chef/knife/bootstrap/<name>.erb")` (no `templates/` segment).

---

### Task 1: Gem skeleton and plugin registration

**Files:**
- Create: `Gemfile`, `knife-tpm-bootstrap.gemspec`, `Rakefile`, `.rspec`, `.rubocop.yml`, `.gitignore`, `LICENSE`, `spec/spec_helper.rb`, `spec/unit/plugin_spec.rb`, `lib/chef/knife/bootstrap_tpm/version.rb`, `lib/chef/knife/bootstrap_tpm/hooks.rb`, `lib/chef/knife/bootstrap_tpm.rb`

**Interfaces:**
- Produces: `KnifeTpmBootstrap::VERSION`, `KnifeTpmBootstrap::Hooks`, class option `Chef::Knife::Bootstrap.options[:tpm_agent]`.

- [ ] **Step 1: Initialize the gem repository**

Run from `knife-tpm-bootstrap/`:

```bash
git init -b main
```

`.gitignore`:

```text
/.bundle/
/coverage/
/pkg/
Gemfile.lock
```

- [ ] **Step 2: Write the failing plugin spec**

`spec/spec_helper.rb`:

```ruby
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "chef"
require "chef/knife"
require "chef/knife/bootstrap"
require "chef/knife/bootstrap_tpm"

RSpec.configure do |config|
  config.disable_monkey_patching!
  config.order = :random
end
```

`spec/unit/plugin_spec.rb`:

```ruby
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
```

- [ ] **Step 3: Run the spec and verify it fails**

Run: `bundle exec rspec spec/unit/plugin_spec.rb`
Expected: FAIL with `NameError: uninitialized constant KnifeTpmBootstrap` (or `LoadError`).

- [ ] **Step 4: Write the gem skeleton and plugin entry**

`knife-tpm-bootstrap.gemspec`:

```ruby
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
```

`Gemfile`:

```ruby
source "https://rubygems.org"

gemspec

gem "chef", path: "../chef"
gem "chef-config", path: "../chef/chef-config"
gem "chef-utils", path: "../chef/chef-utils"
gem "knife", path: "../knife"
gem "rspec", "~> 3.13"
gem "rubocop", "~> 1.75", require: false
```

`lib/chef/knife/bootstrap_tpm/version.rb`:

```ruby
module KnifeTpmBootstrap
  VERSION = "0.1.0".freeze
end
```

`lib/chef/knife/bootstrap_tpm/hooks.rb`:

```ruby
module KnifeTpmBootstrap
  # Prepended onto Chef::Knife::Bootstrap. Behaviour is added in Task 5.
  module Hooks
  end
end
```

`lib/chef/knife/bootstrap_tpm.rb`:

```ruby
require "chef/knife/bootstrap"
require_relative "bootstrap_tpm/version"
require_relative "bootstrap_tpm/hooks"

module KnifeTpmBootstrap
  def self.install!
    return if Chef::Knife::Bootstrap.ancestors.include?(Hooks)

    Chef::Knife::Bootstrap.option :tpm_agent,
      long: "--tpm-agent",
      description: "Register a client key generated in the node's TPM and run cinc-client through ssh-tpm-agent",
      boolean: true

    Chef::Knife::Bootstrap.prepend(Hooks)
  end
end

KnifeTpmBootstrap.install!
```

Also create `Rakefile` (`require "rspec/core/rake_task"; RSpec::Core::RakeTask.new(:spec); task default: :spec`), `.rspec` (`--require spec_helper --format documentation`), `.rubocop.yml` (`AllCops: TargetRubyVersion: 3.1; Metrics: Enabled: false; Style/Documentation: Enabled: false`), `LICENSE` (Apache-2.0 text), and a one-paragraph `README.md`.

- [ ] **Step 5: Install dependencies and run the spec**

Run:

```bash
bundle install
bundle exec rspec spec/unit/plugin_spec.rb
```

Expected: 2 examples, 0 failures.

- [ ] **Step 6: Lint and commit**

```bash
bundle exec rubocop lib spec
git add .
git commit -m "feat: add knife-tpm-bootstrap gem skeleton and --tpm-agent option"
```

---

### Task 2: Cinc context and template

**Files:**
- Create: `lib/chef/knife/bootstrap_tpm/context.rb`, `lib/chef/knife/bootstrap/chef-full-cinc.erb`, `spec/unit/context_spec.rb`, `spec/unit/template_spec.rb`
- Modify: `lib/chef/knife/bootstrap_tpm.rb` (require the context)

**Interfaces:**
- Consumes: `Chef::Knife::Core::BootstrapContext`.
- Produces: `KnifeTpmBootstrap::Context.new(config, run_list, chef_config, secret, public_key)`, methods `#config_content`, `#start_chef`, `#tpm_public_key`.

- [ ] **Step 1: Write the failing context spec**

`spec/unit/context_spec.rb`:

```ruby
require "spec_helper"
require "chef/knife/core/bootstrap_context"
require "chef/knife/bootstrap_tpm/context"

RSpec.describe KnifeTpmBootstrap::Context do
  let(:pem) { "-----BEGIN RSA PUBLIC KEY-----\nMIIB\n-----END RSA PUBLIC KEY-----\n" }
  let(:config) { { chef_node_name: "web1" } }
  let(:chef_config) do
    { chef_server_url: "https://chef.example.com/organizations/test",
      validation_client_name: "test-validator" }
  end

  subject(:context) { described_class.new(config, [], chef_config, nil, pem) }

  it "points the client at the TPM public key and enables agent signing" do
    expect(context.config_content).to include('client_key "/etc/cinc/client.pub.pem"')
    expect(context.config_content).to include("ssh_agent_signing true")
    expect(context.config_content).to include('ENV["SSH_AUTH_SOCK"] ||= "/run/chef-tpm/agent.sock"')
  end

  it "starts cinc-client with the Cinc config and the TPM agent" do
    expect(context.start_chef).to include("export SSH_AUTH_SOCK=/run/chef-tpm/agent.sock")
    expect(context.start_chef).to include(
      "cinc-client --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json"
    )
  end

  it "exposes the public key" do
    expect(context.tpm_public_key).to eq(pem)
  end

  it "never ships a validator key" do
    expect(context.validation_key).to be(false)
  end

  it "defaults the install to Cinc" do
    expect(context.config[:bootstrap_url]).to eq("https://omnitruck.cinc.sh/install.sh")
    expect(context.config[:bootstrap_product]).to eq("cinc")
  end
end
```

Run: `bundle exec rspec spec/unit/context_spec.rb`
Expected: FAIL with `uninitialized constant KnifeTpmBootstrap::Context`.

- [ ] **Step 2: Implement the context**

`lib/chef/knife/bootstrap_tpm/context.rb`:

```ruby
require "chef/knife/core/bootstrap_context"

module KnifeTpmBootstrap
  class Context < Chef::Knife::Core::BootstrapContext
    attr_reader :tpm_public_key

    def initialize(config, run_list, chef_config, secret, tpm_public_key)
      config[:bootstrap_url] ||= "https://omnitruck.cinc.sh/install.sh"
      config[:bootstrap_product] ||= "cinc"
      super(config, run_list, chef_config, secret)
      @tpm_public_key = tpm_public_key
    end

    def config_content
      super + <<~RUBY
        client_key "/etc/cinc/client.pub.pem"
        ssh_agent_signing true
        ENV["SSH_AUTH_SOCK"] ||= "/run/chef-tpm/agent.sock"
      RUBY
    end

    def validation_key
      false
    end

    def start_chef
      command = +"export SSH_AUTH_SOCK=/run/chef-tpm/agent.sock\n"
      command << "cinc-client --config /etc/cinc/client.rb -j /etc/cinc/first-boot.json"
      command << " -E #{bootstrap_environment}" if bootstrap_environment
      command
    end
  end
end
```

Add `require_relative "bootstrap_tpm/context"` to `lib/chef/knife/bootstrap_tpm.rb` after the hooks require.

- [ ] **Step 3: Run the context spec**

Run: `bundle exec rspec spec/unit/context_spec.rb`
Expected: 5 examples, 0 failures.

- [ ] **Step 4: Write the failing template spec**

`spec/unit/template_spec.rb`:

```ruby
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
```

Run: `bundle exec rspec spec/unit/template_spec.rb`
Expected: FAIL with `Errno::ENOENT` for `chef-full-cinc.erb`.

- [ ] **Step 5: Create the Cinc template**

Copy `../knife/lib/chef/knife/bootstrap/templates/chef-full.erb` to
`lib/chef/knife/bootstrap/chef-full-cinc.erb`, then:

1. Replace every `/etc/chef` with `/etc/cinc`.
2. Replace every `chef-client` with `cinc-client` and `Chef Omnibus` with `Cinc Omnibus`.
3. Remove the `chef_ice?` license blocks (the `license_key` / `CHEF_LICENSE_KEY` section) — Cinc has no license.
4. Replace `<%= ChefUtils::Dist::Infra::CLIENT %>` with `cinc-client` and `<%= ChefUtils::Dist::Infra::PRODUCT %>` with `Cinc`.
5. After the `mkdir -p /etc/cinc` line, insert:

```erb
<% if tpm_public_key -%>
(umask 077 && (cat > /etc/cinc/client.pub.pem <<'EOP'
<%= tpm_public_key %>
EOP
)) || exit 1
<% end -%>
```

6. Leave the `client_pem` block in place; it is skipped because `client_pem` is nil in TPM mode.

- [ ] **Step 6: Run the template spec and commit**

Run: `bundle exec rspec spec/unit/template_spec.rb`
Expected: 3 examples, 0 failures.

Add a provenance spec that pins the upstream template hash so knife upgrades fail loudly:

```ruby
# spec/unit/template_provenance_spec.rb
require "spec_helper"
require "digest"

RSpec.describe "upstream chef-full template" do
  it "matches the version this fork was derived from" do
    path = File.join(Gem.loaded_specs["knife"].full_gem_path,
      "lib/chef/knife/bootstrap/templates/chef-full.erb")
    expect(Digest::SHA256.file(path).hexdigest).to eq("REPLACE_WITH_DIGEST")
  end
end
```

Compute the digest with `shasum -a 256 ../knife/lib/chef/knife/bootstrap/templates/chef-full.erb` and paste it. Then:

```bash
bundle exec rspec spec/unit/template_spec.rb spec/unit/template_provenance_spec.rb
bundle exec rubocop lib spec
git add lib spec
git commit -m "feat: add Cinc-aware bootstrap context and template"
```

---

### Task 3: Phase-A provisioning script, renderer and parser

**Files:**
- Create: `lib/chef/knife/bootstrap_tpm/tpm-provision.sh`, `lib/chef/knife/bootstrap_tpm/provision.rb`, `spec/unit/provision_spec.rb`
- Modify: `lib/chef/knife/bootstrap_tpm.rb` (require provision)

**Interfaces:**
- Produces:
  - `KnifeTpmBootstrap::Provision.render_script(version:, sha256_amd64:, sha256_arm64:, no_install:, url: nil) -> String`
  - `KnifeTpmBootstrap::Provision.parse_public_key(stdout) -> String` (raises `KnifeTpmBootstrap::Error`)
  - `KnifeTpmBootstrap::Error < StandardError`

- [ ] **Step 1: Write the failing renderer test**

`spec/unit/provision_spec.rb`:

```ruby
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
  end
end
```

Run: `bundle exec rspec spec/unit/provision_spec.rb`
Expected: FAIL with `uninitialized constant KnifeTpmBootstrap::Provision`.

- [ ] **Step 2: Implement the renderer**

`lib/chef/knife/bootstrap_tpm/provision.rb`:

```ruby
require "base64"
require "openssl"

module KnifeTpmBootstrap
  class Error < StandardError; end

  class Provision
    SCRIPT = File.expand_path("tpm-provision.sh", __dir__)

    def self.render_script(version:, sha256_amd64:, sha256_arm64:, no_install:, url: nil)
      header = [
        shell_var("TPM_AGENT_VERSION", version),
        shell_var("TPM_AGENT_SHA256_AMD64", sha256_amd64),
        shell_var("TPM_AGENT_SHA256_ARM64", sha256_arm64),
        shell_var("TPM_AGENT_URL", url.to_s),
        shell_var("TPM_NO_INSTALL", no_install ? 1 : 0),
      ].join("\n") + "\n"
      header + File.read(SCRIPT)
    end

    def self.shell_var(name, value)
      "#{name}='#{value.to_s.gsub("'", %q('"'"'))}'"
    end
  end
end
```

- [ ] **Step 3: Write the phase-A shell script**

`lib/chef/knife/bootstrap_tpm/tpm-provision.sh` must be POSIX `sh`, `set -eu`, and follow the design's Node pre-step section:

- `exec 3>&1 1>&2` so the only stdout content is the final marker.
- Preflight: root (`id -u` = 0), `/etc/debian_version`, `command -v systemctl`, `/dev/tpmrm0`, `dpkg --print-architecture` in `amd64|arm64`.
- Ensure `ca-certificates` and `curl` (fall back to `wget`); `apt-get update` output to stderr.
- If `TPM_NO_INSTALL` is 0 and the binaries are absent: build the URL from `TPM_AGENT_VERSION` and `arch` unless `TPM_AGENT_URL` is set, download to a `mktemp` file, verify with `sha256sum -c`, extract with `tar -xzf` into `/usr/local/bin`, `chmod 0755 ssh-tpm-agent ssh-tpm-keygen ssh-tpm-add`.
- If `TPM_NO_INSTALL` is 1: require `command -v ssh-tpm-agent` and `ssh-tpm-keygen`; otherwise fail.
- `install -d -m 0700 /var/lib/chef-tpm`.
- Write `/etc/systemd/system/chef-tpm-agent.socket` and `.service` with the exact content from the design doc; `systemctl daemon-reload`.
- Before key generation: if `/etc/cinc/client.pem` exists, print `ERROR: /etc/cinc/client.pem exists; refusing to replace an existing identity` to stderr and exit 1. TPM mode is for new nodes; a leftover file means another identity owns the host.
- If `/var/lib/chef-tpm/client.tpm` is absent, run `ssh-tpm-keygen -t rsa -b 2048 -N '' -f /var/lib/chef-tpm/client`; then locate the generated `.tpm` file (normalize to `client.tpm` if the tool appends an extension).
- `systemctl enable --now chef-tpm-agent.socket`, wait up to 10 seconds for `/run/chef-tpm/agent.sock`, then `SSH_AUTH_SOCK=/run/chef-tpm/agent.sock ssh-add -l >/dev/null 2>&1` or fail.
- Build the PEM: `ssh-tpm-keygen --print-pubkey "$keyfile" | ssh-keygen -e -m pem`.
- Print exactly `MWC-TPM-PUBKEY <base64>` to fd 3: `printf 'MWC-TPM-PUBKEY %s\n' "$(printf '%s' "$pem" | base64 | tr -d '\n')" >&3`.
- Every failure exits non-zero with a one-line `ERROR:` on stderr.

- [ ] **Step 4: Run the renderer spec**

Run: `bundle exec rspec spec/unit/provision_spec.rb`
Expected: 3 examples, 0 failures.

- [ ] **Step 5: Write the failing parser test**

Append to `spec/unit/provision_spec.rb`:

```ruby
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
```

Run: `bundle exec rspec spec/unit/provision_spec.rb`
Expected: FAIL with `NoMethodError: undefined method 'parse_public_key'`.

- [ ] **Step 6: Implement the parser and commit**

Add to `Provision`:

```ruby
MARKER = "MWC-TPM-PUBKEY".freeze

def self.parse_public_key(stdout)
  line = stdout.each_line.find { |l| l.start_with?("#{MARKER} ") }
  raise Error, "phase A output is missing the #{MARKER} marker" unless line

  pem = Base64.decode64(line.split(" ", 2).last.strip)
  key = OpenSSL::PKey::RSA.new(pem)
  raise Error, "phase A returned a private key, expected a public key" if key.private?
  raise Error, "phase A returned a #{key.n.num_bits}-bit key, expected 2048" unless key.n.num_bits == 2048

  pem
rescue OpenSSL::PKey::PKeyError => e
  raise Error, "phase A returned an invalid public key: #{e.message}"
end
```

Run: `bundle exec rspec spec/unit/provision_spec.rb`
Expected: 7 examples, 0 failures.

```bash
sh -n lib/chef/knife/bootstrap_tpm/tpm-provision.sh
bundle exec rubocop lib spec
git add lib spec
git commit -m "feat: add TPM provisioning script, renderer and public-key parser"
```

---

### Task 4: Phase-A runner over Train

**Files:**
- Modify: `lib/chef/knife/bootstrap_tpm/provision.rb`
- Create: `spec/unit/provision_runner_spec.rb`

**Interfaces:**
- Consumes: `Chef::Knife::Bootstrap#connection`, `#config`, `#ui`.
- Produces: `Provision.new(bootstrap).run -> String` (public PEM).

- [ ] **Step 1: Write the failing runner spec**

`spec/unit/provision_runner_spec.rb`:

```ruby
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
    expect(connection).to receive(:upload!).with(instance_of(StringIO), /knife-tpm-provision.*\.sh/)
    expect(connection).to receive(:run_command).with(/sudo -n sh \/tmp\/knife-tpm-provision/)
      .and_return(result)
    expect(connection).to receive(:del_file!).with(/knife-tpm-provision/)

    expect(runner.run).to eq(pem)
  end

  it "raises with stderr when the remote script fails" do
    allow(connection).to receive(:upload!)
    allow(connection).to receive(:run_command)
      .and_return(double("Train result", exit_status: 1, stdout: "", stderr: "ERROR: no tpm"))
    allow(connection).to receive(:del_file!)

    expect { runner.run }.to raise_error(KnifeTpmBootstrap::Error, /no tpm/)
  end

  it "does not use sudo when disabled" do
    config[:use_sudo] = false
    expect(connection).to receive(:upload!)
    expect(connection).to receive(:run_command).with(/sh \/tmp\/knife-tpm-provision/).and_return(result)
    expect(connection).to receive(:del_file!)
    runner.run
  end
end
```

Run: `bundle exec rspec spec/unit/provision_runner_spec.rb`
Expected: FAIL with `wrong number of arguments` / `undefined method run`.

- [ ] **Step 2: Implement the runner**

Add to `Provision`:

```ruby
require "securerandom"
require "stringio"

def initialize(bootstrap)
  @bootstrap = bootstrap
end

def run
  remote = "/tmp/knife-tpm-provision-#{SecureRandom.hex(6)}.sh"
  @bootstrap.connection.upload!(StringIO.new(script), remote)
  result = @bootstrap.connection.run_command(command(remote))
  unless result.exit_status.zero?
    raise Error, "TPM provisioning failed on the node: #{result.stderr.strip}"
  end
  self.class.parse_public_key(result.stdout)
ensure
  @bootstrap.connection.del_file!(remote) if remote
end

private

def script
  settings = @bootstrap.config
  self.class.render_script(
    version: settings[:tpm_agent_version] || "0.9.0",
    sha256_amd64: settings[:tpm_agent_sha256_amd64] || DEFAULT_SHA256_AMD64,
    sha256_arm64: settings[:tpm_agent_sha256_arm64] || DEFAULT_SHA256_ARM64,
    no_install: settings[:tpm_no_install],
    url: settings[:tpm_agent_url]
  )
end

def command(remote)
  sudo = @bootstrap.config[:use_sudo] == false ? "" : "sudo -n "
  "#{sudo}sh #{remote}"
end
```

Define `DEFAULT_SHA256_AMD64` and `DEFAULT_SHA256_ARM64` constants with the real v0.9.0 release digests (Task 3 step 3 instructs how to compute them; use the same values here).

- [ ] **Step 3: Run the runner spec and commit**

Run: `bundle exec rspec spec/unit/provision_runner_spec.rb`
Expected: 3 examples, 0 failures.

```bash
bundle exec rubocop lib spec
git add lib spec
git commit -m "feat: run the TPM provisioning script over the knife connection"
```

---

### Task 5: Bootstrap hooks — validation, client creation, context wiring

**Files:**
- Modify: `lib/chef/knife/bootstrap_tpm/hooks.rb`, `lib/chef/knife/bootstrap_tpm.rb`
- Create: `spec/unit/hooks_spec.rb`

**Interfaces:**
- Consumes: `Chef::Knife::Bootstrap` (`config`, `rest`, `connection`, `ui`, `chef_vault_handler`), `KnifeTpmBootstrap::Provision`, `KnifeTpmBootstrap::Context`.
- Produces: overridden `#register_client`, `#bootstrap_context`, `#default_bootstrap_template`; `#tpm_public_key`.

- [ ] **Step 1: Write the failing hooks spec**

`spec/unit/hooks_spec.rb`:

```ruby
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
    expect(ui).to receive(:error).with(/Windows/)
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
```

Run: `bundle exec rspec spec/unit/hooks_spec.rb`
Expected: FAIL — `Hooks` has no behaviour yet.

- [ ] **Step 2: Implement validation and defaults**

In `hooks.rb`:

```ruby
module KnifeTpmBootstrap
  module Hooks
    def register_client
      return super unless config[:tpm_agent]

      validate_tpm_mode!
      @tpm_public_key = Provision.new(self).run
      ensure_client!
    end

    def bootstrap_context
      return super unless config[:tpm_agent]

      @bootstrap_context ||= Context.new(
        config, config[:run_list], Chef::Config, secret, tpm_public_key
      )
    end

    def default_bootstrap_template
      config[:tpm_agent] ? "chef-full-cinc" : super
    end

    attr_reader :tpm_public_key

    private

    def validate_tpm_mode!
      abort_with("The --tpm-agent option requires a Linux target") if connection.windows?
      abort_with("--tpm-agent cannot be combined with chef-vault") if chef_vault_handler.doing_chef_vault?
      abort_with("You must pass a node name with -N when bootstrapping with --tpm-agent") unless config[:chef_node_name]

      config[:bootstrap_url] ||= "https://omnitruck.cinc.sh/install.sh"
      config[:bootstrap_product] ||= "cinc"
      assert_server_supports_1_3!
    end

    def assert_server_supports_1_3!
      previous = Chef::Config[:authentication_protocol_version]
      Chef::Config[:authentication_protocol_version] = "1.3"
      rest.get("clients/#{config[:chef_node_name]}")
    rescue Net::HTTPClientException => e
      if %w{400 401 403}.include?(e.response.code.to_s)
        abort_with("The server rejected an X-Ops-Sign 1.3 request: #{e.message}")
      end
    ensure
      Chef::Config[:authentication_protocol_version] = previous
    end

    def abort_with(message)
      ui.error(message)
      exit 1
    end
  end
end
```

- [ ] **Step 3: Implement sanity checks and client creation**

Add:

```ruby
def ensure_client!
  name = config[:chef_node_name]

  existing = get_or_nil("clients/#{name}")
  if existing
    return if same_key?(existing)

    confirm!("Client #{name} exists, overwrite it")
    rest.delete("clients/#{name}")
  end

  if get_or_nil("nodes/#{name}")
    confirm!("Node #{name} exists, overwrite it")
    rest.delete("nodes/#{name}")
  end

  rest.post("clients", { name: name, public_key: tpm_public_key })
end

def get_or_nil(path)
  rest.get(path)
rescue Net::HTTPClientException => e
  raise unless e.response.code == "404"

  nil
end

def same_key?(existing)
  existing["public_key"] && normalize(existing["public_key"]) == normalize(tpm_public_key)
end

def confirm!(message)
  return if ui.confirm(message)

  abort_with("Aborted")
end

def normalize(pem)
  OpenSSL::PKey::RSA.new(pem).public_key.to_pem
rescue OpenSSL::PKey::PKeyError
  pem.to_s
end
```

- A non-matching existing client is confirmed and deleted once, then the new client is posted.
- A matching existing client is left untouched and no POST happens.
- A node is only deleted when the client did not match; `cinc-client` can update an existing node otherwise.

- [ ] **Step 4: Run the hooks spec**

Run: `bundle exec rspec spec/unit/hooks_spec.rb`
Expected: all examples pass.

- [ ] **Step 5: Run the whole unit suite and commit**

Run:

```bash
bundle exec rspec
bundle exec rubocop lib spec
git add lib spec
git commit -m "feat: create TPM-backed clients without a private key"
```

---

### Task 6: CLI options, README and acceptance script

**Files:**
- Modify: `lib/chef/knife/bootstrap_tpm.rb`
- Create: `README.md` (replace stub), `script/acceptance.sh`

**Interfaces:**
- Produces: options `--tpm-agent-url`, `--tpm-agent-sha256`, `--tpm-no-install`; documented usage.

- [ ] **Step 1: Add the remaining options**

In `install!`, after the `--tpm-agent` option:

```ruby
Chef::Knife::Bootstrap.option :tpm_agent_url,
  long: "--tpm-agent-url URL",
  description: "Override the ssh-tpm-agent tarball URL (internal mirror)"
Chef::Knife::Bootstrap.option :tpm_agent_sha256_amd64,
  long: "--tpm-agent-sha256-amd64 HEX",
  description: "SHA-256 of the ssh-tpm-agent amd64 tarball"
Chef::Knife::Bootstrap.option :tpm_agent_sha256_arm64,
  long: "--tpm-agent-sha256-arm64 HEX",
  description: "SHA-256 of the ssh-tpm-agent arm64 tarball"
Chef::Knife::Bootstrap.option :tpm_no_install,
  long: "--tpm-no-install",
  description: "Assume ssh-tpm-agent binaries and systemd units are already installed",
  boolean: true
```

- [ ] **Step 2: Write the README**

Cover: purpose, prerequisites (Ruby knife 19, Cinc nodes, Debian, TPM 2.0, Microwave server with 1.3), usage examples, what happens on the node, options table, failure modes from the design, rollback (`mwc` note: the Rust port is planned separately), and the security model (no private key; root on the live node can still sign).

- [ ] **Step 3: Write the acceptance script**

`script/acceptance.sh` (env-gated, exits 0 with `SKIP` when `TPM_ACCEPTANCE` is unset):

```bash
#!/bin/sh
set -eu

[ "${TPM_ACCEPTANCE:-0}" = "1" ] || { echo "SKIP: set TPM_ACCEPTANCE=1"; exit 0; }

: "${TPM_HOST:?}" "${TPM_NODE:?}"

knife bootstrap --tpm-agent "$TPM_HOST" -N "$TPM_NODE" -r "${TPM_RUN_LIST:-recipe[base]}"

ssh "$TPM_HOST" 'test ! -e /etc/cinc/client.pem'
ssh "$TPM_HOST" 'test -S /run/chef-tpm/agent.sock'
ssh "$TPM_HOST" 'SSH_AUTH_SOCK=/run/chef-tpm/agent.sock ssh-add -l >/dev/null'
knife node show "$TPM_NODE"
echo "TPM acceptance: PASS"
```

Make it executable (`chmod +x`), run `sh -n script/acceptance.sh`, and commit.

- [ ] **Step 4: Run the suite, lint and commit**

```bash
bundle exec rspec
bundle exec rubocop lib spec
sh -n script/acceptance.sh
git add lib README.md script
git commit -m "docs: document TPM bootstrap usage and add an acceptance script"
```

---

### Task 7: End-to-end harness (manual, env-gated)

**Files:**
- Create: `script/e2e-tpm.sh`

**Interfaces:**
- Consumes: the built gem, a running Microwave server, a Debian VM/container with TPM (`swtpm` accepted), SSH + sudo.
- Produces: a repeatable E2E run with clear PASS/FAIL.

- [ ] **Step 1: Write the harness**

Requirements:

- Required env: `TPM_E2E_HOST`, `TPM_E2E_NODE`, `TPM_E2E_SERVER_URL`, `TPM_E2E_ORG`, `TPM_E2E_USER`, `TPM_E2E_USER_KEY`.
- Generate a temporary knife config pointing at the server/org/user key, run `knife bootstrap --tpm-agent`, then assert:
  - `/etc/cinc/client.pem` does not exist,
  - `/etc/cinc/client.pub.pem` and `/etc/cinc/client.rb` exist,
  - the socket exists and `ssh-add -l` lists a key,
  - `cinc-client -v` reports Cinc 19,
  - `knife node show` returns the node,
  - a reboot (or `systemctl restart`) then `cinc-client` still authenticates.
- On failure, print the last 100 lines of `journalctl -u chef-tpm-agent` and the remote script output.
- Exit 0 with `TPM E2E: PASS`; exit non-zero otherwise. Skip with `SKIP` when `TPM_E2E=0` or unset.

- [ ] **Step 2: Run the harness against the spike environment**

Run with the real VM/server values. Expected: `TPM E2E: PASS`. If no VM exists, document the prerequisites in the README and leave the script env-gated.

- [ ] **Step 3: Commit**

```bash
sh -n script/e2e-tpm.sh
git add script/e2e-tpm.sh README.md
git commit -m "test: add an env-gated end-to-end TPM bootstrap harness"
```

---

## Self-Review

- **Spec coverage:** opt-in flag (Task 1), Cinc template/context (Task 2), phase-A keygen/units/install (Task 3), Train runner (Task 4), 1.3 preflight plus client creation with public key and no node creation (Task 5), options/docs/acceptance (Task 6), E2E (Task 7). Operator `create` permission surfaces as a server 403 on the client POST; there is no validator fallback.
- **Step scan:** each step names a file, a command, or an exact assertion. The template copy is a mechanical transformation list, not a full transcript.
- **Type consistency:** `Provision#run` returns the PEM consumed by `Context.new`; `tpm_public_key` is the attr used by the template; option names match the CLI table.
- **Review Focus:** re-run/client conflict (Task 5), existing Cinc identity (Task 5 overwrite confirmation), partial failure (Tasks 4/5), missing download prerequisites (Task 3), pre-existing TPM key (Task 3).
- **Proportion:** the plan stays at task/step level; the shell and template bodies live in the implementation, guided by the spec.
- **Deferred:** `--tpm-rekey` / TPM-clear recovery and owner-password support are out of this plan; the user scoped the spike to fresh nodes with an unprotected owner hierarchy.
