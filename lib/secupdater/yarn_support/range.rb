require_relative "version"

module Secupdater
  module YarnSupport
    # An npm version range in node-semver syntax, e.g. "<0.2.4 || >=1.0.0 <1.2.6".
    #
    # Ranges come from advisories and decide whether a locked version is vulnerable, so this errs towards
    # "yes": a range it can't read raises rather than guessing, and prereleases count as inside a range when
    # they're numerically inside it (node-semver's includePrerelease). Without that, node-semver leaves
    # 1.2.6-rc.1 out of "<1.2.6" and we'd call a vulnerable prerelease safe.
    #
    # Desugaring follows node-semver 7's classes/range.js with includePrerelease on, so bounds gain the
    # same "-0" suffixes it adds.
    class Range
      XR = /0|[1-9]\d*|[xX*]/
      PARTIAL = /v?(?<major>#{XR})(?:\.(?<minor>#{XR})(?:\.(?<patch>#{XR})(?:-(?<pre>#{Version::PRERELEASE}))?(?:\+#{Version::BUILD})?)?)?/
      COMPARATOR = /\A(?<op><=|>=|<|>|=|~>?|\^)?#{PARTIAL}\z/
      HYPHEN = /\A(\S+)\s+-\s+(\S+)\z/
      NOTHING = [[:<, Version.new(0, 0, 0, "0")]].freeze

      def initialize(string)
        raise Secupdater::Error, "invalid npm version range #{string.inspect}" unless string.is_a?(String)

        @string = string
        alternatives = string.split(/\s*\|\|\s*/, -1)
        alternatives = [""] if alternatives.empty?
        # Each set is a list of [operator, Version] that must all hold; any set matching is enough
        @sets = alternatives.map { comparator_set(it.strip) }
      end

      def include?(version)
        version = Version.parse(version) unless version.is_a?(Version)

        @sets.any? { |set| set.all? { |op, bound| version.public_send(op, bound) } }
      end

      def to_s = @string

      def inspect = "#<#{self.class.name} #{@string.inspect}>"

      private

      def comparator_set(text)
        return [] if text.empty?

        if (hyphen = HYPHEN.match(text))
          return hyphen_range(partial(hyphen[1]), partial(hyphen[2]))
        end

        # node-semver allows space between an operator and its version
        text.gsub(/(<=|>=|<|>|=|~>?|\^)\s+/, '\1').split.flat_map do |token|
          match = COMPARATOR.match(token) or invalid!
          parts = parts(match)

          case match[:op]
          when "^" then caret(*parts)
          when "~", "~>" then tilde(*parts)
          else x_range(match[:op], *parts)
          end
        end
      end

      def partial(text)
        match = /\A#{PARTIAL}\z/.match(text) or invalid!
        parts(match)
      end

      # [major, minor, patch, prerelease], with nil for wildcards and everything after a wildcard
      def parts(match)
        numbers = [match[:major], match[:minor], match[:patch]].map { it&.match?(/\A\d+\z/) ? it.to_i : nil }
        numbers = numbers.each_with_index.map { |n, i| numbers[0..i].include?(nil) ? nil : n }
        [*numbers, numbers[2] && match[:pre]]
      end

      def invalid! = raise(Secupdater::Error, "invalid npm version range #{@string.inspect}")

      def version(major, minor, patch, pre = nil) = Version.new(major, minor, patch, pre)

      # The lowest prerelease of a version, so a bound includes or excludes all its prereleases
      def lowest(major, minor, patch) = Version.new(major, minor, patch, "0")

      def caret(major, minor, patch, pre)
        return [] unless major
        return [[:>=, lowest(major, 0, 0)], [:<, lowest(major + 1, 0, 0)]] unless minor
        return [[:>=, lowest(major, minor, 0)], [:<, major.zero? ? lowest(0, minor + 1, 0) : lowest(major + 1, 0, 0)]] unless patch

        upper = if major.positive? then lowest(major + 1, 0, 0)
                elsif minor.positive? then lowest(0, minor + 1, 0)
                else lowest(0, 0, patch + 1)
                end
        [[:>=, version(major, minor, patch, pre)], [:<, upper]]
      end

      def tilde(major, minor, patch, pre)
        return [] unless major
        return [[:>=, version(major, 0, 0)], [:<, lowest(major + 1, 0, 0)]] unless minor

        [[:>=, version(major, minor, patch || 0, pre)], [:<, lowest(major, minor + 1, 0)]]
      end

      def x_range(op, major, minor, patch, pre)
        op = nil if op == "=" && !patch
        return %w[< >].include?(op) ? NOTHING : [] unless major

        if patch
          [[op.nil? || op == "=" ? :== : op.to_sym, version(major, minor, patch, pre)]]
        elsif op
          x_range_bound(op, major, minor)
        elsif minor
          [[:>=, lowest(major, minor, 0)], [:<, lowest(major, minor + 1, 0)]]
        else
          [[:>=, lowest(major, 0, 0)], [:<, lowest(major + 1, 0, 0)]]
        end
      end

      # A comparator against a partial version, e.g. ">1.2" means ">=1.3.0-0"
      def x_range_bound(op, major, minor)
        if %w[> <=].include?(op)
          if minor
            minor += 1
          else
            major += 1
          end
          op = op == ">" ? ">=" : "<"
        end

        [[op.to_sym, lowest(major, minor || 0, 0)]]
      end

      def hyphen_range(from, to)
        from_major, from_minor, from_patch, from_pre = from
        to_major, to_minor, to_patch, to_pre = to

        lower = if !from_major then nil
                elsif !from_minor then lowest(from_major, 0, 0)
                elsif !from_patch then lowest(from_major, from_minor, 0)
                elsif from_pre then version(from_major, from_minor, from_patch, from_pre)
                else lowest(from_major, from_minor, from_patch)
                end

        upper = if !to_major then nil
                elsif !to_minor then [:<, lowest(to_major + 1, 0, 0)]
                elsif !to_patch then [:<, lowest(to_major, to_minor + 1, 0)]
                elsif to_pre then [:<=, version(to_major, to_minor, to_patch, to_pre)]
                else [:<, lowest(to_major, to_minor, to_patch + 1)]
                end

        [lower && [:>=, lower], upper].compact
      end
    end
  end
end
