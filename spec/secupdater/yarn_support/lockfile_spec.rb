require "secupdater"
require "secupdater/yarn_support/lockfile"

RSpec.describe Secupdater::YarnSupport::Lockfile do
  def fixture(name) = File.read(File.expand_path("../../fixtures/yarn/#{name}", __dir__))

  def entry(key, resolution, version = "1.0.0")
    <<~ENTRY
      #{key.inspect}:
        version: #{version}
        resolution: #{resolution.inspect}
        languageName: node
        linkType: hard

    ENTRY
  end

  def lockfile(*entries) = "__metadata:\n  version: 8\n  cacheKey: 10c0\n\n#{entries.join}"

  describe "a real workspace lockfile" do
    subject(:parsed) { described_class.parse(fixture("yarn.lock")) }

    it "lists every npm package with its locked versions" do
      expect(parsed.versions).to eq(
        "@babel/code-frame" => ["7.29.7"],
        "@babel/generator" => ["7.29.16"],
        "@babel/helper-environment-visitor" => ["7.24.7"],
        "@babel/helper-function-name" => ["7.24.7"],
        "@babel/helper-hoist-variables" => ["7.24.7"],
        "@babel/helper-split-export-declaration" => ["7.24.7"],
        "@babel/helper-string-parser" => ["7.29.15"],
        "@babel/helper-validator-identifier" => ["7.29.7"],
        "@babel/parser" => ["7.29.15"],
        "@babel/template" => ["7.29.7"],
        "@babel/traverse" => ["7.22.0"],
        "@babel/types" => ["7.29.15"],
        "@jridgewell/gen-mapping" => ["0.3.13"],
        "@jridgewell/resolve-uri" => ["3.1.3"],
        "@jridgewell/sourcemap-codec" => ["1.6.0"],
        "@jridgewell/trace-mapping" => ["0.3.31"],
        "debug" => ["4.4.3"],
        "globals" => ["11.12.0"],
        "js-tokens" => ["4.0.0"],
        "jsesc" => ["3.1.0"],
        "lodash" => ["4.17.15"],
        "minimist" => ["0.0.8", "1.2.5"],
        "mkdirp" => ["0.5.1"],
        "ms" => ["2.1.3"],
        "picocolors" => ["1.1.1"],
      )
    end

    it "lists the workspaces, root as ." do
      expect(parsed.workspaces).to eq([".", "packages/a"])
    end
  end

  describe "a lockfile using other protocols" do
    subject(:parsed) { described_class.parse(fixture("protocols.yarn.lock")) }

    it "keeps npm packages, aliases under their real name, and builtin patches once" do
      expect(parsed.versions).to eq(
        "JSONStream" => ["1.3.5"],
        "jsonparse" => ["1.3.1"],
        "lodash" => ["4.17.21"],
        "through" => ["2.3.8"],
        "typescript" => ["5.4.5"],
      )
    end

    it "skips git, file, link and portal packages" do
      expect(parsed.versions.keys).not_to include("is-number", "local-dep", "linked", "portaled")
    end

    it "has only the root workspace" do
      expect(parsed.workspaces).to eq(["."])
    end
  end

  it "takes a patched package's name and version from the entry" do
    parsed = described_class.parse(lockfile(
      entry("left-pad@patch:left-pad@npm%3A1.3.0#~/.yarn/patches/left-pad-npm-1.3.0-abc.patch",
        "left-pad@patch:left-pad@npm%3A1.3.0#~/.yarn/patches/left-pad-npm-1.3.0-abc.patch::version=1.3.0&hash=1a2b3c",
        "1.3.0"),
      entry("@scope/pkg@patch:@scope/pkg@npm%3A2.0.0#~/.yarn/patches/x.patch",
        "@scope/pkg@patch:@scope/pkg@npm%3A2.0.0#~/.yarn/patches/x.patch::version=2.0.0&hash=4d5e6f",
        "2.0.0"),
    ))

    expect(parsed.versions).to eq("left-pad" => ["1.3.0"], "@scope/pkg" => ["2.0.0"])
  end

  it "skips a patch of a git package" do
    parsed = described_class.parse(lockfile(
      entry("pkg@patch:pkg@https://github.com/o/pkg.git#x.patch",
        "pkg@patch:pkg@https%3A//github.com/o/pkg.git%23commit=abc#~/.yarn/patches/x.patch::version=1.0.0&hash=1"),
    ))

    expect(parsed.versions).to eq({})
  end

  it "skips exec packages" do
    parsed = described_class.parse(lockfile(entry("gen@exec:./gen.js", "gen@exec:./gen.js::hash=1&locator=root%40workspace%3A.")))

    expect(parsed.versions).to eq({})
  end

  it "sorts versions by semver, not as strings" do
    parsed = described_class.parse(lockfile(
      entry("ms@npm:^2.1.10", "ms@npm:2.1.10", "2.1.10"),
      entry("ms@npm:^2.1.9", "ms@npm:2.1.9", "2.1.9"),
      entry("ms@npm:2.1.9-beta.1", "ms@npm:2.1.9-beta.1", "2.1.9-beta.1"),
    ))

    expect(parsed.versions).to eq("ms" => ["2.1.9-beta.1", "2.1.9", "2.1.10"])
  end

  it "accepts an empty lockfile" do
    parsed = described_class.parse(lockfile)

    expect([parsed.versions, parsed.workspaces]).to eq([{}, []])
  end

  it "raises on a Yarn 1 lockfile" do
    expect { described_class.parse(fixture("yarn1.lock")) }.to raise_error(Secupdater::Error, /Berry/)
  end

  ["", "- a\n- b\n", "key: [unclosed\n", "__metadata: &a {}\nx: *a\n", "--- !ruby/object:Object {}\n"].each do |text|
    it "raises a Secupdater::Error on #{text.inspect}" do
      expect { described_class.parse(text) }.to raise_error(Secupdater::Error)
    end
  end

  it "raises on an entry without a resolution" do
    expect { described_class.parse(lockfile("\"ms@npm:^2\":\n  version: 2.1.3\n")) }
      .to raise_error(Secupdater::Error, /ms@npm:\^2/)
  end

  it "raises on an entry that isn't a mapping" do
    expect { described_class.parse(lockfile("\"ms@npm:^2\": nope\n")) }.to raise_error(Secupdater::Error, /ms@npm:\^2/)
  end

  [
    ["--force@npm:1.0.0", "--force"],
    ["Evil Name@npm:1.0.0", "Evil Name"],
    ["a..b@npm:1.0.0", "a..b"],
    ["@scope/../x@npm:1.0.0", "@scope/../x"],
    ["nameless", "nameless"],
  ].each do |resolution, name|
    it "raises naming the bad package name in #{resolution.inspect}" do
      expect { described_class.parse(lockfile(entry("x@npm:1", resolution))) }
        .to raise_error(Secupdater::Error, /#{Regexp.escape(name.inspect)}/)
    end
  end

  ["1.0.0\n--force", "latest", "1.0", 1].each do |version|
    it "raises on the npm version #{version.inspect}" do
      text = lockfile("\"ms@npm:^1\":\n  version: #{version.inspect}\n  resolution: \"ms@npm:1.0.0\"\n")

      expect { described_class.parse(text) }.to raise_error(Secupdater::Error)
    end
  end

  ["/etc", "../outside", "packages/../../x", ""].each do |path|
    it "raises on the workspace path #{path.inspect}" do
      text = lockfile(entry("w@workspace:#{path}", "w@workspace:#{path}", "0.0.0-use.local"))

      expect { described_class.parse(text) }.to raise_error(Secupdater::Error, /#{Regexp.escape(path.inspect)}/)
    end
  end
end
