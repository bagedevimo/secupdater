require "secupdater"
require "stringio"
require "tmpdir"

RSpec.describe Secupdater::Ecosystem::Rubygems do
  subject(:rubygems) { described_class.new }

  def lockfile(css_parser_version)
    <<~LOCKFILE
      GEM
        remote: https://rubygems.org/
        specs:
          addressable (2.8.0)
          css_parser (#{css_parser_version})
            addressable

      PLATFORMS
        ruby

      DEPENDENCIES
        css_parser

      BUNDLED WITH
         2.5.0
    LOCKFILE
  end

  def spec(name, version) = Secupdater::DependencySpec.new(name, "ruby", Gem::Version.new(version))

  around do |example|
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write("Gemfile.lock", lockfile("1.0.0"))
        example.run
      end
    end
  end

  describe "#parse_advisories(io)" do
    context "bundle-audit JSON with unpatched_gem and insecure_source results" do
      let(:report) do
        {
          results: [
            {
              type: "unpatched_gem",
              gem: { name: "css_parser", version: "1.0.0" },
              advisory: {
                id: "CVE-2024-0001", cve: "2024-0001", osvdb: nil, ghsa: "abcd-efgh", patched_versions: [">= 1.1.0"],
                title: "Regex DoS", url: "https://github.com/advisories/GHSA-abcd-efgh", criticality: "high"
              }
            },
            { type: "insecure_source", source: "http://rubygems.org/" }
          ]
        }
      end

      it "returns one advisory per unpatched gem with a joined cve/ghsa id, patched_versions and details for MR descriptions" do
        expect(rubygems.parse_advisories(StringIO.new(report.to_json))).to eq([
          Secupdater::SecurityAdvisory.new(
            "css_parser", "cve/2024-0001-ghsa/abcd-efgh", [">= 1.1.0"],
            "Regex DoS", "https://github.com/advisories/GHSA-abcd-efgh", "high"
          )
        ])
      end
    end

    context "an advisory with none of cve, osvdb or ghsa" do
      let(:report) do
        {
          results: [
            {
              type: "unpatched_gem",
              gem: { name: "css_parser", version: "1.0.0" },
              advisory: { id: "RUBYSEC-2024-1", cve: nil, osvdb: nil, ghsa: nil, patched_versions: [">= 1.1.0"] }
            }
          ]
        }
      end

      it "falls back to the advisory id" do
        expect(rubygems.parse_advisories(StringIO.new(report.to_json)).map(&:report_id)).to eq(["RUBYSEC-2024-1"])
      end
    end

    context "the same advisory reported once per platform the gem is locked for" do
      let(:result) do
        {
          type: "unpatched_gem",
          gem: { name: "nokogiri", version: "1.19.4" },
          advisory: { id: "GHSA-3w22-6jfg-527w", ghsa: "3w22-6jfg-527w", patched_versions: [">= 1.19.5"] }
        }
      end
      let(:report) { { results: [result, result] } }

      it "returns it once" do
        expect(rubygems.parse_advisories(StringIO.new(report.to_json)).map(&:report_id)).to eq(["ghsa/3w22-6jfg-527w"])
      end
    end
  end

  describe "#snapshot" do
    context "fixture Gemfile.lock in root" do
      it "maps gem name to DependencySpec with version" do
        expect(rubygems.snapshot).to eq(
          "addressable" => spec("addressable", "2.8.0"),
          "css_parser" => spec("css_parser", "1.0.0")
        )
      end
    end
  end

  context "Gemfile.lock replaced with a symlink, e.g. by the repo's code in a sidecar" do
    around do |example|
      Dir.mktmpdir do |outside|
        File.write(File.join(outside, "environ"), lockfile("6.6.6"))
        File.delete("Gemfile.lock")
        File.symlink(File.join(outside, "environ"), "Gemfile.lock")
        example.run
      end
    end

    it "won't snapshot it" do
      expect { rubygems.snapshot }.to raise_error(Secupdater::Error, /Gemfile\.lock/)
    end

    it "won't return its content as a change, so it can't be committed" do
      executor = instance_double(Secupdater::Executor::Local, run: ["", instance_double(Process::Status, success?: true, exitstatus: 0)])

      expect { described_class.new(executor:).try_update("css_parser", level: :patch) }.to raise_error(Secupdater::Error, /Gemfile\.lock/)
    end
  end

  describe "#diff_snapshot" do
    context "one gem bumped, one added, one removed" do
      it "returns a diff for each with from/to" do
        before = { "css_parser" => spec("css_parser", "1.0.0"), "public_suffix" => spec("public_suffix", "4.0.0") }
        after = { "css_parser" => spec("css_parser", "1.1.0"), "addressable" => spec("addressable", "2.8.0") }

        expect(rubygems.diff_snapshot(before, after)).to contain_exactly(
          Secupdater::DependencySpecDiff.new(spec("css_parser", "1.0.0"), Gem::Version.new("1.0.0"), Gem::Version.new("1.1.0")),
          Secupdater::DependencySpecDiff.new(spec("public_suffix", "4.0.0"), Gem::Version.new("4.0.0"), nil),
          Secupdater::DependencySpecDiff.new(spec("addressable", "2.8.0"), nil, Gem::Version.new("2.8.0"))
        )
      end
    end

    context "unchanged gems" do
      it "leaves them out of the diff" do
        snapshot = { "css_parser" => spec("css_parser", "1.0.0") }

        expect(rubygems.diff_snapshot(snapshot, snapshot.dup)).to be_empty
      end
    end
  end

  describe "#satisfies_requirement?" do
    it "matches ~>, >= and a version that's too low" do
      expect(rubygems.satisfies_requirement?("1.1.5", "~> 1.1.4")).to be(true)
      expect(rubygems.satisfies_requirement?("1.2.0", "~> 1.1.4")).to be(false)
      expect(rubygems.satisfies_requirement?("2.0.0", ">= 1.1.0")).to be(true)
      expect(rubygems.satisfies_requirement?("1.0.0", ">= 1.1.0")).to be(false)
    end

    it "matches comma-separated requirements from bundle audit" do
      expect(rubygems.satisfies_requirement?("7.3.5", "~> 7.3, >= 7.3.5")).to be(true)
      expect(rubygems.satisfies_requirement?("7.3.4", "~> 7.3, >= 7.3.5")).to be(false)
      expect(rubygems.satisfies_requirement?("8.0.0", "~> 7.3, >= 7.3.5")).to be(false)
    end
  end

  describe "#branch_name(name, version)" do
    it "is security/<name>-<version>, as before there were other ecosystems" do
      expect(rubygems.branch_name("css_parser", Gem::Version.new("1.1.0"))).to eq("security/css_parser-1.1.0")
    end
  end

  describe "#dependency_from_branch(branch)" do
    it "gives the gem a branch is for, including ones opened before there were other ecosystems" do
      {
        "security/css_parser-1.0.5" => "css_parser",
        "security/net-ssh-7.3.8" => "net-ssh",
        "security/css_parser-extra-1.1.0" => "css_parser-extra",
        "security/rack-2.0" => "rack",
        "security/nokogiri-1.16.0.rc1" => "nokogiri"
      }.each do |branch, name|
        expect(rubygems.dependency_from_branch(branch)).to eq(name), branch
      end
    end

    it "is nil for other ecosystems' branches, as gem names never contain /, and anything else" do
      ["security/yarn/lodash-4.17.21", "security/yarn/@babel/core-7.23.2", "secupdater/ruby-3.4.2", "security/rack"].each do |branch|
        expect(rubygems.dependency_from_branch(branch)).to be_nil, branch
      end
    end
  end

  describe "#fixes?(version, advisory)" do
    def advisory(*patched) = Secupdater::SecurityAdvisory.new("css_parser", "cve/2024-0001", patched)

    it "is true when the version satisfies any of the advisory's patched versions" do
      expect(rubygems.fixes?(Gem::Version.new("1.1.5"), advisory("~> 1.1.4"))).to be(true)
      expect(rubygems.fixes?("2.0.0", advisory("~> 1.1.4", ">= 2.0.0"))).to be(true)
    end

    it "is false when it satisfies none of them" do
      expect(rubygems.fixes?("1.2.0", advisory("~> 1.1.4"))).to be(false)
      expect(rubygems.fixes?("1.0.0", advisory("~> 7.3, >= 7.3.5", ">= 8.0.0"))).to be(false)
    end
  end

  describe "#try_update" do
    let(:status) { instance_double(Process::Status, success?: true, exitstatus: 0) }
    let(:original_env) { {} }
    let(:bundle_env) do
      {
        "BUNDLE_BIN_PATH" => nil,
        "BUNDLE_FROZEN" => "false",
        "BUNDLE_GEMFILE" => File.expand_path("Gemfile"),
        "BUNDLE_LOCKFILE" => nil,
        "BUNDLER_SETUP" => nil,
        "BUNDLER_VERSION" => nil,
        "GEM_HOME" => nil,
        "GEM_PATH" => nil,
        "RB_USER_INSTALL" => nil,
        "RUBYLIB" => nil,
        "RUBYOPT" => nil,
        "SECUPDATER_GITLAB_TOKEN" => nil # unset, so the repo's Gemfile can't read it
      }
    end

    let(:install_status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

    before do
      allow(Bundler).to receive(:original_env).and_return(original_env)
      allow(Open3).to receive(:capture2e).with(anything, "gem", any_args).and_return(["", install_status])
    end

    context "lockfile bundled with a Bundler other than the one running" do
      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["", status]) }

      it "installs that Bundler if it's missing, then runs bundle lock with it" do
        rubygems.try_update("css_parser", level: :patch)

        expect(Open3).to have_received(:capture2e).with(bundle_env, "gem", "install", "bundler", "--version", "2.5.0", "--conservative", "--no-document").ordered
        expect(Open3).to have_received(:capture2e).with(bundle_env, "bundle", "_2.5.0_", "lock", any_args).ordered
      end

      it "only installs it once per run" do
        rubygems.try_update("css_parser", level: :patch)
        rubygems.try_update("css_parser", level: :minor)

        expect(Open3).to have_received(:capture2e).with(anything, "gem", any_args).once
      end
    end

    context "lockfile without BUNDLED WITH" do
      before do
        File.write("Gemfile.lock", lockfile("1.0.0").sub(/\nBUNDLED WITH\n.*\n\z/, ""))
        allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["", status])
      end

      it "runs bundle lock with whichever Bundler RubyGems picks, without installing one" do
        rubygems.try_update("css_parser", level: :patch)

        expect(Open3).not_to have_received(:capture2e).with(anything, "gem", any_args)
        expect(Open3).to have_received(:capture2e).with(bundle_env, "bundle", "lock", "--update", "css_parser", "--conservative", "--patch", "--strict")
      end
    end

    context "locked Bundler can't be installed" do
      let(:install_status) { instance_double(Process::Status, success?: false, exitstatus: 2) }

      before do
        allow(Open3).to receive(:capture2e).with(anything, "gem", any_args).and_return(["Could not find a valid gem 'bundler' (= 2.5.0)", install_status])
        allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args)
      end

      it "raises Secupdater::Error rather than UpdateCommandFailed, so the run stops, and doesn't run bundle lock" do
        expect { rubygems.try_update("css_parser", level: :patch) }.to raise_error(Secupdater::Error) do
          expect(it).not_to be_a(Secupdater::UpdateCommandFailed)
          expect(it.message).to include("Bundler 2.5.0", "Could not find a valid gem")
        end
        expect(Open3).not_to have_received(:capture2e).with(anything, "bundle", any_args)
      end
    end

    context "command succeeds" do
      before do
        allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args) do
          File.write("Gemfile.lock", lockfile("1.1.0"))
          ["Bundle updated!", status]
        end
      end

      it "runs a strict, conservative, unfrozen bundle lock --update at the given level" do
        rubygems.try_update("css_parser", level: :minor)

        expect(Open3).to have_received(:capture2e).with(bundle_env, "bundle", "_2.5.0_", "lock", "--update", "css_parser", "--conservative", "--minor", "--strict")
      end

      it "returns the lockfile change with its new and original content" do
        expect(rubygems.try_update("css_parser", level: :patch)).to eq([
          Secupdater::FileChange.new("Gemfile.lock", "update", lockfile("1.1.0"), lockfile("1.0.0"))
        ])
      end
    end

    context "command succeeds without changing anything" do
      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["Bundle updated!", status]) }

      it "returns no file changes" do
        expect(rubygems.try_update("css_parser", level: :patch)).to eq([])
      end
    end

    context "gem name containing shell metacharacters" do
      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["", status]) }

      it "passes it as a single argument without going through a shell" do
        rubygems.try_update("css_parser; touch pwned", level: :patch)

        expect(Open3).to have_received(:capture2e).with(bundle_env, "bundle", "_2.5.0_", "lock", "--update", "css_parser; touch pwned", "--conservative", "--patch", "--strict")
      end
    end

    context "secupdater itself running under bundle exec for another bundle" do
      let(:original_env) do
        {
          "GEM_HOME" => "/usr/local/bundle",
          "BUNDLE_GEMFILE" => "/elsewhere/Gemfile",
          "BUNDLE_LOCKFILE" => "/elsewhere/Gemfile.lock",
          "RUBYOPT" => "-W0 -rbundler/setup"
        }
      end

      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["", status]) }

      it "runs bundle lock with Bundler's settings from before bundle exec, on the Gemfile in the working directory" do
        rubygems.try_update("css_parser", level: :patch)

        expect(Open3).to have_received(:capture2e).with(
          bundle_env.merge("GEM_HOME" => "/usr/local/bundle", "RUBYOPT" => "-W0"),
          "bundle", "_2.5.0_", "lock", "--update", "css_parser", "--conservative", "--patch", "--strict"
        )
      end
    end

    context "command exits 1" do
      let(:status) { instance_double(Process::Status, success?: false, exitstatus: 1) }

      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["Could not find gem 'css_parser'", status]) }

      it "raises a retryable UpdateCommandFailed with the integer exit code and combined output" do
        expect { rubygems.try_update("css_parser", level: :patch) }.to raise_error(Secupdater::UpdateCommandFailed) do
          expect(it).not_to be_a(Secupdater::UnretryableUpdateFailed)
          expect(it.exit_code).to eq(1)
          expect(it.output).to eq("Could not find gem 'css_parser'")
        end
      end
    end

    {
      10 => "Gemfile not found",
      11 => "git source couldn't be fetched",
      13 => "path source not found",
      14 => "gemspec invalid",
      17 => "HTTP error",
      18 => "Ruby version mismatch"
    }.each do |exit_code, reason|
      context "command exits #{exit_code} (#{reason})" do
        let(:status) { instance_double(Process::Status, success?: false, exitstatus: exit_code) }

        before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return([reason, status]) }

        it "raises UnretryableUpdateFailed with the exit code and output" do
          expect { rubygems.try_update("css_parser", level: :patch) }.to raise_error(Secupdater::UnretryableUpdateFailed) do
            expect(it.exit_code).to eq(exit_code)
            expect(it.output).to eq(reason)
          end
        end
      end
    end

    context "with another executor (e.g. a Docker sidecar)" do
      subject(:rubygems) { described_class.new(executor:) }

      let(:executor) { instance_double(Secupdater::Executor::Docker) }

      before do
        allow(Open3).to receive(:capture2e)
        allow(executor).to receive(:run).and_return(["", status])
      end

      it "runs gem install and bundle lock with it in the Ruby runtime, with only the env bundle lock needs" do
        rubygems.try_update("css_parser", level: :patch)

        env = { "BUNDLE_FROZEN" => "false", "BUNDLE_GEMFILE" => File.expand_path("Gemfile"), "BUNDLE_LOCKFILE" => nil }
        expect(executor).to have_received(:run).with(:ruby, "gem", "install", "bundler", "--version", "2.5.0", "--conservative", "--no-document", env:).ordered
        expect(executor).to have_received(:run).with(:ruby, "bundle", "_2.5.0_", "lock", "--update", "css_parser", "--conservative", "--patch", "--strict", env:).ordered
        expect(Open3).not_to have_received(:capture2e)
      end
    end

    context "command exits 16 (frozen lockfile)" do
      let(:status) { instance_double(Process::Status, success?: false, exitstatus: 16) }

      before { allow(Open3).to receive(:capture2e).with(anything, "bundle", any_args).and_return(["frozen mode is set", status]) }

      it "raises Secupdater::Error rather than UpdateCommandFailed, so the run stops" do
        expect { rubygems.try_update("css_parser", level: :patch) }.to raise_error(Secupdater::Error) do
          expect(it).not_to be_a(Secupdater::UpdateCommandFailed)
          expect(it.message).to include("frozen mode is set")
        end
      end
    end
  end
end
