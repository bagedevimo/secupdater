require "fileutils"
require "net/http"
require "json"

module Secupdater
  module Discovery
    # Finds the projects in a GitLab group that have opted in to secupdater with a
    # topic, so one central pipeline can audit and update them all. For each one
    # it writes, to <output>/<project id>/, the files bundle-audit needs:
    # Gemfile.lock, and .bundler-audit.yml if the project has one (so its ignored
    # advisories stay ignored). Then <output>/projects.txt lists them, a line each:
    #
    #   <id> <path> <default branch> <Ruby version> <open secupdater MRs> <clone URL>
    #
    # None of those fields can contain spaces.
    #
    # <output>/projects.json lists every opted-in project, including the ones it
    # skipped or couldn't check and why, for `secupdater dashboard`.
    class Gitlab
      Project = Struct.new(:id, :path, :default_branch, :ruby_version, :open_merge_requests, :clone_url, keyword_init: true) do
        def to_line = [id, path, default_branch, ruby_version, open_merge_requests, clone_url].join(" ")
      end

      # secupdater uses `it` block parameters
      MINIMUM_RUBY = Gem::Version.new("3.4")

      # As Publisher::Gitlab::LABEL
      LABEL = "secupdater"

      attr_reader :access_token, :group, :topic, :logger, :failures

      def initialize(access_token, group:, topic:, logger:)
        @access_token = access_token
        @group = group
        @topic = topic
        @logger = logger
        @failures = []
        @statuses = {}
      end

      # Returns the projects it listed. Projects it couldn't check are logged and
      # left out, and recorded in #failures.
      def call(output)
        FileUtils.mkdir_p(output)

        found = []
        listed = Net::HTTP.start("gitlab.com", 443, use_ssl: true) do |http|
          group_projects(http).each do |project|
            found << discover(http, project, output)
          rescue Secupdater::Error => e
            logger.error "#{project["path_with_namespace"]}: #{e.message}"
            failures << project["path_with_namespace"]
            status(project, "failed", e.message)
          end
        end
        projects = found.compact

        File.write(File.join(output, "projects.txt"), projects.map { "#{it.to_line}\n" }.join)
        File.write(File.join(output, "projects.json"), JSON.pretty_generate(listed.map { summary(it) }))
        projects
      end

      private

      def discover(http, project, output)
        path = project["path_with_namespace"]
        branch = project["default_branch"]
        return skip(:info, project, "it has no default branch (empty repository?)") unless branch

        lockfile = file(http, project, "Gemfile.lock")
        return skip(:info, project, "it has no Gemfile.lock") unless lockfile

        ruby_version = ruby_version(http, project)
        unless ruby_version
          return skip(:warn, project, "its Ruby version can't be found in .tool-versions or .ruby-version")
        end
        if Gem::Version.new(ruby_version) < MINIMUM_RUBY
          return skip(:warn, project, "secupdater needs Ruby #{MINIMUM_RUBY} or later, and it uses #{ruby_version}", ruby_version:)
        end

        dir = File.join(output, project["id"].to_s)
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "Gemfile.lock"), lockfile)
        audit_config = file(http, project, ".bundler-audit.yml")
        File.write(File.join(dir, ".bundler-audit.yml"), audit_config) if audit_config

        Project.new(
          id: project["id"],
          path:,
          default_branch: branch,
          ruby_version:,
          open_merge_requests: open_merge_requests(http, project),
          clone_url: project["http_url_to_repo"]
        ).tap do
          status(project, "checked", ruby_version:)
          logger.info "#{path}: found, Ruby #{ruby_version}, #{it.open_merge_requests} open secupdater MRs"
        end
      end

      def skip(level, project, reason, ruby_version: nil)
        logger.public_send(level, "#{project["path_with_namespace"]}: skipped, #{reason}")
        status(project, "skipped", reason, ruby_version:)
      end

      # Returns nil, so skip can return it as discover's "not found"
      def status(project, status, reason = nil, ruby_version: nil)
        @statuses[project["id"]] = { status:, reason:, ruby_version: }
        nil
      end

      # status is checked, skipped or failed; reason says why for the last two
      def summary(project)
        {
          id: project["id"],
          path: project["path_with_namespace"],
          web_url: project["web_url"],
          default_branch: project["default_branch"],
          **@statuses.fetch(project["id"])
        }
      end

      # The group's own projects (not ones shared into it) with the topic. The
      # topic is checked here as well as in the query, so a GitLab that ignores
      # the query parameter can't widen it.
      def group_projects(http)
        (1..).lazy.map do |page|
          query = URI.encode_www_form(include_subgroups: true, with_shared: false, archived: false, topic:, per_page: 100, page:)
          JSON.parse(get(http, "groups/#{URI.encode_www_form_component(group)}/projects?#{query}").body)
        end.take_while(&:any?).flat_map { it }.select { it["topics"].to_a.include?(topic) }.to_a
      end

      def file(http, project, name)
        query = URI.encode_www_form(ref: project["default_branch"])
        get(http, "projects/#{project["id"]}/repository/files/#{URI.encode_www_form_component(name)}/raw?#{query}", allow_missing: true)&.body
      end

      VERSION_PATTERN = /\A\d+\.\d+(\.\d+)?\z/

      def ruby_version(http, project)
        version = file(http, project, ".tool-versions")&.then { it[/^ruby\s+(\S+)/, 1] }
        version ||= file(http, project, ".ruby-version")&.strip&.delete_prefix("ruby-")
        version if version&.match?(VERSION_PATTERN)
      end

      # Up to 100, which is plenty to know whether it has any
      def open_merge_requests(http, project)
        query = URI.encode_www_form(state: "opened", labels: LABEL, target_branch: project["default_branch"], per_page: 100)
        JSON.parse(get(http, "projects/#{project["id"]}/merge_requests?#{query}").body).size
      end

      def get(http, path, allow_missing: false)
        req = Net::HTTP::Get.new("/api/v4/#{path}", "PRIVATE-TOKEN" => access_token)
        res = http.request(req)

        return if allow_missing && res.is_a?(Net::HTTPNotFound)

        raise Secupdater::Error, "GitLab GET #{req.path} returned #{res.code}: #{res.body}" unless res.is_a?(Net::HTTPSuccess)

        res
      end
    end
  end
end
