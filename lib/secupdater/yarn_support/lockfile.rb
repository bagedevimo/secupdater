require "yaml"
require_relative "version"
require_relative "package_name"

module Secupdater
  module YarnSupport
    # A Yarn Berry (2+) yarn.lock: npm packages with their locked versions, and the project's workspaces
    class Lockfile
      # { name => [version strings, ascending] } for packages from the npm registry
      attr_reader :versions
      # Workspace paths relative to the project root, "." for the root itself
      attr_reader :workspaces

      def self.parse(text)
        data = begin
          YAML.safe_load(text)
        rescue Psych::Exception => e
          raise Secupdater::Error, "yarn.lock isn't valid YAML: #{e.message}"
        end

        unless data.is_a?(Hash) && data.key?("__metadata")
          raise Secupdater::Error, "yarn.lock isn't a Yarn Berry lockfile (no __metadata; Yarn 1 isn't supported)"
        end

        new(data.except("__metadata"))
      end

      def initialize(entries)
        versions = Hash.new { |hash, name| hash[name] = [] }
        workspaces = []

        entries.each do |key, entry|
          unless entry.is_a?(Hash) && entry["resolution"].is_a?(String)
            raise Secupdater::Error, "yarn.lock entry #{key.inspect} has no resolution"
          end

          name, reference = split_locator(entry["resolution"])

          if reference.start_with?("workspace:")
            workspaces << workspace_path(reference.delete_prefix("workspace:"))
          elsif npm?(reference)
            versions[YarnSupport.check_name!(name)] << Version.parse(entry["version"])
          end
          # git, file, link, portal, exec and tarball URLs aren't from the registry, so there's no advisory to fix
        end

        @versions = versions.sort.to_h { |name, list| [name, list.uniq(&:to_s).sort.map(&:to_s)] }
        @workspaces = workspaces.uniq.sort
      end

      private

      # "@scope/name@npm:1.0.0" => ["@scope/name", "npm:1.0.0"]; the @ of a scope is at index 0
      def split_locator(locator)
        at = locator.index("@", 1)
        raise Secupdater::Error, "unrecognised yarn.lock resolution #{locator.inspect}" unless at

        [locator[0...at], locator[(at + 1)..]]
      end

      # A patch keeps the patched package's version, e.g. "patch:left-pad@npm%3A1.3.0#~/.yarn/patches/..."
      def npm?(reference)
        return true if reference.start_with?("npm:")
        return false unless reference.start_with?("patch:")

        source = reference.delete_prefix("patch:").split("#", 2).first.gsub(/%3A/i, ":")
        npm?(split_locator(source).last)
      end

      def workspace_path(path)
        unless path.match?(%r{\A[^/\x00-\x1f-][^\x00-\x1f]*\z}) && !path.split("/").include?("..")
          raise Secupdater::Error, "unexpected yarn.lock workspace path #{path.inspect}"
        end

        path
      end
    end
  end
end
