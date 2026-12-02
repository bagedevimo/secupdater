module Secupdater
  module YarnSupport
    # A strict semver version, ordered by node-semver precedence. Build metadata is ignored for ordering.
    class Version
      include Comparable

      NUMERIC = /0|[1-9]\d*/
      PRERELEASE_ID = /#{NUMERIC}|\d*[A-Za-z-][0-9A-Za-z-]*/
      PRERELEASE = /#{PRERELEASE_ID}(?:\.#{PRERELEASE_ID})*/
      BUILD = /[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*/
      PATTERN = /\A(#{NUMERIC})\.(#{NUMERIC})\.(#{NUMERIC})(?:-(#{PRERELEASE}))?(?:\+#{BUILD})?\z/

      attr_reader :major, :minor, :patch, :prerelease

      def self.parse(string)
        match = PATTERN.match(string) if string.is_a?(String)
        raise Secupdater::Error, "invalid version #{string.inspect}" unless match

        new(match[1].to_i, match[2].to_i, match[3].to_i, match[4], string:)
      end

      # prerelease is the dotted string after the `-`, or nil
      def initialize(major, minor, patch, prerelease = nil, string: nil)
        @major = major
        @minor = minor
        @patch = patch
        @prerelease = prerelease.to_s.split(".").map { it.match?(/\A\d+\z/) ? it.to_i : it }.freeze
        @string = string || [[major, minor, patch].join("."), prerelease].compact.join("-")
      end

      def <=>(other)
        return unless other.is_a?(Version)

        ([major, minor, patch] <=> [other.major, other.minor, other.patch]).nonzero? ||
          compare_prerelease(prerelease, other.prerelease)
      end

      def to_s = @string

      def inspect = "#<#{self.class.name} #{self}>"

      private

      # A release sorts after its prereleases, and numeric identifiers sort before alphanumeric ones
      def compare_prerelease(a, b)
        return 0 if a == b
        return 1 if a.empty?
        return -1 if b.empty?

        a.zip(b).each do |x, y|
          return 1 if y.nil?

          order = case [x, y]
                  in [Integer, String] then -1
                  in [String, Integer] then 1
                  else x <=> y
                  end
          return order unless order.zero?
        end

        a.size <=> b.size
      end
    end
  end
end
