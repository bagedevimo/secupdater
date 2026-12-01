module Secupdater
  class Runner
    def initialize(ecosystem:, log_level: :warn, publisher: nil, max_open_mrs: nil, executor: Executor::Local.new)
      @ecosystem = Secupdater::Ecosystem.resolve(ecosystem, executor:)
      @logger = Secupdater.build_logger(log_level: log_level)
      @publisher = publisher
      @max_open_mrs = max_open_mrs
    end

    def call(advisories_path)
      raise Secupdater::Error, "Cannot open #{advisories_path}" unless File.file?(advisories_path)

      advisories = File.open(advisories_path) { @ecosystem.parse_advisories(it) }
      Update.new(@logger, @ecosystem, publisher: @publisher, max_open_mrs: @max_open_mrs).call(advisories)
    end
  end
end
