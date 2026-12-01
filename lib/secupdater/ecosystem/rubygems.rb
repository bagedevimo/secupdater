require "open3"
require "json"
require "bundler"

module Secupdater
  class Ecosystem
    class Rubygems < Secupdater::Ecosystem
      FROZEN_EXIT_CODE = 16
      # Bundler failures that will happen the same way at every update level:
      # GemfileNotFound, GitError, PathError, GemspecError, HTTPError, RubyVersionMismatch
      UNRETRYABLE_EXIT_CODES = [10, 11, 13, 14, 17, 18].freeze

      def self.ecosystem_name = "RubyGems"

      def manifest_paths = ["Gemfile.lock"]

      def snapshot
        Bundler::LockfileParser.new(Bundler.read_file("Gemfile.lock"))
          .specs
          .to_h { [it.name, DependencySpec.new(it.name, it.platform.to_s, it.version)] }
      end

      def diff_snapshot(a, b)
        (a.keys | b.keys).filter_map do |gem|
          next if a[gem] == b[gem]

          spec = a[gem] || b[gem]

          DependencySpecDiff.new(
            spec,
            a[gem]&.version,
            b[gem]&.version,
          )
        end
      end

      def run_update(names, level)
        output, status = Open3.capture2e(bundle_env, "bundle", *bundler_version_arg, "lock", "--update", *Array(names), "--conservative", "--#{level}", "--strict")

        if status.exitstatus == FROZEN_EXIT_CODE
          raise Secupdater::Error, "bundle lock can't change Gemfile.lock (is BUNDLE_DEPLOYMENT set?)\n#{output}"
        end

        unless status.success?
          error_class = UNRETRYABLE_EXIT_CODES.include?(status.exitstatus) ? Secupdater::UnretryableUpdateFailed : Secupdater::UpdateCommandFailed

          raise error_class.new(
            "bundle lock command returned #{status.exitstatus}",
            status.exitstatus,
            output
          )
        end
      end

      def parse_advisories(io)
        raw_report = JSON.parse(io.read)

        raw_report["results"].filter_map do |result|
          next unless result["type"] == "unpatched_gem"

          advisory = result["advisory"]
          SecurityAdvisory.new(
            result["gem"]["name"], self.class.report_id(advisory), advisory["patched_versions"],
            advisory["title"], advisory["url"], advisory["criticality"]
          )
        end.uniq # bundle-audit reports an advisory once per platform the gem is locked for
      end

      # How MR descriptions name an advisory from a bundle-audit report, e.g.
      # cve/2024-0001-ghsa/abcd-efgh
      def self.report_id(advisory)
        id = ["cve", "osvdb", "ghsa"].filter_map { "#{it}/#{advisory[it]}" if advisory[it] }.join("-")
        id.empty? ? advisory["id"] : id
      end

      def satisfies_requirement?(version, requirement)
        req = Gem::Requirement.create(requirement.split(/,\s*/))
        ver = Gem::Version.create(version)
        req.satisfied_by?(ver)
      end

      private

      def bundler_version_arg
        version = Bundler::LockfileParser.new(Bundler.read_file("Gemfile.lock")).bundler_version
        return [] unless version

        install_bundler(version)
        ["_#{version}_"]
      end

      def install_bundler(version)
        @installed_bundlers ||= Set.new
        return if @installed_bundlers.include?(version)

        output, status = Open3.capture2e(bundle_env, "gem", "install", "bundler", "--version", version.to_s, "--conservative", "--no-document")
        raise Secupdater::Error, "Couldn't install Bundler #{version}, which Gemfile.lock was bundled with\n#{output}" unless status.success?

        @installed_bundlers << version
      end

      # When secupdater itself runs under `bundle exec` (e.g. an image whose
      # entrypoint is `bundle exec`), undo what that set up so bundle lock works on
      # the Gemfile and Gemfile.lock here. PATH is left alone, as callers may have
      # changed it since.
      #
      # bundle lock evaluates the Gemfile, which is Ruby from the repo being
      # updated, so it doesn't get the GitLab token (which, run centrally, can
      # reach every opted-in project).
      def bundle_env
        original = Bundler.original_env
        rubyopt = original["RUBYOPT"]&.gsub(%r{-r\S*bundler/setup\S*}, "")&.strip

        (Bundler::EnvironmentPreserver::BUNDLER_KEYS - %w[PATH MANPATH]).to_h { [it, original[it]] }.merge(
          "BUNDLE_FROZEN" => "false",
          "BUNDLE_GEMFILE" => File.expand_path("Gemfile"),
          "BUNDLE_LOCKFILE" => nil,
          "RUBYOPT" => rubyopt.nil? || rubyopt.empty? ? nil : rubyopt,
          "SECUPDATER_GITLAB_TOKEN" => nil
        )
      end
    end
  end
end
