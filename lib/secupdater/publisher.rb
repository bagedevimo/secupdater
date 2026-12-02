module Secupdater
  class Publisher
    attr_reader :ecosystem, :bump, :advisories, :changes, :level, :moved

    def initialize = raise NotImplementedError

    # Returns [status, message], with a message explaining any status other
    # than :published (e.g. :declined, :skipped or :up_to_date)
    def run = raise NotImplementedError

    # level: the update level that resolved it (e.g. :minor)
    # moved: DependencySpecDiffs for every other dependency the update moved
    def call(ecosystem, dependency_bump, advisories, changes, level: nil, moved: [])
      @ecosystem = ecosystem
      @bump = dependency_bump
      @advisories = advisories
      @changes = changes
      @level = level
      @moved = moved

      run
    end

    # Called once every dependency has been through #call, with the ecosystem
    # and the names of all its dependencies that have advisories, so it only
    # tidies up that ecosystem's MRs. Returns messages about anything it
    # tidied up.
    def finish(ecosystem, vulnerable_names) = []

    # Whether #call would update or replace an MR that's already open for this
    # bump's dependency, rather than add one, so it doesn't count towards a cap
    # on open MRs. Takes the ecosystem as it can come before any #call.
    def merge_request_open_for?(ecosystem, dependency_bump) = raise NotImplementedError

    # How many MRs secupdater has open in the project, of any kind
    def open_merge_request_count = raise NotImplementedError

    def reference(dependency_bump = bump, ecosystem: self.ecosystem) = ecosystem.branch_name(dependency_bump.dependency.name, dependency_bump.to)

    def title = "Upgrade #{ecosystem.ecosystem_name} dependency #{bump.dependency.name} to version #{bump.to}"

    # Has to come out the same every run for the same update, as publishers
    # compare it to tell whether an MR is up to date
    def description
      kind = " (#{level} update)" if level
      heading = "Upgrade #{ecosystem.ecosystem_name} dependency #{bump.dependency.name} from #{bump.from} to #{bump.to}#{kind} " \
        "to address the following security advisories:"
      items = advisories.map { advisory_item(it) }.join("\n")

      "#{[heading, items, moved_table, footer].compact.join("\n\n")}\n"
    end

    # Where it says how to handle the MR, if anywhere
    def footer = nil

    private

    # The dashboard finds the MR for an advisory by a line starting
    # "* <report_id>" followed by whitespace, so keep that prefix
    def advisory_item(advisory)
      # Advisories for other dependencies this update also fixes say which one
      item = "* #{advisory.report_id}"
      item += " (#{advisory.name})" unless advisory.name == bump.dependency.name

      title = advisory.title&.gsub(/\s+/, " ")&.strip
      details = [title && link(title, advisory.url), advisory.criticality && "#{advisory.criticality} criticality"].compact
      details.empty? ? item : "#{item} — #{details.join(", ")}"
    end

    def moved_table
      return if moved.empty?

      rows = moved.sort_by { it.dependency.name }.map do
        "| #{it.dependency.name} | #{it.from || "added"} | #{it.to || "removed"} |"
      end
      <<~MARKDOWN.chomp
        <details><summary>Also moved by this update (#{moved.length})</summary>

        | Dependency | From | To |
        | --- | --- | --- |
        #{rows.join("\n")}

        </details>
      MARKDOWN
    end

    def link(text, url) = url ? "[#{text.gsub(/[\[\]]/) { "\\#{it}" }}](#{url})" : text

    def pluralize(count, singular, plural = nil)
      if count == 1
        "#{count} #{singular}"
      elsif plural
        "#{count} #{plural}"
      else
        "#{count} #{singular}s"
      end
    end
  end

end
