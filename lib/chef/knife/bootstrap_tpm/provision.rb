require "base64"
require "openssl"
require "securerandom"
require "stringio"

module KnifeTpmBootstrap
  class Error < StandardError; end

  class Provision
    SCRIPT = File.expand_path("tpm-provision.sh", __dir__)
    DEFAULT_SHA256_AMD64 = "74a36e384b1898693b1434220ffa51adc50846fe94f24668d4b484daa0bebb1a".freeze
    DEFAULT_SHA256_ARM64 = "50701ccfd2dfb990374aea8683fa7972742b2ad9a28bf0f6698c63697e351cf8".freeze
    MARKER = "MWC-TPM-PUBKEY".freeze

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

    def initialize(bootstrap)
      @bootstrap = bootstrap
    end

    def run
      remote = "/tmp/knife-tpm-provision-#{SecureRandom.hex(6)}.sh"
      upload(remote)
      result = @bootstrap.connection.run_command(command(remote))
      raise Error, "TPM provisioning failed on the node: #{result.stderr.strip}" unless result.exit_status.zero?

      self.class.parse_public_key(result.stdout)
    ensure
      @bootstrap.connection.del_file!(remote) if remote
    end

    private

    # Bootstrap#connection is a TrainConnector, which uploads in-memory content
    # through upload_file_content!. Keep the raw-Train upload! form as a fallback.
    def upload(remote)
      connection = @bootstrap.connection
      if connection.respond_to?(:upload_file_content!)
        connection.upload_file_content!(script, remote)
      else
        connection.upload!(StringIO.new(script), remote)
      end
    end

    # The rendered header precedes the script's shebang, so run it through sh.
    def command(remote)
      sudo = @bootstrap.config[:use_sudo] == false ? "" : "sudo -n "
      "#{sudo}sh #{remote}"
    end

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
  end
end
