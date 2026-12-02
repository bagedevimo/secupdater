require "json"
require_relative "range"
require_relative "package_name"

module Secupdater
  module YarnSupport
    # vulnerable_versions is an npm range string, see Range
    Finding = Struct.new(:name, :report_id, :title, :url, :severity, :vulnerable_versions)

    # Reads `yarn npm audit --all --recursive --json` output: one JSON object per line
    module Audit
      SEVERITIES = %w[info low moderate high critical].freeze
      GHSA_ID = /\AGHSA(?:-[0-9a-z]{4}){3}\z/

      def self.parse(io)
        findings = {}
        ranges = Hash.new { |hash, key| hash[key] = [] }

        io.each_line.with_index(1) do |line, number|
          line = line.dup.force_encoding(Encoding::UTF_8)
          raise Secupdater::Error, "yarn npm audit line #{number} isn't valid UTF-8" unless line.valid_encoding?
          next if line.strip.empty?

          finding = finding(line, number)
          key = [finding.name, finding.report_id]
          ranges[key] << finding.vulnerable_versions

          # Yarn reports an advisory once per vulnerable version line it affects, e.g. minimist 0.x and 1.x
          findings[key] = findings.key?(key) ? highest_severity(findings[key], finding) : finding
        end

        findings.map do |key, finding|
          # A blank range means any version, so it mustn't vanish from the joined string
          finding.vulnerable_versions = ranges[key].map { it.strip.empty? ? "*" : it }.uniq.join(" || ")
          finding
        end
      end

      def self.finding(line, number)
        entry = begin
          JSON.parse(line)
        rescue JSON::ParserError
          raise Secupdater::Error, "yarn npm audit line #{number} isn't JSON: #{line.strip[0, 200]}"
        end

        unless entry.is_a?(Hash) && entry["value"] && entry["children"].is_a?(Hash)
          raise Secupdater::Error, "yarn npm audit line #{number} has no value or children: #{line.strip[0, 200]}"
        end

        children = entry["children"]

        Finding.new(
          YarnSupport.check_name!(entry["value"]),
          report_id(children),
          children["Issue"],
          children["URL"],
          severity(children["Severity"]),
          Range.new(children["Vulnerable Versions"]).to_s,
        )
      end

      # The GHSA id from the advisory URL, which stays the same across a package's version lines
      def self.report_id(children)
        ghsa = children["URL"].to_s.split("/").last
        return ghsa if ghsa&.match?(GHSA_ID)

        id = children["ID"].to_s
        raise Secupdater::Error, "yarn npm audit advisory has no GHSA id or numeric ID: #{children.inspect[0, 200]}" unless id.match?(/\A\d+\z/)

        id
      end

      def self.severity(severity)
        raise Secupdater::Error, "unknown yarn npm audit severity #{severity.inspect}" unless SEVERITIES.include?(severity)

        severity
      end

      def self.highest_severity(finding, other)
        SEVERITIES.index(other.severity) > SEVERITIES.index(finding.severity) ? finding.dup.tap { it.severity = other.severity } : finding
      end

      private_class_method :finding, :report_id, :severity, :highest_severity
    end
  end
end
