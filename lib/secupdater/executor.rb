require "open3"
require "bundler"

module Secupdater
  # Runs commands that execute code from the repo being updated (e.g. bundle
  # lock evaluating its Gemfile). #run(runtime, *command, env:) returns
  # [output, status] like Open3.capture2e, keeping the command's exit code. A
  # nil env value means unset.
  module Executor
    # runtimes: those the ecosystem runs commands with (see Ecosystem.runtimes)
    def self.resolve(name, env, runtimes:)
      case name
      when "local" then Local.new
      when "docker" then Docker.from_env(env, runtimes:)
      else raise Secupdater::Error, "Unknown executor: #{name}"
      end
    end

    # Runs commands here, as secupdater's own user, with the GitLab token unset.
    # That only keeps it out of their environment: as the same user they can
    # still read it from secupdater's process, hence Docker for central runs.
    class Local
      def run(runtime, *command, env: {})
        Open3.capture2e(inherited_env.merge(env, "SECUPDATER_GITLAB_TOKEN" => nil), *command)
      end

      private

      # When secupdater itself runs under `bundle exec` (e.g. an image whose
      # entrypoint is `bundle exec`), undo what that set up, so commands see
      # Bundler's settings from before it. PATH is left alone, as callers may
      # have changed it since.
      def inherited_env
        original = Bundler.original_env
        rubyopt = original["RUBYOPT"]&.gsub(%r{-r\S*bundler/setup\S*}, "")&.strip

        (Bundler::EnvironmentPreserver::BUNDLER_KEYS - %w[PATH MANPATH]).to_h { [it, original[it]] }.merge(
          "RUBYOPT" => rubyopt.nil? || rubyopt.empty? ? nil : rubyopt
        )
      end
    end

    # Runs commands in already-running sidecar containers, one per runtime, that
    # have the repo mounted at the same path as here, and neither the GitLab
    # token nor the Docker socket. They get only the env given, never ours.
    class Docker
      CONTAINER_VARIABLES = { ruby: "SECUPDATER_RUBY_CONTAINER", node: "SECUPDATER_NODE_CONTAINER" }.freeze

      attr_reader :containers

      # Each runtime's container is only checked when a command needs it, but
      # missing one the ecosystem runs is misconfigured even if there's nothing
      # to update. CI expands an undefined variable to "", so that's unset too.
      def self.from_env(env, runtimes:)
        containers = CONTAINER_VARIABLES.transform_values { env[it] }.reject { |_, name| name.to_s.empty? }
        missing = runtimes.reject { containers.key?(it) }.map { CONTAINER_VARIABLES.fetch(it) }
        if missing.any?
          raise Secupdater::Error, "--executor=docker needs #{missing.join(" and ")} set to a running container"
        end

        new(containers:)
      end

      def initialize(containers:)
        @containers = containers
        @running = Set.new
      end

      def run(runtime, *command, env: {})
        container = containers.fetch(runtime) do
          raise Secupdater::Error, "--executor=docker needs #{CONTAINER_VARIABLES.fetch(runtime)} set to a running container to run #{command.first} in"
        end

        check_running(runtime, container)

        # Always KEY=VALUE: a bare -e KEY would copy the value from our env
        env_args = env.compact.flat_map { |key, value| ["-e", "#{key}=#{value}"] }
        Open3.capture2e("docker", "exec", "-w", Dir.pwd, *env_args, container, *command)
      rescue Errno::ENOENT => e
        raise Secupdater::Error, "--executor=docker needs the docker CLI: #{e.message}"
      end

      private

      # Otherwise docker exec's own failure would look like the command's, e.g.
      # a bundler failure worth retrying at another update level
      def check_running(runtime, container)
        return if @running.include?(container)

        output, status = Open3.capture2e("docker", "inspect", "-f", "{{.State.Running}}", container)
        variable = CONTAINER_VARIABLES.fetch(runtime)
        raise Secupdater::Error, "Can't find container #{container} (#{variable} names it): #{output.strip}" unless status.success?
        raise Secupdater::Error, "Container #{container} isn't running (#{variable} names it)" unless output.strip == "true"

        @running << container
      end
    end
  end
end
