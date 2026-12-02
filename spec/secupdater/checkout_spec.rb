require "secupdater"
require "tmpdir"

RSpec.describe Secupdater::Checkout do
  around do |example|
    Dir.mktmpdir do |outside|
      @outside = outside
      File.write(File.join(outside, "environ"), "SECUPDATER_GITLAB_TOKEN=token")

      Dir.mktmpdir do |dir|
        Dir.chdir(dir) { example.run }
      end
    end
  end

  let(:secret) { File.join(@outside, "environ") }

  describe ".read(path)" do
    it "reads a file in the checkout" do
      File.write("Gemfile.lock", "GEM\n")

      expect(described_class.read("Gemfile.lock")).to eq("GEM\n")
    end

    it "returns nil for a missing file" do
      expect(described_class.read("Gemfile.lock")).to be_nil
    end

    it "refuses a symlink, even to a file in the checkout, naming the file" do
      File.write("other", "GEM\n")
      File.symlink("other", "Gemfile.lock")

      expect { described_class.read("Gemfile.lock") }.to raise_error(Secupdater::Error, /Gemfile\.lock.*symlink/)
    end

    it "refuses a symlink to a file outside the checkout (e.g. /proc/1/environ)" do
      File.symlink(secret, "Gemfile.lock")

      expect { described_class.read("Gemfile.lock") }.to raise_error(Secupdater::Error, /Gemfile\.lock/)
    end

    it "refuses a path through a symlinked directory that leads outside the checkout" do
      File.symlink(@outside, "sub")

      expect { described_class.read("sub/environ") }.to raise_error(Secupdater::Error, %r{sub/environ.*outside})
    end

    it "refuses a path outside the checkout" do
      expect { described_class.read("../#{File.basename(@outside)}/environ") }.to raise_error(Secupdater::Error, /outside/)
      expect { described_class.read(secret) }.to raise_error(Secupdater::Error, /outside/)
    end

    it "refuses something that isn't a regular file, such as a FIFO that would block" do
      File.mkfifo("Gemfile.lock")

      expect { described_class.read("Gemfile.lock") }.to raise_error(Secupdater::Error, /Gemfile\.lock.*regular file/)
    end
  end

  describe ".write(path, content)" do
    it "writes a file in the checkout" do
      described_class.write("Gemfile.lock", "GEM\n")

      expect(File.read("Gemfile.lock")).to eq("GEM\n")
    end

    it "refuses to write through a symlink, leaving its target alone" do
      File.symlink(secret, "Gemfile.lock")

      expect { described_class.write("Gemfile.lock", "GEM\n") }.to raise_error(Secupdater::Error, /Gemfile\.lock/)
      expect(File.read(secret)).to eq("SECUPDATER_GITLAB_TOKEN=token")
    end
  end

  describe ".delete(path)" do
    it "deletes a file in the checkout, and doesn't mind if it's already gone" do
      File.write("Gemfile.lock", "GEM\n")

      described_class.delete("Gemfile.lock")
      described_class.delete("Gemfile.lock")

      expect(File.exist?("Gemfile.lock")).to be(false)
    end

    it "refuses a path outside the checkout" do
      expect { described_class.delete(secret) }.to raise_error(Secupdater::Error, /outside/)
      expect(File.exist?(secret)).to be(true)
    end
  end
end
