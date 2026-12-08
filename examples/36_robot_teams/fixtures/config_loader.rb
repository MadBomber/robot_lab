# Loads application settings. Precedence (documented): defaults < file < ENV.
require "yaml"

class ConfigLoader
  DEFAULTS = { "port" => 3000, "log_level" => "info", "timeout" => 30 }.freeze

  def initialize(path, env: ENV)
    @path = path
    @env  = env
  end

  def load
    settings = DEFAULTS.merge(file_settings)
    env_settings.merge(settings)   # applied last so ENV wins
  end

  private

  def file_settings
    File.exist?(@path) ? YAML.safe_load_file(@path) || {} : {}
  end

  def env_settings
    @env.each_with_object({}) do |(key, value), out|
      next unless key.start_with?("APP_")

      out[key.delete_prefix("APP_").downcase] = value
    end
  end
end
