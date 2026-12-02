require "secupdater"
require "stringio"

RSpec.describe Secupdater::CLI::Commands::Run do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:runner) { instance_double(Secupdater::Runner, call: { "rack" => :published }) }
  let(:env) { {} }
  let(:git_head) { ["abc123\n", instance_double(Process::Status, success?: true)] }

  def run_cli(*arguments)
    Dry::CLI.new(Secupdater::CLI::Commands).call(arguments: ["run", *arguments], out: out, err: err)
  end

  def expect_exit(status, &block)
    expect(&block).to raise_error(SystemExit) { expect(it.status).to eq(status) }
  end

  before do
    stub_const("ENV", env)
    allow(Secupdater::Runner).to receive(:new).and_return(runner)
    allow(Open3).to receive(:capture2e).with("git", "rev-parse", "--verify", "HEAD").and_return(git_head)
  end

  describe "#call" do
    context "with --ecosystem rubygems and an advisories path" do
      it "builds a Runner for rubygems at log level :warn and calls it with the advisories path" do
        run_cli("--ecosystem=rubygems", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(
          ecosystem: "rubygems", log_level: :warn, publisher: nil, max_open_mrs: 3, executor: an_instance_of(Secupdater::Executor::Local)
        )
        expect(runner).to have_received(:call).with("audit.json")
      end
    end

    context "with --executor=docker and SECUPDATER_RUBY_CONTAINER" do
      let(:env) { { "SECUPDATER_RUBY_CONTAINER" => "sidecar" } }

      it "builds the Runner to run repo code in that container" do
        run_cli("--ecosystem=rubygems", "--executor=docker", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(
          executor: an_instance_of(Secupdater::Executor::Docker).and(have_attributes(containers: { ruby: "sidecar" }))
        ))
      end
    end

    context "with --executor=docker but no SECUPDATER_RUBY_CONTAINER" do
      it "says which variable to set and exits non-zero, even with nothing to update" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "--executor=docker", "audit.json") }

        expect(err.string).to include("SECUPDATER_RUBY_CONTAINER")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "with --executor=docker and only another runtime's container" do
      let(:env) { { "SECUPDATER_NODE_CONTAINER" => "node-sidecar" } }

      it "says which variable the ecosystem needs and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "--executor=docker", "audit.json") }

        expect(err.string).to include("SECUPDATER_RUBY_CONTAINER")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "with an unknown --executor" do
      it "prints an error naming the bad option and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "--executor=podman", "audit.json") }

        expect(err.string).to include("--executor=podman")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "with --verbose" do
      it "builds the Runner with log level :info" do
        run_cli("--ecosystem=rubygems", "--verbose", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(log_level: :info))
      end
    end

    context "with --debug" do
      it "builds the Runner with log level :debug, even when --verbose is also given" do
        run_cli("--ecosystem=rubygems", "--verbose", "--debug", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(log_level: :debug))
      end
    end

    context "with --max-open-mrs" do
      it "builds the Runner with that cap" do
        run_cli("--ecosystem=rubygems", "--max-open-mrs=5", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(max_open_mrs: 5))
      end
    end

    context "with SECUPDATER_MAX_OPEN_MRS set" do
      let(:env) { { "SECUPDATER_MAX_OPEN_MRS" => "7" } }

      it "builds the Runner with that cap" do
        run_cli("--ecosystem=rubygems", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(max_open_mrs: 7))
      end

      it "prefers --max-open-mrs" do
        run_cli("--ecosystem=rubygems", "--max-open-mrs=1", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(max_open_mrs: 1))
      end
    end

    context "with a --max-open-mrs that isn't a whole number" do
      it "says so and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "--max-open-mrs=lots", "audit.json") }

        expect(err.string).to eq("--max-open-mrs (or SECUPDATER_MAX_OPEN_MRS) must be a whole number, not \"lots\"\n")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "with a negative SECUPDATER_MAX_OPEN_MRS" do
      let(:env) { { "SECUPDATER_MAX_OPEN_MRS" => "-1" } }

      it "says so and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "audit.json") }

        expect(err.string).to include("SECUPDATER_MAX_OPEN_MRS) must be a whole number, not \"-1\"")
      end
    end

    context "when updates were deferred by the cap" do
      let(:runner) { instance_double(Secupdater::Runner, call: { "rack" => :deferred, "nokogiri" => :published }) }

      it "doesn't exit non-zero" do
        expect { run_cli("--ecosystem=rubygems", "audit.json") }.not_to raise_error
      end
    end

    context "with SECUPDATER_GITLAB_TOKEN set" do
      let(:env) { { "SECUPDATER_GITLAB_TOKEN" => "token", "CI_PROJECT_ID" => "123", "CI_DEFAULT_BRANCH" => "main" } }

      it "publishes to GitLab using the CI project and default branch, starting from the checked out commit" do
        run_cli("--ecosystem=rubygems", "audit.json")

        expect(Secupdater::Runner).to have_received(:new).with(hash_including(
          publisher: an_instance_of(Secupdater::Publisher::Gitlab).and(
            have_attributes(access_token: "token", project_id: "123", target_branch: "main", start_sha: "abc123")
          )
        ))
      end

      context "with SECUPDATER_PROJECT_ID and SECUPDATER_TARGET_BRANCH too (e.g. run from a central project)" do
        let(:env) { super().merge("SECUPDATER_PROJECT_ID" => "456", "SECUPDATER_TARGET_BRANCH" => "trunk") }

        it "publishes to that project and branch instead" do
          run_cli("--ecosystem=rubygems", "audit.json")

          expect(Secupdater::Runner).to have_received(:new).with(hash_including(
            publisher: have_attributes(project_id: "456", target_branch: "trunk")
          ))
        end
      end

      context "outside a git checkout" do
        let(:git_head) { ["fatal: not a git repository\n", instance_double(Process::Status, success?: false)] }

        it "prints why and exits non-zero" do
          expect_exit(1) { run_cli("--ecosystem=rubygems", "audit.json") }

          expect(err.string).to include("Can't find the current git commit", "not a git repository")
          expect(Secupdater::Runner).not_to have_received(:new)
        end

        context "with SECUPDATER_HEAD_COMMIT set (the job removes .git, so repo code can't plant git config)" do
          let(:env) { super().merge("SECUPDATER_HEAD_COMMIT" => "def456") }

          it "bases updates on that commit, without running git" do
            run_cli("--ecosystem=rubygems", "audit.json")

            expect(Secupdater::Runner).to have_received(:new).with(hash_including(
              publisher: have_attributes(start_sha: "def456")
            ))
            expect(Open3).not_to have_received(:capture2e)
          end
        end
      end
    end

    context "with SECUPDATER_GITLAB_TOKEN set but no CI_PROJECT_ID" do
      let(:env) { { "SECUPDATER_GITLAB_TOKEN" => "token", "CI_DEFAULT_BRANCH" => "main" } }

      it "prints which variable is missing and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "audit.json") }

        expect(err.string).to eq("SECUPDATER_GITLAB_TOKEN is set but CI_PROJECT_ID isn't\n")
      end
    end

    context "with an unknown --ecosystem" do
      it "prints an error naming the bad option and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=npm", "audit.json") }

        expect(err.string).to include("--ecosystem=npm")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "without an advisories argument" do
      it "prints usage and exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems") }

        expect(err.string).to include("ADVISORIES")
        expect(Secupdater::Runner).not_to have_received(:new)
      end
    end

    context "when the advisories file doesn't exist" do
      before { allow(Secupdater::Runner).to receive(:new).and_call_original }

      it "prints 'Cannot open <path>' and exits non-zero, rather than an Errno::ENOENT backtrace" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "missing.json") }

        expect(err.string).to eq("Cannot open missing.json\n")
      end
    end

    context "when a dependency fails to update" do
      let(:runner) { instance_double(Secupdater::Runner, call: { "rack" => :failed, "nokogiri" => :published }) }

      it "exits non-zero" do
        expect_exit(1) { run_cli("--ecosystem=rubygems", "audit.json") }
      end
    end
  end
end

RSpec.describe Secupdater::CLI::Commands::Discover do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:env) { { "SECUPDATER_GITLAB_TOKEN" => "token" } }
  let(:failures) { [] }
  let(:discovery) { instance_double(Secupdater::Discovery::Gitlab, call: [], failures:) }

  def run_cli(*arguments)
    Dry::CLI.new(Secupdater::CLI::Commands).call(arguments: ["discover", *arguments], out: out, err: err)
  end

  def expect_exit(status, &block)
    expect(&block).to raise_error(SystemExit) { expect(it.status).to eq(status) }
  end

  before do
    stub_const("ENV", env)
    allow(Secupdater::Discovery::Gitlab).to receive(:new).and_return(discovery)
  end

  it "discovers the group's projects with the secupdater topic into the output directory" do
    run_cli("--group=delivereasy", "projects")

    expect(Secupdater::Discovery::Gitlab).to have_received(:new).with("token", group: "delivereasy", topic: "secupdater", logger: anything)
    expect(discovery).to have_received(:call).with("projects")
  end

  it "takes another topic" do
    run_cli("--group=delivereasy", "--topic=deps", "projects")

    expect(Secupdater::Discovery::Gitlab).to have_received(:new).with("token", hash_including(topic: "deps"))
  end

  context "when a project couldn't be checked" do
    let(:failures) { ["delivereasy/api"] }

    it "exits non-zero, after writing the rest" do
      expect_exit(1) { run_cli("--group=delivereasy", "projects") }

      expect(discovery).to have_received(:call)
    end
  end

  context "without a group" do
    it "prints usage and exits non-zero" do
      expect_exit(1) { run_cli("projects") }

      expect(err.string).to include("--group")
    end
  end

  context "without SECUPDATER_GITLAB_TOKEN" do
    let(:env) { {} }

    it "says so and exits non-zero" do
      expect_exit(1) { run_cli("--group=delivereasy", "projects") }

      expect(err.string).to eq("SECUPDATER_GITLAB_TOKEN isn't set\n")
    end
  end
end

RSpec.describe Secupdater::CLI::Commands::Dashboard do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:env) { { "SECUPDATER_GITLAB_TOKEN" => "token", "CI_PROJECT_ID" => "42" } }
  let(:failures) { [] }
  let(:dashboard) { instance_double(Secupdater::Dashboard::Gitlab, call: "https://gitlab.com/issue/1", failures:) }

  def run_cli(*arguments)
    Dry::CLI.new(Secupdater::CLI::Commands).call(arguments: ["dashboard", *arguments], out: out, err: err)
  end

  def expect_exit(status, &block)
    expect(&block).to raise_error(SystemExit) { expect(it.status).to eq(status) }
  end

  before do
    stub_const("ENV", env)
    allow(Secupdater::Dashboard::Gitlab).to receive(:new).and_return(dashboard)
  end

  it "updates the dashboard issue in the pipeline's own project, and prints its URL" do
    run_cli("projects")

    expect(Secupdater::Dashboard::Gitlab).to have_received(:new).with("token", project: "42", title: "secupdater dashboard", max_open_mrs: 3, logger: anything)
    expect(dashboard).to have_received(:call).with("projects")
    expect(out.string).to eq("https://gitlab.com/issue/1\n")
  end

  it "takes another project and title" do
    run_cli("--project=delivereasy/secupdater", "--title=Security", "projects")

    expect(Secupdater::Dashboard::Gitlab).to have_received(:new).with("token", hash_including(project: "delivereasy/secupdater", title: "Security"))
  end

  context "with SECUPDATER_MAX_OPEN_MRS" do
    let(:env) { super().merge("SECUPDATER_MAX_OPEN_MRS" => "5") }

    it "takes the cap from it, as secupdater run does" do
      run_cli("projects")

      expect(Secupdater::Dashboard::Gitlab).to have_received(:new).with("token", hash_including(max_open_mrs: 5))
    end

    it "prefers --max-open-mrs" do
      run_cli("--max-open-mrs=2", "projects")

      expect(Secupdater::Dashboard::Gitlab).to have_received(:new).with("token", hash_including(max_open_mrs: 2))
    end
  end

  context "with a --max-open-mrs that isn't a number" do
    it "says so and exits non-zero" do
      expect_exit(1) { run_cli("--max-open-mrs=lots", "projects") }

      expect(err.string).to eq("--max-open-mrs (or SECUPDATER_MAX_OPEN_MRS) must be a whole number, not \"lots\"\n")
    end
  end

  context "with a negative --max-open-mrs" do
    it "says so and exits non-zero" do
      expect_exit(1) { run_cli("--max-open-mrs=-1", "projects") }

      expect(err.string).to eq("--max-open-mrs (or SECUPDATER_MAX_OPEN_MRS) must be a whole number, not \"-1\"\n")
    end
  end

  it "allows a cap of 0" do
    run_cli("--max-open-mrs=0", "projects")

    expect(Secupdater::Dashboard::Gitlab).to have_received(:new).with("token", hash_including(max_open_mrs: 0))
  end

  context "when a project's MRs couldn't be listed" do
    let(:failures) { ["delivereasy/core"] }

    it "exits non-zero, after updating the issue" do
      expect_exit(1) { run_cli("projects") }

      expect(dashboard).to have_received(:call)
    end
  end

  context "outside GitLab CI, without --project" do
    let(:env) { { "SECUPDATER_GITLAB_TOKEN" => "token" } }

    it "says to pass one" do
      expect_exit(1) { run_cli("projects") }

      expect(err.string).to include("--project is required")
    end
  end

  context "without SECUPDATER_GITLAB_TOKEN" do
    let(:env) { { "CI_PROJECT_ID" => "42" } }

    it "says so and exits non-zero" do
      expect_exit(1) { run_cli("projects") }

      expect(err.string).to eq("SECUPDATER_GITLAB_TOKEN isn't set\n")
    end
  end
end
