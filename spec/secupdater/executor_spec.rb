require "secupdater"
require "tmpdir"

RSpec.describe Secupdater::Executor do
  let(:status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

  describe ".resolve(name, env, runtimes:)" do
    it "returns a Local executor for 'local'" do
      expect(described_class.resolve("local", {}, runtimes: [:ruby])).to be_a(Secupdater::Executor::Local)
    end

    it "returns a Docker executor for 'docker', with the Ruby container from SECUPDATER_RUBY_CONTAINER" do
      expect(described_class.resolve("docker", { "SECUPDATER_RUBY_CONTAINER" => "sidecar" }, runtimes: [:ruby]))
        .to be_a(Secupdater::Executor::Docker).and(have_attributes(containers: { ruby: "sidecar" }))
    end

    it "returns a Docker executor with the Node container from SECUPDATER_NODE_CONTAINER, for ecosystems that run Node" do
      expect(described_class.resolve("docker", { "SECUPDATER_NODE_CONTAINER" => "node-sidecar" }, runtimes: [:node]))
        .to have_attributes(containers: { node: "node-sidecar" })
    end

    it "raises Secupdater::Error naming the variable for 'docker' without a container, or an empty one from CI" do
      [{}, { "SECUPDATER_RUBY_CONTAINER" => "" }].each do |env|
        expect { described_class.resolve("docker", env, runtimes: [:ruby]) }.to raise_error(Secupdater::Error, /SECUPDATER_RUBY_CONTAINER/)
      end
    end

    it "only needs the containers for the runtimes the ecosystem runs, naming the missing ones" do
      expect { described_class.resolve("docker", { "SECUPDATER_NODE_CONTAINER" => "node-sidecar" }, runtimes: [:ruby]) }
        .to raise_error(Secupdater::Error) do
          expect(it.message).to include("SECUPDATER_RUBY_CONTAINER")
          expect(it.message).not_to include("SECUPDATER_NODE_CONTAINER")
        end
      expect { described_class.resolve("docker", { "SECUPDATER_RUBY_CONTAINER" => "sidecar" }, runtimes: [:node]) }
        .to raise_error(Secupdater::Error) do
          expect(it.message).to include("SECUPDATER_NODE_CONTAINER")
          expect(it.message).not_to include("SECUPDATER_RUBY_CONTAINER")
        end
    end

    it "raises Secupdater::Error for anything else" do
      expect { described_class.resolve("podman", {}, runtimes: [:ruby]) }.to raise_error(Secupdater::Error, "Unknown executor: podman")
    end
  end

  describe Secupdater::Executor::Local do
    subject(:executor) { described_class.new }

    let(:original_env) { {} }

    before do
      allow(Bundler).to receive(:original_env).and_return(original_env)
      allow(Open3).to receive(:capture2e).and_return(["output", status])
    end

    it "runs the command in-process without a shell, unsetting the GitLab token, and returns its output and status" do
      expect(executor.run(:ruby, "bundle", "lock", env: { "BUNDLE_FROZEN" => "false" })).to eq(["output", status])

      expect(Open3).to have_received(:capture2e).with(
        hash_including("BUNDLE_FROZEN" => "false", "SECUPDATER_GITLAB_TOKEN" => nil), "bundle", "lock"
      )
    end

    context "secupdater itself running under bundle exec for another bundle" do
      let(:original_env) do
        {
          "GEM_HOME" => "/usr/local/bundle",
          "BUNDLE_GEMFILE" => "/elsewhere/Gemfile",
          "BUNDLE_LOCKFILE" => "/elsewhere/Gemfile.lock",
          "RUBYOPT" => "-W0 -rbundler/setup"
        }
      end

      it "restores Bundler's settings from before bundle exec, under the command's own env" do
        executor.run(:ruby, "bundle", "lock", env: { "BUNDLE_GEMFILE" => "/repo/Gemfile" })

        expect(Open3).to have_received(:capture2e).with(
          {
            "BUNDLE_BIN_PATH" => nil,
            "BUNDLE_GEMFILE" => "/repo/Gemfile",
            "BUNDLE_LOCKFILE" => "/elsewhere/Gemfile.lock",
            "BUNDLER_SETUP" => nil,
            "BUNDLER_VERSION" => nil,
            "GEM_HOME" => "/usr/local/bundle",
            "GEM_PATH" => nil,
            "RB_USER_INSTALL" => nil,
            "RUBYLIB" => nil,
            "RUBYOPT" => "-W0",
            "SECUPDATER_GITLAB_TOKEN" => nil
          },
          "bundle", "lock"
        )
      end
    end

    it "can't be given the GitLab token back" do
      executor.run(:ruby, "bundle", env: { "SECUPDATER_GITLAB_TOKEN" => "token" })

      expect(Open3).to have_received(:capture2e).with(hash_including("SECUPDATER_GITLAB_TOKEN" => nil), "bundle")
    end
  end

  describe Secupdater::Executor::Docker do
    subject(:executor) { described_class.new(containers: { ruby: "sidecar" }) }

    around do |example|
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) { example.run }
      end
    end

    let(:inspect_result) { ["true\n", instance_double(Process::Status, success?: true, exitstatus: 0)] }

    before do
      allow(Open3).to receive(:capture2e).with("docker", "exec", any_args).and_return(["output", status])
      allow(Open3).to receive(:capture2e).with("docker", "inspect", "-f", "{{.State.Running}}", "sidecar").and_return(inspect_result)
    end

    it "checks the container is running the first time it's used, only" do
      executor.run(:ruby, "bundle", "lock")
      executor.run(:ruby, "bundle", "lock")

      expect(Open3).to have_received(:capture2e).with("docker", "inspect", "-f", "{{.State.Running}}", "sidecar").once.ordered
      expect(Open3).to have_received(:capture2e).with("docker", "exec", any_args).twice.ordered
    end

    context "container that doesn't exist" do
      let(:inspect_result) { ["Error: No such object: sidecar\n", instance_double(Process::Status, success?: false, exitstatus: 1)] }

      it "raises Secupdater::Error naming the container and variable, without running the command" do
        expect { executor.run(:ruby, "bundle", "lock") }.to raise_error(Secupdater::Error) do
          expect(it).not_to be_a(Secupdater::UpdateCommandFailed)
          expect(it.message).to include("sidecar", "SECUPDATER_RUBY_CONTAINER", "No such object")
        end
        expect(Open3).not_to have_received(:capture2e).with("docker", "exec", any_args)
      end
    end

    context "container that has stopped" do
      let(:inspect_result) { ["false\n", instance_double(Process::Status, success?: true, exitstatus: 0)] }

      it "raises Secupdater::Error naming the container and variable" do
        expect { executor.run(:ruby, "bundle", "lock") }.to raise_error(Secupdater::Error, /sidecar.*isn't running.*SECUPDATER_RUBY_CONTAINER/)
        expect(Open3).not_to have_received(:capture2e).with("docker", "exec", any_args)
      end
    end

    it "runs the command in the runtime's container, in the same directory, with only the given env" do
      executor.run(:ruby, "bundle", "lock", "--update", "rack; touch pwned", env: { "BUNDLE_FROZEN" => "false", "BUNDLE_GEMFILE" => "/repo/Gemfile" })

      expect(Open3).to have_received(:capture2e).with(
        "docker", "exec", "-w", Dir.pwd,
        "-e", "BUNDLE_FROZEN=false", "-e", "BUNDLE_GEMFILE=/repo/Gemfile",
        "sidecar", "bundle", "lock", "--update", "rack; touch pwned"
      )
    end

    it "leaves out unset (nil) variables, as the container never had them" do
      executor.run(:ruby, "bundle", env: { "BUNDLE_LOCKFILE" => nil, "SECUPDATER_GITLAB_TOKEN" => nil })

      expect(Open3).to have_received(:capture2e).with("docker", "exec", "-w", Dir.pwd, "sidecar", "bundle")
    end

    context "command exits non-zero" do
      let(:status) { instance_double(Process::Status, success?: false, exitstatus: 16) }

      it "returns its output and status, as docker exec passes the exit code through" do
        output, result = executor.run(:ruby, "bundle", "lock")

        expect(output).to eq("output")
        expect(result.exitstatus).to eq(16)
      end
    end

    context "no container for the runtime" do
      subject(:executor) { described_class.new(containers: {}) }

      it "raises Secupdater::Error naming the variable to set, without running anything" do
        expect { executor.run(:ruby, "bundle") }.to raise_error(Secupdater::Error, /SECUPDATER_RUBY_CONTAINER/)
        expect(Open3).not_to have_received(:capture2e).with("docker", any_args)
      end
    end

    context "docker isn't installed" do
      before { allow(Open3).to receive(:capture2e).and_raise(Errno::ENOENT, "docker") }

      it "raises Secupdater::Error" do
        expect { executor.run(:ruby, "bundle") }.to raise_error(Secupdater::Error, /docker/)
      end
    end
  end
end
