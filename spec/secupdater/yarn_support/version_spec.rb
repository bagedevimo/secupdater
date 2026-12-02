require "secupdater"
require "secupdater/yarn_support/version"

RSpec.describe Secupdater::YarnSupport::Version do
  def v(str) = described_class.parse(str)

  it "parses the parts" do
    version = v("1.22.333-beta.4+sha.5")

    expect([version.major, version.minor, version.patch, version.prerelease]).to eq([1, 22, 333, ["beta", 4]])
  end

  it "keeps the original string" do
    expect(v("1.2.3-rc.1+b7").to_s).to eq("1.2.3-rc.1+b7")
  end

  # From the semver.org precedence example, in ascending order
  it "orders prereleases like semver.org" do
    ascending = %w[1.0.0-alpha 1.0.0-alpha.1 1.0.0-alpha.beta 1.0.0-beta 1.0.0-beta.2 1.0.0-beta.11 1.0.0-rc.1 1.0.0]

    expect(ascending.shuffle(random: Random.new(1)).map { v(it) }.sort.map(&:to_s)).to eq(ascending)
  end

  it "compares numerically, not as strings" do
    expect(v("1.10.0")).to be > v("1.9.0")
    expect(v("10.0.0")).to be > v("9.99.99")
    expect(v("1.0.0-rc.10")).to be > v("1.0.0-rc.9")
  end

  it "sorts numeric prerelease identifiers before alphanumeric ones" do
    expect(v("1.0.0-1")).to be < v("1.0.0-a")
    expect(v("1.0.0-0")).to be < v("1.0.0-0a")
  end

  it "ignores build metadata for ordering" do
    expect(v("1.2.3+a") <=> v("1.2.3+b")).to eq(0)
    expect(v("1.2.3+a")).to eq(v("1.2.3"))
  end

  it "compares with non-versions as nil" do
    expect(v("1.2.3") <=> "1.2.3").to be_nil
  end

  [
    "", "1", "1.2", "1.2.3.4", "v1.2.3", "=1.2.3", " 1.2.3", "1.2.3 ", "01.2.3", "1.02.3", "1.2.03",
    "1.2.3-", "1.2.3-01", "1.2.3-a..b", "1.2.3+", "1.2.3-a_b", "1.x.3", "1.2.3\n--force", "-1.2.3", "latest",
  ].each do |bad|
    it "raises on #{bad.inspect}" do
      expect { v(bad) }.to raise_error(Secupdater::Error, /#{Regexp.escape(bad.inspect)}/)
    end
  end

  it "raises on a non-string" do
    expect { v(nil) }.to raise_error(Secupdater::Error)
    expect { v(1.2) }.to raise_error(Secupdater::Error)
  end

  it "allows a leading-zero alphanumeric prerelease identifier" do
    expect(v("1.2.3-0a").prerelease).to eq(["0a"])
  end
end
