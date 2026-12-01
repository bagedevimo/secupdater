require "net/http"
require "json"

module Secupdater
  module Dashboard
    # Keeps one issue in a GitLab project (the central project, in its pipeline)
    # up to date with every project secupdater discover listed, their
    # advisories and their open secupdater MRs.
    #
    # Reads what the central pipeline's discover job leaves in its output
    # directory: projects.json, and each checked project's <id>/audit.json from
    # bundle-audit. The MRs are listed fresh, as the update job will have opened
    # and closed some since discover ran.
    #
    # The issue is the open one with the LABEL label. Closing it gets a new one
    # on the next run. It's confidential, as it lists unfixed advisories.
    class Gitlab
      LABEL = "secupdater-dashboard"

      # As Publisher::Gitlab::LABEL
      MERGE_REQUEST_LABEL = "secupdater"

      attr_reader :access_token, :project, :title, :max_open_mrs, :logger, :failures

      def initialize(access_token, project:, title:, max_open_mrs:, logger:)
        @access_token = access_token
        @project = project
        @title = title
        @max_open_mrs = max_open_mrs
        @logger = logger
        @failures = []
      end

      # Returns the issue's URL. Projects whose MRs it couldn't list are shown as
      # such, logged, and recorded in #failures.
      def call(input)
        projects = load_projects(input)

        Net::HTTP.start("gitlab.com", 443, use_ssl: true) do |http|
          projects.select(&:checked?).each do |project|
            project.merge_requests = merge_requests(http, project)
          rescue Secupdater::Error => e
            logger.error "#{project.path}: #{e.message}"
            failures << project.path
          end

          publish(http, Report.new(projects, max_open_mrs:).to_markdown)
        end
      end

      private

      def load_projects(input)
        path = File.join(input, "projects.json")
        raise Secupdater::Error, "#{path} doesn't exist, run secupdater discover first" unless File.file?(path)

        JSON.parse(File.read(path)).map do |project|
          Report::Project.new(
            path: project["path"],
            web_url: project["web_url"],
            default_branch: project["default_branch"],
            ruby_version: project["ruby_version"],
            status: project["status"],
            reason: project["reason"],
            results: (audit_results(File.join(input, project["id"].to_s, "audit.json")) if project["status"] == "checked")
          )
        end
      end

      # nil when bundle-audit didn't write a report
      def audit_results(path)
        return unless File.size?(path)

        JSON.parse(File.read(path))["results"]
      rescue JSON::ParserError
        nil
      end

      def merge_requests(http, project)
        query = URI.encode_www_form(state: "opened", labels: MERGE_REQUEST_LABEL, target_branch: project.default_branch, per_page: 100)
        JSON.parse(request(http, Net::HTTP::Get, "projects/#{URI.encode_www_form_component(project.path)}/merge_requests?#{query}").body)
      end

      # Only edits the issue when the description has changed, so an hourly
      # run doesn't fill its history
      def publish(http, description)
        issues_path = "projects/#{URI.encode_www_form_component(self.project)}/issues"
        query = URI.encode_www_form(labels: LABEL, state: "opened", order_by: "created_at", sort: "asc", per_page: 1)
        issue = JSON.parse(request(http, Net::HTTP::Get, "#{issues_path}?#{query}").body).first

        if issue.nil?
          issue = JSON.parse(request(http, Net::HTTP::Post, issues_path, { title:, description:, labels: LABEL, confidential: true }).body)
          logger.info "Created the dashboard, #{issue["web_url"]}"
        elsif issue["description"].to_s.strip != description.strip || issue["title"] != title
          request(http, Net::HTTP::Put, "#{issues_path}/#{issue["iid"]}", { title:, description: })
          logger.info "Updated the dashboard, #{issue["web_url"]}"
        else
          logger.info "The dashboard is up to date, #{issue["web_url"]}"
        end

        issue["web_url"]
      end

      def request(http, type, path, data = nil)
        req = type.new("/api/v4/#{path}", "PRIVATE-TOKEN" => access_token, "Content-Type" => "application/json")
        req.body = data.to_json if data

        res = http.request(req)
        raise Secupdater::Error, "GitLab #{req.method} #{req.path} returned #{res.code}: #{res.body}" unless res.is_a?(Net::HTTPSuccess)

        res
      end
    end
  end
end
