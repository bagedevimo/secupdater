module Secupdater
  module YarnSupport
    # npm package names, optionally scoped. These end up in `yarn up` arguments and git branch names,
    # so the first character can't be `-` (an option), `.` or `_`, and `..` (invalid in git refs) is out.
    # Uppercase is allowed because legacy packages like JSONStream still use it.
    NAME_PATTERN = %r{\A(?!.*\.\.)(?=.{1,214}\z)(?:@[A-Za-z0-9][A-Za-z0-9._-]*/)?[A-Za-z0-9][A-Za-z0-9._-]*\z}

    def self.check_name!(name)
      raise Secupdater::Error, "invalid npm package name #{name.inspect}" unless name.is_a?(String) && NAME_PATTERN.match?(name)

      name
    end
  end
end
