require "secupdater"
require "tmpdir"

RSpec.describe Secupdater::Discovery::Gitlab do
  subject(:discovery) { described_class.new("access_token", group: "delivereasy", topic: "secupdater", logger:) }

  let(:log) { StringIO.new }
  let(:logger) { Dry.Logger(:test, stream: log, template: "[%<severity>s] %<message>s", level: :info) }

  let(:api) { "https://gitlab.com/api/v4" }
  let(:headers) { { "PRIVATE-TOKEN" => "access_token" } }

  let(:core) do
    {
      id: 11,
      path_with_namespace: "delivereasy/core",
      default_branch: "main",
      topics: ["secupdater", "rails"],
      web_url: "https://gitlab.com/delivereasy/core",
      http_url_to_repo: "https://gitlab.com/delivereasy/core.git"
    }
  end
  let(:projects) { [core] }

  let!(:group_projects_stub) do
    stub_request(:get, "#{api}/groups/delivereasy/projects")
      .with(query: { include_subgroups: "true", with_shared: "false", archived: "false", topic: "secupdater", per_page: "100", page: "1" }, headers:)
      .to_return(status: 200, body: projects.to_json)
  end

  let!(:last_page_stub) do
    stub_request(:get, "#{api}/groups/delivereasy/projects")
      .with(query: hash_including(page: "2"))
      .to_return(status: 200, body: "[]")
  end

  let(:files) do
    {
      "Gemfile.lock" => "GEM\n  specs:\n",
      ".tool-versions" => "nodejs 22.1.0\nruby 3.4.2\n"
    }
  end

  before do
    # Every file that isn't in `files` is missing
    stub_request(:get, %r{\A#{api}/projects/\d+/repository/files/[^/]+/raw\?ref=main\z})
      .with(headers:)
      .to_return do |request|
        name = URI.decode_www_form_component(request.uri.path[%r{files/([^/]+)/raw}, 1])
        files.key?(name) ? { status: 200, body: files[name] } : { status: 404, body: '{"message":"404 File Not Found"}' }
      end
  end

  let(:open_merge_requests) { [] }

  let!(:open_merge_requests_stub) do
    stub_request(:get, "#{api}/projects/11/merge_requests")
      .with(query: { state: "opened", labels: "secupdater", target_branch: "main", per_page: "100" }, headers:)
      .to_return(status: 200, body: open_merge_requests.to_json)
  end

  around { |example| Dir.mktmpdir { |dir| @output = dir; example.run } }

  attr_reader :output

  def discover = discovery.call(output)
  def projects_txt = File.read(File.join(output, "projects.txt"))
  def projects_json = JSON.parse(File.read(File.join(output, "projects.json")))

  describe "#call(output)" do
    it "lists an opted-in project with its Ruby version, and writes its Gemfile.lock" do
      discover

      expect(projects_txt).to eq("11 delivereasy/core main 3.4.2 0 https://gitlab.com/delivereasy/core.git\n")
      expect(File.read(File.join(output, "11", "Gemfile.lock"))).to eq("GEM\n  specs:\n")
      expect(discovery.failures).to be_empty
    end

    it "lists it in projects.json too, for the dashboard" do
      discover

      expect(projects_json).to eq([{
        "id" => 11, "path" => "delivereasy/core", "web_url" => "https://gitlab.com/delivereasy/core",
        "default_branch" => "main", "status" => "checked", "reason" => nil, "ruby_version" => "3.4.2"
      }])
    end

    context "with open secupdater MRs" do
      let(:open_merge_requests) { [{ iid: 4 }, { iid: 5 }] }

      it "counts them, so the project still gets a run to close any no longer needed" do
        discover

        expect(projects_txt).to start_with("11 delivereasy/core main 3.4.2 2 ")
      end
    end

    context "with a .bundler-audit.yml" do
      let(:files) { super().merge(".bundler-audit.yml" => "ignore:\n  - CVE-2024-0001\n") }

      it "writes it next to the Gemfile.lock, so the audit still ignores what the project ignores" do
        discover

        expect(File.read(File.join(output, "11", ".bundler-audit.yml"))).to eq("ignore:\n  - CVE-2024-0001\n")
      end
    end

    context "with the Ruby version in .ruby-version instead" do
      let(:files) { { "Gemfile.lock" => "GEM\n", ".ruby-version" => "ruby-3.4.1\n" } }

      it "uses that" do
        discover

        expect(projects_txt).to start_with("11 delivereasy/core main 3.4.1 ")
      end
    end

    context "without a Ruby version" do
      let(:files) { { "Gemfile.lock" => "GEM\n" } }

      it "skips it and says why" do
        discover

        expect(projects_txt).to eq("")
        expect(log.string).to include("delivereasy/core: skipped, its Ruby version can't be found")
      end
    end

    context "on a Ruby older than secupdater supports" do
      let(:files) { super().merge(".tool-versions" => "ruby 3.3.6\n") }

      it "skips it and says why" do
        discover

        expect(projects_txt).to eq("")
        expect(log.string).to include("delivereasy/core: skipped, secupdater needs Ruby 3.4 or later, and it uses 3.3.6")
        expect(projects_json.first).to include(
          "status" => "skipped", "reason" => "secupdater needs Ruby 3.4 or later, and it uses 3.3.6", "ruby_version" => "3.3.6"
        )
      end
    end

    context "without a Gemfile.lock" do
      let(:files) { { ".tool-versions" => "ruby 3.4.2\n" } }

      it "skips it" do
        discover

        expect(projects_txt).to eq("")
        expect(open_merge_requests_stub).not_to have_been_requested
      end
    end

    context "with an empty repository" do
      let(:core) { super().merge(default_branch: nil) }

      it "skips it" do
        expect(discover).to eq([])
      end
    end

    context "when GitLab ignores the topic filter" do
      let(:projects) { [core, core.merge(id: 12, path_with_namespace: "delivereasy/website", topics: [])] }

      it "still only lists projects with the topic" do
        discover

        expect(projects_txt.lines.map { it.split.first }).to eq(["11"])
      end
    end

    context "with more than one page of projects" do
      let!(:last_page_stub) do
        stub_request(:get, "#{api}/groups/delivereasy/projects")
          .with(query: hash_including(page: "2"))
          .to_return(status: 200, body: [core.merge(id: 13, path_with_namespace: "delivereasy/api")].to_json)
      end

      before do
        stub_request(:get, "#{api}/groups/delivereasy/projects").with(query: hash_including(page: "3")).to_return(status: 200, body: "[]")
        stub_request(:get, "#{api}/projects/13/merge_requests").with(query: hash_including({})).to_return(status: 200, body: "[]")
      end

      it "lists projects from every page" do
        discover

        expect(projects_txt.lines.map { it.split.first }).to eq(["11", "13"])
      end
    end

    context "when one project can't be checked" do
      let(:projects) { [core.merge(id: 13, path_with_namespace: "delivereasy/api"), core] }

      before do
        stub_request(:get, "#{api}/projects/13/merge_requests")
          .with(query: hash_including({}))
          .to_return(status: 500, body: "oops")
      end

      it "lists the others, and records the failure" do
        discover

        expect(projects_txt.lines.map { it.split.first }).to eq(["11"])
        expect(discovery.failures).to eq(["delivereasy/api"])
        expect(log.string).to include("delivereasy/api: GitLab GET", "returned 500")
        expect(projects_json.map { it.values_at("path", "status") }).to eq([["delivereasy/api", "failed"], ["delivereasy/core", "checked"]])
        expect(projects_json.first["reason"]).to include("returned 500")
      end
    end

    context "when the group can't be listed" do
      let!(:group_projects_stub) do
        stub_request(:get, "#{api}/groups/delivereasy/projects").with(query: hash_including({})).to_return(status: 404, body: '{"message":"404 Group Not Found"}')
      end

      it "raises" do
        expect { discover }.to raise_error(Secupdater::Error, /404 Group Not Found/)
      end
    end
  end
end
