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

  describe ".class_for(name)" do
    it "finds the ecosystem's class without building one, whatever the case" do
      expect(described_class.class_for("rubygems")).to be(Secupdater::Ecosystem::Rubygems)
      expect(described_class.class_for("RubyGems")).to be(Secupdater::Ecosystem::Rubygems)
    end

    it "raises Secupdater::Error naming an unknown ecosystem" do
      expect { described_class.class_for("npm") }.to raise_error(Secupdater::Error, "Unknown ecosystem: npm")
    end
  end

  describe ".runtimes" do
    it "is what RubyGems runs commands with, so --executor=docker only needs those containers" do
      expect(Secupdater::Ecosystem::Rubygems.runtimes).to eq([:ruby])
    end
  end

  # The base class, named like an ecosystem other than RubyGems, rather than a
  # subclass, which .resolve would then find
  describe "MR branches" do
    subject(:ecosystem) { described_class.new.tap { allow(it).to receive(:ecosystem_name).and_return("Yarn") } }

    describe "#branch_name(name, version)" do
      it "puts the ecosystem in the branch, so each ecosystem's runs only touch their own MRs" do
        expect(ecosystem.branch_name("lodash", "4.17.21")).to eq("security/yarn/lodash-4.17.21")
        expect(ecosystem.branch_name("@babel/core", Gem::Version.new("7.23.2"))).to eq("security/yarn/@babel/core-7.23.2")
      end

      it "uses #branch_version for the version" do
        allow(ecosystem).to receive(:branch_version).with(["4.17.20", "4.17.21"]).and_return("4.17.21")

        expect(ecosystem.branch_name("lodash", ["4.17.20", "4.17.21"])).to eq("security/yarn/lodash-4.17.21")
      end
    end

    describe "#branch_version(version)" do
      it "is the version as a string" do
        expect(ecosystem.branch_version(Gem::Version.new("1.0"))).to eq("1.0")
      end
    end

    describe "#dependency_from_branch(branch)" do
      it "gives the name of the dependency a branch of this ecosystem's is for" do
        {
          "security/yarn/lodash-4.17.21" => "lodash",
          "security/yarn/@babel/core-7.23.2" => "@babel/core",
          "security/yarn/is-number-7.0.0" => "is-number",
          "security/yarn/utf-8-validate-5.0.10" => "utf-8-validate",
          "security/yarn/core-js-3.0.0-beta.1" => "core-js",
          "security/yarn/@scope/a-b-1.0.0-rc-2+build.5" => "@scope/a-b"
        }.each do |branch, name|
          expect(ecosystem.dependency_from_branch(branch)).to eq(name), branch
        end
      end

      it "is nil for other ecosystems' branches, and anything else" do
        [
          "security/redis-5.0.0",
          "security/css_parser-1.1.0",
          "security/npm/lodash-4.17.21",
          "security/yarn/a/b/c-1.0.0",
          "security/yarn/lodash",
          "security/yarn/lodash-latest",
          "secupdater/ruby-3.4.2"
        ].each do |branch|
          expect(ecosystem.dependency_from_branch(branch)).to be_nil, branch
        end
      end
    end
  end
end
