require "secupdater"

RSpec.describe Secupdater::Ecosystem do
  describe ".resolve" do
    context "'rubygems'" do
      it "returns a Secupdater::Ecosystem::Rubygems instance" do
        expect(described_class.resolve("rubygems")).to be_a(Secupdater::Ecosystem::Rubygems)
        expect(described_class.resolve("RubyGems")).to be_a(Secupdater::Ecosystem::Rubygems)
      end
    end

    context "with an executor" do
      it "gives it to the ecosystem" do
        executor = Secupdater::Executor::Docker.new(containers: { ruby: "sidecar" })

        expect(described_class.resolve("rubygems", executor:).executor).to be(executor)
      end
    end

    context "without an executor" do
      it "runs commands locally" do
        expect(described_class.resolve("rubygems").executor).to be_a(Secupdater::Executor::Local)
      end
    end

    context "unknown ecosystem" do
      it "raises Secupdater::Error naming the ecosystem" do
        expect { described_class.resolve("npm") }.to raise_error(Secupdater::Error, "Unknown ecosystem: npm")
      end
    end
  end
end
