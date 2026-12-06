require "base64"
require "openssl"

module KnifeTpmBootstrap
  class Error < StandardError; end

  class Provision
    SCRIPT = File.expand_path("tpm-provision.sh", __dir__)

    def self.render_script(version:, sha256_amd64:, sha256_arm64:, no_install:, url: nil)
      vars = [
        shell_var("TPM_AGENT_VERSION", version),
        shell_var("TPM_AGENT_SHA256_AMD64", sha256_amd64),
        shell_var("TPM_AGENT_SHA256_ARM64", sha256_arm64),
        shell_var("TPM_AGENT_URL", url.to_s),
        shell_var("TPM_NO_INSTALL", no_install ? 1 : 0)
      ].join("\n")
      "#{vars}\n#{File.read(SCRIPT)}"
    end

    def self.shell_var(name, value)
      "#{name}='#{value.to_s.gsub("'", %q('"'"'))}'"
    end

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
  end
end
