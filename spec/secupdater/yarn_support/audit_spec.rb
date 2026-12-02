require "secupdater"
require "secupdater/yarn_support/audit"
require "secupdater/yarn_support/lockfile"
require "json"
require "stringio"

RSpec.describe Secupdater::YarnSupport::Audit do
  def fixture(name) = File.read(File.expand_path("../../fixtures/yarn/#{name}", __dir__))

  def line(value = "minimist", **children)
    JSON.generate(
      "value" => value,
      "children" => {
        "ID" => 1097677,
        "Issue" => "Prototype Pollution in minimist",
        "URL" => "https://github.com/advisories/GHSA-xvch-5gv4-984h",
        "Severity" => "critical",
        "Vulnerable Versions" => "<0.2.4",
        "Tree Versions" => ["0.0.8"],
        "Dependents" => ["a@workspace:packages/a"],
      }.merge(children.transform_keys(&:to_s)),
    )
  end

  def parse(*lines) = described_class.parse(StringIO.new(lines.join("\n")))

  describe "real yarn npm audit output" do
    subject(:findings) { described_class.parse(StringIO.new(fixture("audit.ndjson"))) }

    it "has one finding per package and advisory" do
      expect(findings.map { [it.name, it.report_id] }).to eq([
        ["@babel/traverse", "GHSA-67hx-6x53-jw92"],
        ["lodash", "GHSA-35jh-r3h4-6jhm"],
        ["lodash", "GHSA-p6mc-m468-83gw"],
        ["lodash", "GHSA-29mw-wpgm-hmr9"],
        ["lodash", "GHSA-r5fr-rjxr-66jc"],
        ["lodash", "GHSA-xxjr-mmjv-4gpg"],
        ["minimist", "GHSA-vh95-rmgr-6w4m"],
        ["minimist", "GHSA-xvch-5gv4-984h"],
      ])
    end

    it "merges an advisory reported once per vulnerable version line" do
      minimist = findings.find { it.report_id == "GHSA-xvch-5gv4-984h" }

      expect(minimist).to eq(Secupdater::YarnSupport::Finding.new(
        "minimist", "GHSA-xvch-5gv4-984h", "Prototype Pollution in minimist",
        "https://github.com/advisories/GHSA-xvch-5gv4-984h", "critical", "<0.2.4 || >=1.0.0 <1.2.6",
      ))
    end

    it "agrees with the lockfile about which locked versions are vulnerable" do
      versions = Secupdater::YarnSupport::Lockfile.parse(fixture("yarn.lock")).versions
      lines = fixture("audit.ndjson").lines.map { JSON.parse(it) }

      lines.each do |entry|
        range = Secupdater::YarnSupport::Range.new(entry["children"]["Vulnerable Versions"])

        entry["children"]["Tree Versions"].each do |version|
          expect(versions[entry["value"]]).to include(version)
          expect(range).to include(version)
        end
      end
    end
  end

  it "accepts a string and ignores blank lines" do
    findings = described_class.parse("\n#{line}\n   \n\n")

    expect(findings.map(&:name)).to eq(["minimist"])
  end

  it "keeps the highest severity when merging" do
    findings = parse(
      line(Severity: "low", "Vulnerable Versions": "<0.1.0"),
      line(Severity: "high", "Vulnerable Versions": ">=1.0.0 <1.2.6", ID: 2),
      line(Severity: "moderate", "Vulnerable Versions": ">=2.0.0 <2.0.1", ID: 3),
    )

    expect(findings.map(&:severity)).to eq(["high"])
  end

  it "doesn't repeat an identical range when merging" do
    findings = parse(line, line(ID: 2))

    expect(findings.first.vulnerable_versions).to eq("<0.2.4")
  end

  it "keeps a blank range, meaning any version, when merging" do
    findings = parse(line("Vulnerable Versions": ""), line(ID: 2, "Vulnerable Versions": "<1"))

    expect(findings.first.vulnerable_versions).to eq("* || <1")
  end

  it "doesn't merge the same advisory across packages" do
    findings = parse(line("minimist"), line("mkdirp"))

    expect(findings.map(&:name)).to eq(["minimist", "mkdirp"])
  end

  it "ranks every npm severity" do
    severities = %w[info low moderate high critical].shuffle(random: Random.new(2))
    findings = parse(*severities.each_with_index.map { |s, i| line(Severity: s, ID: i) })

    expect(findings.first.severity).to eq("critical")
  end

  it "raises on an unknown severity" do
    expect { parse(line(Severity: "spicy")) }.to raise_error(Secupdater::Error, /"spicy"/)
  end

  [nil, "https://example.com/advisories/1097677", "https://github.com/advisories/GHSA-zzzz", "https://github.com/advisories/GHSA-xvch-5gv4-984h/../x"].each do |url|
    it "falls back to the numeric ID when the URL is #{url.inspect}" do
      expect(parse(line(URL: url)).first.report_id).to eq("1097677")
    end
  end

  it "raises when there's no GHSA id and no numeric ID" do
    expect { parse(line(URL: nil, ID: "1; rm -rf /")) }.to raise_error(Secupdater::Error)
  end

  it "raises on a line that isn't JSON" do
    expect { parse(line, "not json") }.to raise_error(Secupdater::Error, /line 2/)
  end

  ['{"children": {}}', '{"value": "minimist"}', '["minimist"]', '{"value": "minimist", "children": []}', "null"].each do |bad|
    it "raises on #{bad}" do
      expect { parse(bad) }.to raise_error(Secupdater::Error, /line 1/)
    end
  end

  it "raises a Secupdater::Error on invalid bytes" do
    expect { parse("{\"value\":\"\u00e9\"}".dup.force_encoding("US-ASCII")) }.to raise_error(Secupdater::Error, /line 1/)
    expect { parse("{\"value\":\"\xFF\",\"children\":{}}") }.to raise_error(Secupdater::Error, /line 1/)
  end

  it "raises naming a bad package name" do
    expect { parse(line("--upgrade-all")) }.to raise_error(Secupdater::Error, /"--upgrade-all"/)
  end

  it "raises naming an unparseable vulnerable range" do
    expect { parse(line("Vulnerable Versions": "sometimes")) }.to raise_error(Secupdater::Error, /"sometimes"/)
  end
end
