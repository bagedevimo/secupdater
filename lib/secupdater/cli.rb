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
        DEFAULT_MAX_OPEN_MRS = 3

        option :ecosystem, values: ["rubygems"], required: true, desc: "Ecosystem to run checks for"

        # No default here, as dry-cli would read the environment when it loads
        option :max_open_mrs, desc: "Most secupdater MRs to have open in the project at once, opening the most severe first " \
          "(default: SECUPDATER_MAX_OPEN_MRS, or #{DEFAULT_MAX_OPEN_MRS})"

        option :executor, values: ["local", "docker"], default: "local",
          desc: "Where to run commands that execute the repo's code: here, or in a sidecar container named by SECUPDATER_RUBY_CONTAINER " \
            "that has the repo mounted at the same path, so they can't reach the GitLab token"

        option :verbose, type: :boolean, default: false
        option :debug, type: :boolean, default: false

        argument :advisories, required: true, desc: "Advisory file generated from (for example) bundle audit --output json"

        def call(ecosystem:, advisories:, executor:, verbose:, debug:, max_open_mrs: nil, **)
          log_level = if debug then :debug elsif verbose then :info else :warn end
          max_open_mrs = parse_max_open_mrs(max_open_mrs || ENV.fetch("SECUPDATER_MAX_OPEN_MRS", DEFAULT_MAX_OPEN_MRS.to_s))
          executor = Executor.resolve(executor, ENV, runtimes: Ecosystem.class_for(ecosystem).runtimes)
          results = Runner.new(ecosystem: ecosystem, log_level: log_level, publisher: publisher, max_open_mrs:, executor:).call(advisories)

          exit(1) if results.value?(:failed)
        rescue Secupdater::Error => e
          err.puts e.message
          exit(1)
        end

        private

        def parse_max_open_mrs(value)
          Integer(value, 10).tap { raise ArgumentError if it.negative? }
        rescue ArgumentError
          raise Secupdater::Error, "--max-open-mrs (or SECUPDATER_MAX_OPEN_MRS) must be a whole number, not #{value.inspect}"
        end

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
        # their diff is only the bump, even if the target branch has moved on.
        # SECUPDATER_HEAD_COMMIT is for a checkout with no .git: with
        # --executor=docker the repo's code can write to the checkout, and so
        # could plant git config that runs when secupdater next runs git.
        def head_commit
          return ENV["SECUPDATER_HEAD_COMMIT"] if ENV["SECUPDATER_HEAD_COMMIT"]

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

      class Dashboard < Dry::CLI::Command
        desc "Keep a GitLab issue up to date with the projects secupdater discover found, their advisories and open secupdater MRs"

        option :project, desc: "GitLab project (ID or path) for the issue, by default CI_PROJECT_ID"
        option :title, default: "secupdater dashboard", desc: "The issue's title"
        option :max_open_mrs, desc: "The most open secupdater MRs secupdater run keeps per project, by default SECUPDATER_MAX_OPEN_MRS or 3"
        option :verbose, type: :boolean, default: false

        argument :input, required: true, desc: "Directory secupdater discover wrote to, with each project's audit.json added"

        def call(input:, title:, verbose:, project: nil, max_open_mrs: nil, **)
          token = ENV.fetch("SECUPDATER_GITLAB_TOKEN") { raise Secupdater::Error, "SECUPDATER_GITLAB_TOKEN isn't set" }
          project ||= ENV.fetch("CI_PROJECT_ID") { raise Secupdater::Error, "--project is required outside GitLab CI, e.g. --project=my-group/secupdater" }
          logger = Secupdater.build_logger(log_level: verbose ? :info : :warn)

          dashboard = Secupdater::Dashboard::Gitlab.new(token, project:, title:, max_open_mrs: max_open_mrs_from(max_open_mrs), logger:)
          out.puts dashboard.call(input)

          exit(1) if dashboard.failures.any?
        rescue Secupdater::Error => e
          err.puts e.message
          exit(1)
        end

        private

        # The same variable as secupdater run's, so the two can't disagree in
        # the central pipeline
        def max_open_mrs_from(option)
          value = option || ENV.fetch("SECUPDATER_MAX_OPEN_MRS", "3")
          Integer(value, 10).tap { raise ArgumentError if it.negative? }
        rescue ArgumentError, TypeError
          raise Secupdater::Error, "--max-open-mrs (or SECUPDATER_MAX_OPEN_MRS) must be a whole number, not #{value.inspect}"
        end
      end

      register "run", Run
      register "discover", Discover
      register "dashboard", Dashboard
    end
  end
end
