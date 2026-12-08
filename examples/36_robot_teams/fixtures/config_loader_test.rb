require "minitest/autorun"
require_relative "config_loader"

class ConfigLoaderTest < Minitest::Test
  def test_defaults_when_no_file
    assert_equal 3000, ConfigLoader.new("missing.yml", env: {}).load["port"]
  end

  def test_env_overrides_default
    loader = ConfigLoader.new("missing.yml", env: { "APP_PORT" => "8080" })
    assert_equal "8080", loader.load["port"]   # FAILS: got 3000
  end
end
