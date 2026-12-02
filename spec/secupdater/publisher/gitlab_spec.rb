require "secupdater"
require "secupdater/publisher"
require "secupdater/publisher/gitlab"

RSpec.describe Secupdater::Publisher::Gitlab do
  subject(:gitlab) { described_class.new("access_token", "123", "main", "abc123") }

  let(:ecosystem) { Secupdater::Ecosystem::Rubygems.new }
  # The base class, named like another ecosystem, rather than a subclass that Ecosystem.resolve would find
  let(:yarn) { Secupdater::Ecosystem.new.tap { allow(it).to receive(:ecosystem_name).and_return("Yarn") } }
  let(:dep) { Secupdater::DependencySpec.new("css_parser", "ruby", Gem::Version.new("1.0.0")) }
  let(:advisories) { [Secupdater::SecurityAdvisory.new("css_parser", "cve/2024-0001", [">= 1.1.0"])] }
  let(:bump) { Secupdater::DependencySpecDiff.new(dep, "1.0.0", "1.1.0") }
  let(:changes) { [Secupdater::FileChange.new("Gemfile.lock", "update", "abc", "xyz")] }

  let(:footer) do
    "---\nOpened by secupdater, which keeps this MR up to date with `main` and, if it needs approval, sets it to merge once it's approved and its pipeline passes. " \
      "Closing it declines css_parser 1.1.0; reopen it or remove its `secupdater` label to have it updated again."
  end
  let(:expected_description) do
    "Upgrade RubyGems dependency css_parser from 1.0.0 to 1.1.0 to address the following security advisories:\n\n" \
      "* cve/2024-0001\n\n#{footer}\n"
  end

  let(:api) { "https://gitlab.com/api/v4" }
  let(:project_api) { "#{api}/projects/123" }
  let(:bot_email) { "group_1_bot_abc@noreply.gitlab.com" }

  let(:headers) do
    {
      "PRIVATE-TOKEN" => "access_token",
      content_type: "application/json"
    }
  end

  let(:existing_merge_requests) { [] }
  let(:branch_exists) { false }
  let(:branch_commits) { [{ author_name: "release-utilities", author_email: bot_email }] }
  let(:branch_lockfile) { "old" }

  let(:commit_body) do
    {
      branch: "security/css_parser-1.1.0",
      start_sha: "abc123",
      commit_message: "Upgrade RubyGems dependency css_parser to version 1.1.0",
      actions: [{ action: "update", file_path: "Gemfile.lock", content: "abc" }]
    }
  end

  let!(:find_mr_stub) do
    stub_request(:get, "#{project_api}/merge_requests")
      .with(query: { source_branch: "security/css_parser-1.1.0", target_branch: "main" }, headers: headers)
      .to_return(status: 200, body: existing_merge_requests.to_json)
  end

  let!(:find_branch_stub) do
    stub_request(:get, "#{project_api}/repository/branches/security%2Fcss_parser-1.1.0")
      .to_return(status: branch_exists ? 200 : 404, body: "{}")
  end

  let!(:compare_stub) do
    stub_request(:get, "#{project_api}/repository/compare")
      .with(query: { from: "main", to: "security/css_parser-1.1.0" })
      .to_return(status: 200, body: { commits: branch_commits }.to_json)
  end

  let(:target_diffs_since_branch) { [] }

  let!(:target_moved_on_stub) do
    stub_request(:get, "#{project_api}/repository/compare")
      .with(query: { from: "security/css_parser-1.1.0", to: "abc123" })
      .to_return(status: 200, body: { commits: [], diffs: target_diffs_since_branch }.to_json)
  end

  let!(:user_stub) do
    stub_request(:get, "#{api}/user")
      .to_return(status: 200, body: { id: 42, email: bot_email, commit_email: bot_email, public_email: "" }.to_json)
  end

  let!(:branch_file_stub) do
    stub_request(:get, "#{project_api}/repository/files/Gemfile.lock/raw")
      .with(query: { ref: "security/css_parser-1.1.0" })
      .to_return(status: 200, body: branch_lockfile)
  end

  let!(:create_commit_stub) do
    stub_request(:post, "#{project_api}/repository/commits")
      .with(body: commit_body, headers: headers)
      .to_return(status: 201, body: "{}")
  end

  let!(:force_commit_stub) do
    stub_request(:post, "#{project_api}/repository/commits")
      .with(body: commit_body.merge(force: true), headers: headers)
      .to_return(status: 201, body: "{}")
  end

  let!(:create_mr_stub) do
    stub_request(:post, "#{project_api}/merge_requests")
      .with(body: {
        source_branch: "security/css_parser-1.1.0",
        target_branch: "main",
        remove_source_branch: true,
        labels: ["secupdater"],
        title: "Upgrade RubyGems dependency css_parser to version 1.1.0",
        description: expected_description,
      }, headers: headers)
      .to_return(status: 201, body: { iid: 9 }.to_json)
  end

  let(:head_pipeline) { nil }
  let(:merge_request_details) do
    { sha: "def456", draft: false, merge_when_pipeline_succeeds: false, head_pipeline: }
  end

  let!(:get_merge_request_stub) do
    stub_request(:get, %r{\A#{project_api}/merge_requests/\d+\z})
      .with(headers: headers)
      .to_return(status: 200, body: merge_request_details.to_json)
  end

  let(:approvals_required) { 1 }
  let!(:approvals_stub) do
    stub_request(:get, %r{\A#{project_api}/merge_requests/\d+/approvals\z})
      .with(headers: headers)
      .to_return(status: 200, body: { approvals_required: }.to_json)
  end

  let!(:auto_merge_stub) do
    stub_request(:put, %r{\A#{project_api}/merge_requests/\d+/merge\z})
      .with(body: { auto_merge: true, sha: "def456", should_remove_source_branch: true }, headers: headers)
      .to_return(status: 200, body: "{}")
  end

  def publish = gitlab.call(ecosystem, bump, advisories, changes)

  describe "#call(ecosystem, bump, advisories, changes)" do
    context "no branch or MR yet" do
      it "creates the branch from start_sha and a labelled merge request" do
        expect(publish).to eq([:published, nil])

        expect(create_commit_stub).to have_been_requested
        expect(create_mr_stub).to have_been_requested
      end

      it "leaves auto-merge to the next run, as the commit has no pipeline yet" do
        publish

        expect(get_merge_request_stub).not_to have_been_requested
        expect(auto_merge_stub).not_to have_been_requested
      end
    end

    context "with advisories for other gems the update also fixes" do
      let(:advisories) do
        [
          Secupdater::SecurityAdvisory.new("css_parser", "cve/2024-0001", [">= 1.1.0"]),
          Secupdater::SecurityAdvisory.new("addressable", "ghsa/abcd-efgh", [">= 2.9.0"])
        ]
      end

      let!(:create_mr_stub) do
        stub_request(:post, "#{project_api}/merge_requests")
          .with(body: hash_including(
            source_branch: "security/css_parser-1.1.0",
            description: a_string_including("\n\n* cve/2024-0001\n* ghsa/abcd-efgh (addressable)\n\n")
          ))
          .to_return(status: 201, body: { iid: 9 }.to_json)
      end

      it "names the other gem against its advisories" do
        publish

        expect(create_mr_stub).to have_been_requested
      end
    end

    context "with advisory details, an update level and other dependencies the update moved" do
      let(:advisories) do
        [
          Secupdater::SecurityAdvisory.new("css_parser", "cve/2024-0001", [">= 1.1.0"], "Regex DoS in\n[selector] parsing", "https://github.com/advisories/GHSA-aaaa-bbbb-cccc", "high"),
          Secupdater::SecurityAdvisory.new("addressable", "ghsa/abcd-efgh", [">= 2.9.0"], "Template injection", nil, nil),
          Secupdater::SecurityAdvisory.new("public_suffix", "cve/2024-0002", [">= 6.0.0"], nil, nil, "low")
        ]
      end
      let(:moved) do
        [
          Secupdater::DependencySpecDiff.new(Secupdater::DependencySpec.new("public_suffix", "ruby", nil), "5.0.0", "6.0.1"),
          Secupdater::DependencySpecDiff.new(Secupdater::DependencySpec.new("addressable", "ruby", nil), "2.8.0", "2.9.0"),
          Secupdater::DependencySpecDiff.new(Secupdater::DependencySpec.new("crass", "ruby", nil), nil, "1.0.6"),
          Secupdater::DependencySpecDiff.new(Secupdater::DependencySpec.new("old_dep", "ruby", nil), "0.1.0", nil)
        ]
      end
      let(:expected_description) do
        <<~MARKDOWN
          Upgrade RubyGems dependency css_parser from 1.0.0 to 1.1.0 (minor update) to address the following security advisories:

          * cve/2024-0001 — [Regex DoS in \\[selector\\] parsing](https://github.com/advisories/GHSA-aaaa-bbbb-cccc), high criticality
          * ghsa/abcd-efgh (addressable) — Template injection
          * cve/2024-0002 (public_suffix) — low criticality

          <details><summary>Also moved by this update (4)</summary>

          | Dependency | From | To |
          | --- | --- | --- |
          | addressable | 2.8.0 | 2.9.0 |
          | crass | added | 1.0.6 |
          | old_dep | 0.1.0 | removed |
          | public_suffix | 5.0.0 | 6.0.1 |

          </details>

          #{footer}
        MARKDOWN
      end

      def publish = gitlab.call(ecosystem, bump, advisories, changes, level: :minor, moved:)

      it "describes each advisory, the level and every other dependency it moved" do
        publish

        expect(create_mr_stub).to have_been_requested
      end

      it "keeps each advisory findable by the dashboard" do
        publish

        merge_request = { "description" => expected_description }
        project = Secupdater::Dashboard::Report::Project.new(merge_requests: [merge_request])
        # The bundle-audit advisories behind each report_id above
        [{ "cve" => "2024-0001" }, { "ghsa" => "abcd-efgh" }, { "cve" => "2024-0002" }].each do
          expect(project.merge_request_for("advisory" => it)).to be(merge_request)
        end
      end
    end

    context "deleting a file" do
      let(:changes) { [Secupdater::FileChange.new("Gemfile.lock", "delete", nil, "xyz")] }

      let!(:create_commit_stub) do
        stub_request(:post, "#{project_api}/repository/commits")
          .with(body: hash_including(actions: [{ action: "delete", file_path: "Gemfile.lock" }]))
          .to_return(status: 201, body: "{}")
      end

      it "doesn't send content for the action" do
        publish

        expect(create_commit_stub).to have_been_requested
      end
    end

    context "API returns 4xx" do
      let!(:create_commit_stub) do
        stub_request(:post, "#{project_api}/repository/commits")
          .to_return(status: 400, body: '{"message":"A branch called security/css_parser-1.1.0 already exists"}')
      end

      it "raises Secupdater::PublishFailed including the response body" do
        expect { publish }.to raise_error(Secupdater::PublishFailed, /400.*already exists/)

        expect(create_mr_stub).not_to have_been_requested
      end
    end

    context "a closed MR for this version" do
      let(:existing_merge_requests) { [{ iid: 7, state: "closed", labels: ["secupdater"] }] }
      let(:branch_exists) { true }

      it "treats the update as declined, without touching the branch" do
        expect(publish).to eq([:declined, "security/css_parser-1.1.0 was closed in !7, reopen it or remove its secupdater label to have it updated again"])

        expect(a_request(:post, //)).not_to have_been_made
      end

      context "whose branch has since been deleted" do
        let(:branch_exists) { false }

        it "still treats the update as declined" do
          expect(publish.first).to eq(:declined)

          expect(a_request(:post, //)).not_to have_been_made
        end
      end
    end

    context "a closed MR without the secupdater label (e.g. from before labels)" do
      let(:existing_merge_requests) { [{ iid: 7, state: "closed", labels: [] }] }

      it "doesn't count as declined, so opens a new MR" do
        expect(publish).to eq([:published, nil])

        expect(create_mr_stub).to have_been_requested
      end
    end

    context "a merged MR for this version" do
      let(:existing_merge_requests) { [{ iid: 7, state: "merged", labels: ["secupdater"] }] }

      it "doesn't open another" do
        expect(publish).to eq([:declined, "security/css_parser-1.1.0 was merged in !7, reopen it or remove its secupdater label to have it updated again"])

        expect(a_request(:post, //)).not_to have_been_made
      end
    end

    context "an open MR, labelled or not" do
      let(:description) { expected_description }
      let(:existing_merge_requests) { [{ iid: 7, state: "opened", labels: [], description: }, { iid: 3, state: "closed", labels: ["secupdater"] }] }
      let(:branch_exists) { true }

      let!(:update_description_stub) do
        stub_request(:put, "#{project_api}/merge_requests/7")
          .with(body: { description: expected_description }, headers: headers)
          .to_return(status: 200, body: "{}")
      end

      context "whose branch already has these changes" do
        let(:branch_lockfile) { "abc" }

        context "but whose description lists different advisories (e.g. the update has since absorbed another gem's)" do
          let(:description) { expected_description.sub("cve/2024-0001", "cve/2023-9999") }

          it "updates the description, without committing" do
            expect(publish).to eq([:published, nil])

            expect(update_description_stub).to have_been_requested
            expect(a_request(:post, "#{project_api}/repository/commits")).not_to have_been_made
          end
        end

        it "leaves it alone" do
          expect(publish).to eq([:up_to_date, nil])

          expect(a_request(:post, //)).not_to have_been_made
        end

        describe "auto-merge" do
          context "with a pipeline running for the branch's head commit" do
            let(:head_pipeline) { { sha: "def456", status: "running" } }

            it "sets the MR to auto-merge, pinned to that commit" do
              expect(publish).to eq([:up_to_date, nil])

              expect(a_request(:put, "#{project_api}/merge_requests/7/merge")).to have_been_made
            end

            context "on an MR that needs no approval" do
              let(:approvals_required) { 0 }

              it "leaves it for someone to merge by hand, as it would merge unreviewed" do
                expect(publish).to eq([:up_to_date, nil])

                expect(a_request(:get, "#{project_api}/merge_requests/7/approvals")).to have_been_made
                expect(auto_merge_stub).not_to have_been_requested
              end
            end

            context "already set to auto-merge" do
              let(:merge_request_details) { super().merge(merge_when_pipeline_succeeds: true) }

              it "doesn't set it again" do
                publish

                expect(auto_merge_stub).not_to have_been_requested
              end
            end

            context "on a draft MR" do
              let(:merge_request_details) { super().merge(draft: true) }

              it "leaves it for whoever marked it draft" do
                publish

                expect(auto_merge_stub).not_to have_been_requested
              end
            end

            context "that GitLab won't merge (e.g. it has conflicts)" do
              let!(:auto_merge_stub) do
                stub_request(:put, "#{project_api}/merge_requests/7/merge")
                  .to_return(status: 405, body: '{"message":"405 Method Not Allowed"}')
              end

              it "says so, without failing the update" do
                expect(publish).to eq([:up_to_date, "security/css_parser-1.1.0: couldn't set !7 to auto-merge, GitLab returned 405: {\"message\":\"405 Method Not Allowed\"}"])
              end
            end

            context "when the token isn't allowed to merge" do
              let!(:auto_merge_stub) do
                stub_request(:put, "#{project_api}/merge_requests/7/merge")
                  .to_return(status: 401, body: '{"message":"401 Unauthorized"}')
              end

              it "says so, without failing the update" do
                expect(publish).to eq([:up_to_date, "security/css_parser-1.1.0: couldn't set !7 to auto-merge, GitLab returned 401: {\"message\":\"401 Unauthorized\"}"])
              end
            end
          end

          context "without a pipeline" do
            it "waits for one" do
              publish

              expect(get_merge_request_stub).to have_been_requested
              expect(auto_merge_stub).not_to have_been_requested
            end
          end

          context "with a pipeline for an older commit" do
            let(:head_pipeline) { { sha: "abc000", status: "success" } }

            it "waits for one for the head commit" do
              publish

              expect(auto_merge_stub).not_to have_been_requested
            end
          end

          %w[failed canceled skipped].each do |status|
            context "with a #{status} pipeline" do
              let(:head_pipeline) { { sha: "def456", status: } }

              it "doesn't set it, as the pipeline can't pass" do
                publish

                expect(auto_merge_stub).not_to have_been_requested
              end
            end
          end
        end

        context "but main has changed other files since the branch was cut" do
          let(:target_diffs_since_branch) { [{ old_path: "app/models/user.rb", new_path: "app/models/user.rb" }] }

          it "leaves it alone" do
            expect(publish).to eq([:up_to_date, nil])

            expect(a_request(:post, //)).not_to have_been_made
          end
        end

        context "but main's Gemfile.lock has changed since the branch was cut (e.g. another MR made some of the same bumps)" do
          let(:target_diffs_since_branch) { [{ old_path: "Gemfile.lock", new_path: "Gemfile.lock" }] }

          it "replaces the branch's commit, from start_sha, so it doesn't show changes main already has" do
            expect(publish).to eq([:published, nil])

            expect(force_commit_stub).to have_been_requested
            expect(create_mr_stub).not_to have_been_requested
          end
        end
      end

      context "whose branch is out of date" do
        it "replaces the branch's commit, from start_sha, without opening another MR" do
          expect(publish).to eq([:published, nil])

          expect(force_commit_stub).to have_been_requested
          expect(create_mr_stub).not_to have_been_requested
        end

        context "with a pipeline for the replaced commit" do
          let(:head_pipeline) { { sha: "def456", status: "running" } }

          it "leaves auto-merge to the next run, once the new commit has a pipeline" do
            publish

            expect(auto_merge_stub).not_to have_been_requested
          end
        end
      end

      context "whose branch has a commit from someone else" do
        let(:branch_commits) do
          [
            { author_name: "release-utilities", author_email: bot_email },
            { author_name: "Jo Bloggs", author_email: "jo@example.com" }
          ]
        end

        let(:existing_notes) { [] }

        let!(:notes_stub) do
          stub_request(:get, "#{project_api}/merge_requests/7/notes")
            .with(query: { per_page: "100" }, headers: headers)
            .to_return(status: 200, body: existing_notes.to_json)
        end

        let!(:comment_stub) do
          stub_request(:post, "#{project_api}/merge_requests/7/notes")
            .with(body: { body: <<~BODY.chomp }, headers: headers)
              <!-- secupdater:skipping -->
              This branch has commits from Jo Bloggs, so secupdater won't update it any more, including rebasing it when `main` changes.

              To hand it back, delete the branch, or force-push it without those commits, and secupdater will take it over on its next run.
            BODY
            .to_return(status: 201, body: "{}")
        end

        it "leaves the branch alone and says why" do
          expect(publish).to eq([:skipped, "security/css_parser-1.1.0 has commits from Jo Bloggs, so it won't be updated"])

          expect(a_request(:post, "#{project_api}/repository/commits")).not_to have_been_made
          expect(a_request(:put, //)).not_to have_been_made
        end

        it "comments on the MR to say secupdater has stopped updating it" do
          publish

          expect(comment_stub).to have_been_requested
        end

        context "when it has already said so" do
          let(:existing_notes) do
            [
              { author: { id: 7 }, body: "Thanks, I've fixed the spec" },
              { author: { id: 42 }, body: "<!-- secupdater:skipping -->\nThis branch has commits from Jo Bloggs…" }
            ]
          end

          it "doesn't say it again" do
            expect(publish.first).to eq(:skipped)

            expect(a_request(:post, //)).not_to have_been_made
          end
        end

        context "when only someone else has posted the marker (e.g. quoting it)" do
          let(:existing_notes) { [{ author: { id: 7 }, body: "> <!-- secupdater:skipping -->" }] }

          it "still says so" do
            publish

            expect(comment_stub).to have_been_requested
          end
        end
      end

      context "a branch without an MR, with a commit from someone else" do
        let(:existing_merge_requests) { [] }
        let(:branch_commits) { [{ author_name: "Jo Bloggs", author_email: "jo@example.com" }] }

        it "skips it without commenting anywhere" do
          expect(publish.first).to eq(:skipped)

          expect(a_request(:any, %r{/notes})).not_to have_been_made
        end
      end

      context "whose branch has been deleted" do
        let(:branch_exists) { false }

        it "recreates the branch without opening another MR" do
          expect(publish).to eq([:published, nil])

          expect(create_commit_stub).to have_been_requested
          expect(create_mr_stub).not_to have_been_requested
        end
      end
    end

    context "a branch left without an MR (e.g. MR creation failed, or an MR from before labels)" do
      let(:branch_exists) { true }

      it "replaces the branch's commit and opens an MR" do
        expect(publish).to eq([:published, nil])

        expect(force_commit_stub).to have_been_requested
        expect(create_mr_stub).to have_been_requested
      end

      context "that already has these changes" do
        let(:branch_lockfile) { "abc" }

        it "opens an MR without committing" do
          expect(publish).to eq([:published, nil])

          expect(a_request(:post, "#{project_api}/repository/commits")).not_to have_been_made
          expect(create_mr_stub).to have_been_requested
        end
      end
    end
  end

  describe "#merge_request_open_for?(ecosystem, bump)" do
    let(:open_secupdater_merge_requests) { [] }

    let!(:find_open_stub) do
      stub_request(:get, "#{project_api}/merge_requests")
        .with(query: { state: "opened", labels: "secupdater", target_branch: "main", per_page: "100" }, headers: headers)
        .to_return(status: 200, body: open_secupdater_merge_requests.to_json)
    end

    context "with an open MR for the update's branch, labelled or not" do
      let(:existing_merge_requests) { [{ iid: 3, state: "closed", labels: ["secupdater"] }, { iid: 7, state: "opened", labels: [] }] }

      it "is true" do
        expect(gitlab.merge_request_open_for?(ecosystem, bump)).to be(true)
        expect(find_mr_stub).to have_been_requested
      end
    end

    context "with an open secupdater MR for an older version of the dependency, which finish will close as superseded" do
      let(:open_secupdater_merge_requests) { [{ iid: 4, source_branch: "security/css_parser-1.0.5" }] }

      it "is true" do
        expect(gitlab.merge_request_open_for?(ecosystem, bump)).to be(true)
      end
    end

    context "with open secupdater MRs only for other dependencies" do
      let(:open_secupdater_merge_requests) do
        [{ iid: 4, source_branch: "security/net-ssh-7.3.8" }, { iid: 5, source_branch: "security/css_parser-extra-1.1.0" }]
      end

      it "is false" do
        expect(gitlab.merge_request_open_for?(ecosystem, bump)).to be(false)
      end
    end

    context "with open secupdater MRs only for another ecosystem's dependency of the same name" do
      let(:open_secupdater_merge_requests) { [{ iid: 4, source_branch: "security/yarn/css_parser-1.0.5" }] }

      it "is false" do
        expect(gitlab.merge_request_open_for?(ecosystem, bump)).to be(false)
      end
    end

    context "for another ecosystem, with open MRs only for a gem of the same name" do
      let(:open_secupdater_merge_requests) { [{ iid: 4, source_branch: "security/css_parser-1.0.5" }] }

      before do
        stub_request(:get, "#{project_api}/merge_requests")
          .with(query: { source_branch: "security/yarn/css_parser-1.1.0", target_branch: "main" }, headers: headers)
          .to_return(status: 200, body: [].to_json)
      end

      it "is false, looking for the update's branch in that ecosystem" do
        expect(gitlab.merge_request_open_for?(yarn, bump)).to be(false)
        expect(find_mr_stub).not_to have_been_requested
      end
    end

    context "with only closed or merged MRs for the update's branch" do
      let(:existing_merge_requests) { [{ iid: 3, state: "closed", labels: ["secupdater"] }, { iid: 4, state: "merged", labels: [] }] }

      it "is false" do
        expect(gitlab.merge_request_open_for?(ecosystem, bump)).to be(false)
      end
    end
  end

  describe "#open_merge_request_count" do
    before do
      stub_request(:get, "#{project_api}/merge_requests")
        .with(query: { state: "opened", labels: "secupdater", target_branch: "main", per_page: "100" }, headers: headers)
        .to_return(status: 200, body: [{ iid: 4, source_branch: "security/net-ssh-7.3.8" }, { iid: 5, source_branch: "secupdater/ruby-3.4.2" }].to_json)
    end

    it "counts the open secupdater MRs, whatever their branch" do
      expect(gitlab.open_merge_request_count).to eq(2)
    end
  end

  describe "#finish(ecosystem, vulnerable_names)" do
    let(:open_secupdater_merge_requests) { [] }

    let!(:find_open_stub) do
      stub_request(:get, "#{project_api}/merge_requests")
        .with(query: { state: "opened", labels: "secupdater", target_branch: "main", per_page: "100" }, headers: headers)
        .to_return(status: 200, body: open_secupdater_merge_requests.to_json)
    end

    let!(:note_stub) { stub_request(:post, %r{\A#{project_api}/merge_requests/\d+/notes\z}).to_return(status: 201, body: "{}") }
    let!(:close_stub) do
      stub_request(:put, %r{\A#{project_api}/merge_requests/\d+\z})
        .with(body: { state_event: "close" })
        .to_return(status: 200, body: "{}")
    end

    context "an older MR for a dependency this run opened a new MR for" do
      let(:open_secupdater_merge_requests) do
        [
          { iid: 5, source_branch: "security/css_parser-1.0.5" },
          { iid: 9, source_branch: "security/css_parser-1.1.0" }
        ]
      end

      before { publish }

      it "closes it, saying which MR superseded it" do
        expect(gitlab.finish(ecosystem, ["css_parser"])).to eq(["closed !5 (security/css_parser-1.0.5): Superseded by !9."])

        expect(a_request(:post, "#{project_api}/merge_requests/5/notes").with(body: { body: "Superseded by !9." })).to have_been_made
        expect(a_request(:put, "#{project_api}/merge_requests/5")).to have_been_made
        expect(a_request(:put, //)).to have_been_made.once
      end
    end

    context "an MR for a dependency whose advisories this run's MR for another dependency also fixes" do
      let(:advisories) do
        [
          Secupdater::SecurityAdvisory.new("css_parser", "cve/2024-0001", [">= 1.1.0"]),
          Secupdater::SecurityAdvisory.new("addressable", "ghsa/abcd-efgh", [">= 2.9.0"])
        ]
      end
      let(:open_secupdater_merge_requests) do
        [
          { iid: 4, source_branch: "security/addressable-2.9.0" },
          { iid: 9, source_branch: "security/css_parser-1.1.0" }
        ]
      end

      before do
        stub_request(:post, "#{project_api}/merge_requests").to_return(status: 201, body: { iid: 9 }.to_json)
        publish
      end

      it "closes it, saying which MR superseded it" do
        expect(gitlab.finish(ecosystem, ["addressable", "css_parser"])).to eq(["closed !4 (security/addressable-2.9.0): Superseded by !9."])

        expect(a_request(:put, //)).to have_been_made.once
      end
    end

    context "an MR for a dependency that no longer has advisories" do
      let(:open_secupdater_merge_requests) { [{ iid: 4, source_branch: "security/net-ssh-7.3.8" }] }

      it "closes it, saying it's no longer needed" do
        expect(gitlab.finish(ecosystem, ["css_parser"])).to eq(
          ["closed !4 (security/net-ssh-7.3.8): net-ssh no longer has any security advisories on main, so this is no longer needed."]
        )

        expect(a_request(:put, "#{project_api}/merge_requests/4")).to have_been_made
        expect(a_request(:put, //)).to have_been_made.once
      end
    end

    context "an MR for a dependency that still has advisories, but that this run didn't publish" do
      let(:open_secupdater_merge_requests) { [{ iid: 4, source_branch: "security/net-ssh-7.3.8" }] }

      it "leaves it alone" do
        expect(gitlab.finish(ecosystem, ["net-ssh"])).to eq([])

        expect(a_request(:put, //)).not_to have_been_made
        expect(a_request(:post, //)).not_to have_been_made
      end
    end

    context "MRs for another ecosystem's dependencies" do
      let(:open_secupdater_merge_requests) do
        [{ iid: 4, source_branch: "security/yarn/lodash-4.17.21" }, { iid: 5, source_branch: "security/yarn/@babel/core-7.23.2" }]
      end

      it "leaves them alone, though they have no advisories in this run" do
        expect(gitlab.finish(ecosystem, ["css_parser"])).to eq([])

        expect(a_request(:put, //)).not_to have_been_made
        expect(a_request(:post, //)).not_to have_been_made
      end
    end

    context "for another ecosystem" do
      let(:open_secupdater_merge_requests) do
        [{ iid: 4, source_branch: "security/net-ssh-7.3.8" }, { iid: 5, source_branch: "security/yarn/@babel/core-7.23.2" }]
      end

      it "closes only that ecosystem's MRs" do
        expect(gitlab.finish(yarn, ["lodash"])).to eq(
          ["closed !5 (security/yarn/@babel/core-7.23.2): @babel/core no longer has any security advisories on main, so this is no longer needed."]
        )

        expect(a_request(:put, "#{project_api}/merge_requests/5")).to have_been_made
        expect(a_request(:put, //)).to have_been_made.once
      end
    end

    context "the MR this run opened or kept" do
      let(:open_secupdater_merge_requests) { [{ iid: 9, source_branch: "security/css_parser-1.1.0" }] }

      before { publish }

      it "leaves it alone" do
        expect(gitlab.finish(ecosystem, ["css_parser"])).to eq([])

        expect(a_request(:put, //)).not_to have_been_made
      end
    end
  end
end
