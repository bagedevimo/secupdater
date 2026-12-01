module Secupdater
  module Dashboard
    # Renders the dashboard issue's description: every project secupdater
    # discover listed, with its advisories and open secupdater MRs.
    #
    # The output only depends on its input (nothing like a timestamp), so it
    # comes out the same when nothing has changed, and the issue isn't edited.
    class Report
      # results: the bundle-audit report's results, or nil when there's no report
      # merge_requests: the open secupdater MRs, or nil when they couldn't be listed
      Project = Struct.new(:path, :web_url, :default_branch, :ruby_version, :status, :reason, :results, :merge_requests, keyword_init: true) do
        def checked? = status == "checked"

        # Once each, although bundle-audit reports an advisory once per platform the gem is locked for
        def advisories
          results.to_a.select { it["type"] == "unpatched_gem" }
            .uniq { [it.dig("gem", "name"), it.dig("advisory", "id")] }
            .sort_by { [it.dig("gem", "name"), it.dig("advisory", "id").to_s] }
        end

        def insecure_sources = results.to_a.select { it["type"] == "insecure_source" }.map { it["source"] }.uniq.sort

        # The open MR whose description lists the advisory, which is the one
        # for another dependency when that update also fixes this one
        def merge_request_for(advisory)
          id = Ecosystem::Rubygems.report_id(advisory["advisory"])
          merge_requests.to_a.find { it["description"].to_s.match?(/^\* #{Regexp.escape(id)}(\s|$)/) }
        end

        def uncovered_advisories = advisories.reject { merge_request_for(it) }

        # secupdater holds back updates while the project has max_open_mrs MRs
        # open, so these will get one once an MR closes. Ones with no fix won't.
        def queued_advisories(max_open_mrs)
          return [] if merge_requests.to_a.size < max_open_mrs

          uncovered_advisories.select { it.dig("advisory", "patched_versions").to_a.any? }
        end

        def needs_attention?(max_open_mrs)
          results.nil? || merge_requests.nil? || (uncovered_advisories - queued_advisories(max_open_mrs)).any? || insecure_sources.any?
        end
      end

      MARKER = "<!-- secupdater:dashboard -->"

      attr_reader :projects, :max_open_mrs

      # max_open_mrs: as secupdater run's, so the dashboard knows which
      # advisories are waiting for an MR to close rather than missing one
      def initialize(projects, max_open_mrs:)
        @projects = projects.sort_by(&:path)
        @max_open_mrs = max_open_mrs
      end

      def to_markdown
        sections = [MARKER, intro, summary, projects_table, *details, not_checked].compact
        "#{sections.join("\n\n")}\n"
      end

      private

      def checked = projects.select(&:checked?)

      def intro
        "secupdater updates this issue on each run of the central pipeline, so edits to it will be overwritten. " \
          "It keeps at most #{pluralize(max_open_mrs, "MR")} open per project, and queues the rest until one closes. " \
          ":red_circle: needs someone to look at it, :hourglass: has an open or queued MR for every advisory, " \
          ":white_check_mark: has no advisories."
      end

      def summary
        advisories = checked.sum { it.advisories.size }
        affected = checked.count { it.advisories.any? }
        queued = checked.sum { it.queued_advisories(max_open_mrs).size }
        uncovered = checked.sum { it.uncovered_advisories.size } - queued
        merge_requests = checked.sum { it.merge_requests.to_a.size }

        parts = [
          "**#{pluralize(checked.size, "project")}** checked",
          "**#{pluralize(advisories, "advisory", "advisories")}** in #{pluralize(affected, "project")}",
          "**#{pluralize(merge_requests, "open MR")}**"
        ]
        parts << "**#{queued} queued**" if queued.positive?
        parts << "**#{uncovered} without an MR**" if uncovered.positive?
        parts.join(" · ")
      end

      def projects_table
        return if checked.empty?

        rows = checked.map do |project|
          advisories = project.results.nil? ? "audit failed" : project.advisories.size
          merge_requests = project.merge_requests.nil? ? "couldn't list" : project.merge_requests.size
          row(icon(project), link(project.path, project.web_url), project.ruby_version, project.default_branch, advisories, merge_requests)
        end

        ["## Projects", "", row("", "Project", "Ruby", "Branch", "Advisories", "Open MRs"), row(*["---"] * 6), *rows].join("\n")
      end

      def icon(project)
        if project.needs_attention?(max_open_mrs) then ":red_circle:"
        elsif project.advisories.any? then ":hourglass:"
        else ":white_check_mark:"
        end
      end

      # A section for each project with anything to show
      def details
        checked.filter_map do |project|
          parts = [advisories_table(project), insecure_sources(project), merge_requests_list(project)].compact
          next if parts.empty?

          ["### #{link(project.path, project.web_url)}", *parts].join("\n\n")
        end.then { it.any? ? ["## Details", *it] : [] }
      end

      def advisories_table(project)
        return if project.advisories.empty?

        queued = project.queued_advisories(max_open_mrs)
        rows = project.advisories.map do |result|
          advisory = result["advisory"]
          merge_request = project.merge_request_for(result)
          row(
            result.dig("gem", "name"),
            result.dig("gem", "version"),
            [link(advisory["id"], advisory["url"]), advisory["title"]].compact.join(": "),
            advisory["criticality"] || "unknown",
            advisory["patched_versions"].to_a.join(", ").then { it.empty? ? "no fix yet" : it },
            if merge_request then link("!#{merge_request["iid"]}", merge_request["web_url"])
            elsif queued.include?(result) then "queued: opens when fewer than #{max_open_mrs} MRs are open"
            else "none"
            end
          )
        end

        [row("Gem", "Locked", "Advisory", "Criticality", "Fixed in", "MR"), row(*["---"] * 6), *rows].join("\n")
      end

      def insecure_sources(project)
        return if project.insecure_sources.empty?

        project.insecure_sources.map { "* Insecure gem source: `#{it}`" }.join("\n")
      end

      def merge_requests_list(project)
        return "Couldn't list its open secupdater MRs." if project.merge_requests.nil?
        return if project.merge_requests.empty?

        items = project.merge_requests.sort_by { it["iid"] }.map do |merge_request|
          auto_merge = merge_request["merge_when_pipeline_succeeds"] ? " (set to auto-merge)" : ""
          "* #{link("!#{merge_request["iid"]} #{merge_request["title"]}", merge_request["web_url"])}#{auto_merge}"
        end
        "Open MRs:\n\n#{items.join("\n")}"
      end

      def not_checked
        rest = projects.reject(&:checked?)
        return if rest.empty?

        rows = rest.map { row(link(it.path, it.web_url), "#{it.status}: #{it.reason}") }
        ["## Not checked", "", row("Project", "Why"), row("---", "---"), *rows].join("\n")
      end

      def row(*cells) = "| #{cells.map { cell(it) }.join(" | ")} |"

      def cell(value) = value.to_s.gsub("|", "\\|").gsub(/\s*\n\s*/, " ")

      def link(text, url) = url ? "[#{text.to_s.gsub(/[\[\]]/) { "\\#{it}" }}](#{url})" : text.to_s

      def pluralize(count, singular, plural = "#{singular}s") = "#{count} #{count == 1 ? singular : plural}"
    end
  end
end
