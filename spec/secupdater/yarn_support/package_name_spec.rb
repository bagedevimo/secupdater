require "secupdater"
require "secupdater/yarn_support/package_name"

RSpec.describe Secupdater::YarnSupport do
  describe "NAME_PATTERN" do
    %w[lodash left-pad @babel/core @types/node lodash.merge socket.io a_b JSONStream 7zip @0x/utils].each do |name|
      it "accepts #{name}" do
        expect(name).to match(Secupdater::YarnSupport::NAME_PATTERN)
      end
    end

    [
      "", "-rf", "--force", ".hidden", "_private", "@scope/.x", "@-scope/x", "@scope/", "@/x", "scope/x", "@a/b/c",
      "has space", "a..b", "a~b", "a*b", "a(b)", "a'b", "a!b", "a:b", "café", "x\n--force", "\nx", "x\n",
    ].each do |name|
      it "rejects #{name.inspect}" do
        expect(name).not_to match(Secupdater::YarnSupport::NAME_PATTERN)
      end
    end

    it "rejects names over npm's 214 character limit" do
      expect("a" * 214).to match(Secupdater::YarnSupport::NAME_PATTERN)
      expect("a" * 215).not_to match(Secupdater::YarnSupport::NAME_PATTERN)
    end
  end

  describe ".check_name!" do
    it "returns a good name" do
      expect(described_class.check_name!("@babel/core")).to eq("@babel/core")
    end

    it "raises naming a bad one" do
      expect { described_class.check_name!("--force") }.to raise_error(Secupdater::Error, /"--force"/)
    end

    it "raises on a non-string" do
      expect { described_class.check_name!(nil) }.to raise_error(Secupdater::Error, /nil/)
    end
  end
end
