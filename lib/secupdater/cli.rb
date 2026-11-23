require "dry/cli"
require "open3"

module Secupdater
  module CLI
    def self.run
      Dry::CLI.new(Commands).call
    end
    
    module Commands
      extend Dry::CLI::Registry

      class Run < Dry::CLI::Command
        option :ecosystem, values: ["rubygems"], required: true, desc: "Ecosystem to run checks for"

        option :verbose, type: :boolean, default: false
        option :debug, type: :boolean, default: false

        argument :advisories, required: true, desc: "Advisory file generated from (for example) bundle audit --output json"

        def call(ecosystem:, advisories:, verbose:, debug:)
          log_level = if debug then :debug elsif verbose then :info else :warn end
          results = Runner.new(ecosystem: ecosystem, log_level: log_level, publisher: publisher).call(advisories)

          exit(1) if results.value?(:failed)
        rescue Secupdater::Error => e
          err.puts e.message
          exit(1)
        end

        private

        def publisher
          return unless ENV["SECUPDATER_GITLAB_TOKEN"]

          # SECUPDATER_* for when it runs from another project's pipeline (see secupdater discover)
          project_id = ENV["SECUPDATER_PROJECT_ID"] || ENV.fetch("CI_PROJECT_ID")
          target_branch = ENV["SECUPDATER_TARGET_BRANCH"] || ENV.fetch("CI_DEFAULT_BRANCH")

          Publisher::Gitlab.new(ENV["SECUPDATER_GITLAB_TOKEN"], project_id, target_branch, head_commit)
        rescue KeyError => e
          raise Secupdater::Error, "SECUPDATER_GITLAB_TOKEN is set but #{e.key} isn't"
        end

        # Update branches start from the commit the lockfile was read from, so
        # their diff is only the bump, even if the target branch has moved on
        def head_commit
          output, status = Open3.capture2e("git", "rev-parse", "--verify", "HEAD")
          raise Secupdater::Error, "Can't find the current git commit to base updates on: #{output}" unless status.success?

          output.strip
        end
      end

      class Discover < Dry::CLI::Command
        desc "Find the GitLab projects in a group that have opted in with a topic, for running secupdater from a central project"

        option :group, required: true, desc: "GitLab group (ID or path) to look in, including its subgroups"
        option :topic, default: "secupdater", desc: "Topic a project needs to be included"
        option :verbose, type: :boolean, default: false

        argument :output, required: true, desc: "Directory to write each project's files and projects.txt to"

        def call(output:, topic:, verbose:, group: nil, **)
          # dry-cli doesn't enforce required options
          raise Secupdater::Error, "--group is required, e.g. --group=my-group" unless group

          token = ENV.fetch("SECUPDATER_GITLAB_TOKEN") { raise Secupdater::Error, "SECUPDATER_GITLAB_TOKEN isn't set" }
          logger = Secupdater.build_logger(log_level: verbose ? :info : :warn)

          discovery = Discovery::Gitlab.new(token, group:, topic:, logger:)
          discovery.call(output)

          exit(1) if discovery.failures.any?
        rescue Secupdater::Error => e
          err.puts e.message
          exit(1)
        end
      end

      register "run", Run
      register "discover", Discover
    end
  end
end
