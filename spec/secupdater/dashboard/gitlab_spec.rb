require "secupdater"
require "tmpdir"

RSpec.describe Secupdater::Dashboard::Gitlab do
  subject(:dashboard) { described_class.new("access_token", project: "delivereasy/secupdater", title: "secupdater dashboard", max_open_mrs: 3, logger:) }

  let(:log) { StringIO.new }
  let(:logger) { Dry.Logger(:test, stream: log, template: "[%<severity>s] %<message>s", level: :info) }

  let(:api) { "https://gitlab.com/api/v4" }
  let(:headers) { { "PRIVATE-TOKEN" => "access_token" } }
  let(:issues) { "#{api}/projects/delivereasy%2Fsecupdater/issues" }

  let(:core) do
    { id: 11, path: "delivereasy/core", web_url: "https://gitlab.com/delivereasy/core", default_branch: "main", status: "checked", reason: nil, ruby_version: "3.4.2" }
  end
  let(:website) do
    { id: 12, path: "delivereasy/website", web_url: "https://gitlab.com/delivereasy/website", default_branch: "main", status: "skipped", reason: "it has no Gemfile.lock", ruby_version: nil }
  end
  let(:projects) { [website, core] }

  let(:nokogiri) do
    {
      type: "unpatched_gem",
      gem: { name: "nokogiri", version: "1.19.4" },
      advisory: {
        id: "GHSA-3w22-6jfg-527w", ghsa: "3w22-6jfg-527w", url: "https://github.com/advisories/GHSA-3w22-6jfg-527w",
        title: "Nokogiri | libxml2 bug", criticality: "high", patched_versions: [">= 1.19.5"]
      }
    }
  end
  let(:loofah) do
    {
      type: "unpatched_gem",
      gem: { name: "loofah", version: "2.21.0" },
      advisory: { id: "CVE-2024-0001", cve: "2024-0001", url: "https://example.com/CVE-2024-0001", title: "XSS", criticality: nil, patched_versions: [] }
    }
  end
  # nokogiri twice, as bundle-audit reports it once per platform
  let(:audit) { { results: [nokogiri, loofah, nokogiri] } }

  let(:merge_requests) do
    [{
      iid: 7, title: "Upgrade RubyGems dependency nokogiri to version 1.19.5", web_url: "https://gitlab.com/delivereasy/core/-/merge_requests/7",
      description: "Upgrade ...:\n\n* ghsa/3w22-6jfg-527w\n", merge_when_pipeline_succeeds: true
    }]
  end

  let!(:merge_requests_stub) do
    stub_request(:get, "#{api}/projects/delivereasy%2Fcore/merge_requests")
      .with(query: { state: "opened", labels: "secupdater", target_branch: "main", per_page: "100" }, headers:)
      .to_return(status: 200, body: merge_requests.to_json)
  end

  let(:existing_issues) { [] }

  let!(:find_issue_stub) do
    stub_request(:get, issues)
      .with(query: { labels: "secupdater-dashboard", state: "opened", order_by: "created_at", sort: "asc", per_page: "1" }, headers:)
      .to_return(status: 200, body: existing_issues.to_json)
  end

  let!(:create_issue_stub) do
    stub_request(:post, issues).with(headers:).to_return(status: 201, body: { iid: 1, web_url: "https://gitlab.com/delivereasy/secupdater/-/issues/1" }.to_json)
  end

  let!(:update_issue_stub) { stub_request(:put, "#{issues}/1").with(headers:).to_return(status: 200, body: "{}") }

  around { |example| Dir.mktmpdir { |dir| @input = dir; example.run } }

  attr_reader :input

  before do
    File.write(File.join(input, "projects.json"), projects.to_json)
    FileUtils.mkdir_p(File.join(input, "11"))
    File.write(File.join(input, "11", "audit.json"), audit.to_json) if audit
  end

  def call = dashboard.call(input)

  def created_description
    description = nil
    expect(create_issue_stub.with { description = JSON.parse(it.body)["description"] }).to have_been_requested
    description
  end

  context "without a dashboard issue yet" do
    it "creates a confidential one with the label, and returns its URL" do
      expect(call).to eq("https://gitlab.com/delivereasy/secupdater/-/issues/1")

      expect(create_issue_stub.with(body: hash_including(title: "secupdater dashboard", labels: "secupdater-dashboard", confidential: true))).to have_been_requested
      expect(dashboard.failures).to be_empty
    end

    it "lists every project, its advisories once each, and which MR fixes them" do
      call

      expect(created_description).to eq(<<~MARKDOWN)
        <!-- secupdater:dashboard -->

        secupdater updates this issue on each run of the central pipeline, so edits to it will be overwritten. It keeps at most 3 MRs open per project, and queues the rest until one closes. :red_circle: needs someone to look at it, :hourglass: has an open or queued MR for every advisory, :white_check_mark: has no advisories.

        **1 project** checked · **2 advisories** in 1 project · **1 open MR** · **1 without an MR**

        ## Projects

        |  | Project | Ruby | Branch | Advisories | Open MRs |
        | --- | --- | --- | --- | --- | --- |
        | :red_circle: | [delivereasy/core](https://gitlab.com/delivereasy/core) | 3.4.2 | main | 2 | 1 |

        ## Details

        ### [delivereasy/core](https://gitlab.com/delivereasy/core)

        | Gem | Locked | Advisory | Criticality | Fixed in | MR |
        | --- | --- | --- | --- | --- | --- |
        | loofah | 2.21.0 | [CVE-2024-0001](https://example.com/CVE-2024-0001): XSS | unknown | no fix yet | none |
        | nokogiri | 1.19.4 | [GHSA-3w22-6jfg-527w](https://github.com/advisories/GHSA-3w22-6jfg-527w): Nokogiri \\| libxml2 bug | high | >= 1.19.5 | [!7](https://gitlab.com/delivereasy/core/-/merge_requests/7) |

        Open MRs:

        * [!7 Upgrade RubyGems dependency nokogiri to version 1.19.5](https://gitlab.com/delivereasy/core/-/merge_requests/7) (set to auto-merge)

        ## Not checked

        | Project | Why |
        | --- | --- |
        | [delivereasy/website](https://gitlab.com/delivereasy/website) | skipped: it has no Gemfile.lock |
      MARKDOWN
    end
  end

  context "when an MR for another dependency also fixes the advisory" do
    let(:merge_requests) { super().map { it.merge(description: "* ghsa/3w22-6jfg-527w\n* cve/2024-0001 (loofah)\n") } }

    it "shows that MR against it, and the project as waiting on its MRs" do
      call

      expect(created_description).to include("| loofah | 2.21.0 | [CVE-2024-0001](https://example.com/CVE-2024-0001): XSS | unknown | no fix yet | [!7]")
      expect(created_description).to include("| :hourglass: | [delivereasy/core]")
    end
  end

  context "with fewer open MRs than secupdater keeps open, none for an advisory with a fix" do
    let(:merge_requests) { super().map { it.merge(description: "* cve/2024-1001\n") } }

    it "shows it as missing an MR, and the project as needing a look" do
      call

      expect(created_description).to include("| >= 1.19.5 | none |", "| :red_circle: | [delivereasy/core]", "**2 without an MR**")
      expect(created_description).not_to include("queued:", "queued**")
    end
  end

  context "with as many open MRs as secupdater keeps open" do
    let(:merge_requests) do
      (1..3).map do |iid|
        { iid:, title: "Upgrade RubyGems dependency rack", web_url: "https://gitlab.com/delivereasy/core/-/merge_requests/#{iid}", description: "* cve/2024-100#{iid}\n" }
      end
    end

    it "shows the advisories with a fix as queued, not missing an MR" do
      call

      expect(created_description).to include(
        "| nokogiri | 1.19.4 | [GHSA-3w22-6jfg-527w](https://github.com/advisories/GHSA-3w22-6jfg-527w): Nokogiri \\| libxml2 bug | high | >= 1.19.5 | queued: opens when fewer than 3 MRs are open |"
      )
      expect(created_description).to include("**3 open MRs** · **1 queued** · **1 without an MR**")
    end

    it "still shows the ones without a fix as missing an MR, and the project as needing a look" do
      call

      expect(created_description).to include("| loofah | 2.21.0 | [CVE-2024-0001](https://example.com/CVE-2024-0001): XSS | unknown | no fix yet | none |")
      expect(created_description).to include("| :red_circle: | [delivereasy/core]")
    end

    context "and only queued advisories without an MR" do
      let(:audit) { { results: [nokogiri] } }

      it "shows the project as waiting, not needing a look" do
        call

        expect(created_description).to include("| :hourglass: | [delivereasy/core]")
        expect(created_description).to include("**3 open MRs** · **1 queued**")
        expect(created_description).not_to include("without an MR")
      end

      context "but an insecure gem source" do
        let(:audit) { { results: [nokogiri, { type: "insecure_source", source: "http://rubygems.org/" }] } }

        it "still shows the project as needing a look" do
          call

          expect(created_description).to include("| :red_circle: | [delivereasy/core]")
        end
      end
    end
  end

  context "with no advisories" do
    let(:audit) { { results: [] } }
    let(:merge_requests) { [] }

    it "shows the project as fine, without a section of its own" do
      call

      expect(created_description).to include("| :white_check_mark: | [delivereasy/core]")
      expect(created_description).not_to include("## Details")
    end
  end

  context "when bundle-audit didn't write a report" do
    let(:audit) { nil }

    it "says the audit failed" do
      call

      expect(created_description).to include("| :red_circle: | [delivereasy/core](https://gitlab.com/delivereasy/core) | 3.4.2 | main | audit failed | 1 |")
    end
  end

  context "when a project's MRs can't be listed" do
    let!(:merge_requests_stub) do
      stub_request(:get, "#{api}/projects/delivereasy%2Fcore/merge_requests").with(query: hash_including({})).to_return(status: 500, body: "oops")
    end

    it "still publishes, saying so, and records the failure" do
      call

      expect(created_description).to include("| 2 | couldn't list |", "Couldn't list its open secupdater MRs.")
      expect(dashboard.failures).to eq(["delivereasy/core"])
    end
  end

  context "with a dashboard issue already" do
    let(:existing_issues) { [{ iid: 1, title: "secupdater dashboard", description:, web_url: "https://gitlab.com/delivereasy/secupdater/-/issues/1" }] }
    let(:description) { "old" }

    it "updates it" do
      expect(call).to eq("https://gitlab.com/delivereasy/secupdater/-/issues/1")

      expect(update_issue_stub.with(body: hash_including(title: "secupdater dashboard", description: a_string_starting_with("<!-- secupdater:dashboard -->")))).to have_been_requested
      expect(create_issue_stub).not_to have_been_requested
    end

    context "that's up to date" do
      let(:description) do
        projects = JSON.parse([website, core].to_json).map do |project|
          Secupdater::Dashboard::Report::Project.new(**project.except("id").transform_keys(&:to_sym))
        end
        projects.last.results = JSON.parse(audit.to_json)["results"]
        projects.last.merge_requests = JSON.parse(merge_requests.to_json)
        # GitLab drops the trailing newline
        Secupdater::Dashboard::Report.new(projects, max_open_mrs: 3).to_markdown.strip
      end

      it "leaves it alone, so its history doesn't fill up" do
        call

        expect(update_issue_stub).not_to have_been_requested
        expect(create_issue_stub).not_to have_been_requested
      end
    end
  end

  context "without projects.json" do
    before { File.delete(File.join(input, "projects.json")) }

    it "says to run discover first" do
      expect { call }.to raise_error(Secupdater::Error, /run secupdater discover first/)
    end
  end
end
