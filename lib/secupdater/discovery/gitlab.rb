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
      end

      # Returns the projects it listed. Projects it couldn't check are logged and
      # left out, and recorded in #failures.
      def call(output)
        FileUtils.mkdir_p(output)

        projects = Net::HTTP.start("gitlab.com", 443, use_ssl: true) do |http|
          group_projects(http).filter_map do |project|
            discover(http, project, output)
          rescue Secupdater::Error => e
            logger.error "#{project["path_with_namespace"]}: #{e.message}"
            failures << project["path_with_namespace"]
            nil
          end
        end

        File.write(File.join(output, "projects.txt"), projects.map { "#{it.to_line}\n" }.join)
        projects
      end

      private

      def discover(http, project, output)
        path = project["path_with_namespace"]
        branch = project["default_branch"]
        return skip(:info, "#{path}: skipped, it has no default branch (empty repository?)") unless branch

        lockfile = file(http, project, "Gemfile.lock")
        return skip(:info, "#{path}: skipped, it has no Gemfile.lock") unless lockfile

        ruby_version = ruby_version(http, project)
        unless ruby_version
          return skip(:warn, "#{path}: skipped, its Ruby version can't be found in .tool-versions or .ruby-version")
        end
        if Gem::Version.new(ruby_version) < MINIMUM_RUBY
          return skip(:warn, "#{path}: skipped, secupdater needs Ruby #{MINIMUM_RUBY} or later, and it uses #{ruby_version}")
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
        ).tap { logger.info "#{path}: found, Ruby #{ruby_version}, #{it.open_merge_requests} open secupdater MRs" }
      end

      def skip(level, message)
        logger.public_send(level, message)
        nil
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
