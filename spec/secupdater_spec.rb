require "secupdater"

RSpec.describe Secupdater do
  describe Secupdater::SecurityAdvisory do
    it "takes the ranges of vulnerable versions last, for ecosystems whose advisories give those rather than patched versions" do
      advisory = described_class.new("lodash", "ghsa/abcd-efgh", [], "Prototype pollution", nil, "high", ["< 4.17.21"])

      expect(advisory).to have_attributes(name: "lodash", criticality: "high", vulnerable_versions: ["< 4.17.21"])
      expect(described_class.new("rack", "cve/1", [">= 2.0"]).vulnerable_versions).to be_nil
    end
  end

  describe ".build_logger" do
    it "logs to stderr, so log lines stay in order with errors when stdout is buffered" do
      expect { Secupdater.build_logger.warn("hello") }.to output("[WARN] hello\n").to_stderr
    end
  end
end
