module Secupdater
  class Ecosystem
    def self.ecosystem_name = raise NotImplementedError
    def ecosystem_name = self.class.ecosystem_name

    # What the executor runs commands with (keys of Executor::Docker::CONTAINER_VARIABLES)
    def self.runtimes = raise NotImplementedError

    def manifest_paths = raise NotImplementedError
    def run_update(names, level) = raise NotImplementedError
    def snapshot = raise NotImplementedError
    def diff_snapshot = raise NotImplementedError
    def parse_advisories(io) = raise NotImplementedError
    def satisfies_requirement?(version, requirement) = raise NotImplementedError

    def update_levels = [:patch, :minor, :major]

    # Whether the version an update locked the dependency at fixes the
    # advisory. version is whatever diff_snapshot gave as the dependency's
    # new version, which needn't be a single version.
    def fixes?(version, advisory)
      advisory.patched_versions.any? { satisfies_requirement?(version, it) }
    end

    # MR branches are security/<kind>/<name>-<version>, so each ecosystem's
    # runs only touch their own MRs
    def branch_prefix = "security/#{ecosystem_name.downcase}/"

    # The version a branch names, e.g. one of several locked at once
    def branch_version(version) = version.to_s

    def branch_name(name, version) = "#{branch_prefix}#{name}-#{branch_version(version)}"

    # The dependency a branch from #branch_name is for, or nil if it isn't one
    def dependency_from_branch(branch) = branch[branch_pattern, :name]

    # npm-style names, which may have an @scope/, and semver versions, which
    # may contain "-" too (e.g. 1.0.0-beta.1), so it's the version that has to
    # match exactly
    def branch_pattern
      %r{\A#{Regexp.escape(branch_prefix)}(?<name>(?:@[^/]+/)?[^/@]+)-(?<version>\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]*)?)\z}
    end

    # Runs anything that executes the repo's code
    attr_reader :executor

    def initialize(executor: Executor::Local.new)
      @executor = executor
    end

    def self.resolve(name, executor: Executor::Local.new) = class_for(name).new(executor:)

    # Without building one, e.g. to check the executor can run its runtimes first
    def self.class_for(name)
      subclasses.detect { it.ecosystem_name.downcase == name.downcase } or raise Secupdater::Error, "Unknown ecosystem: #{name}"
    end

    def try_update(names, level:)
      before = read_manifests
      run_update(names, level)
      after = read_manifests

      manifest_paths.filter_map do |path|
        next if before[path] == after[path]

        type = if before[path].nil? then "create" elsif after[path].nil? then "delete" else "update" end
        FileChange.new(path, type, after[path], before[path])
      end
    end

    private

    def read_manifests
      manifest_paths.to_h { [it, Checkout.read(it)] }
    end
  end
end

require_relative "ecosystem/rubygems"

