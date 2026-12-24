# frozen_string_literal: true

require "test_helper"

class RobotLab::ConfigTest < Minitest::Test
  def setup
    # Clear any cached config
    RobotLab.instance_variable_set(:@config, nil)
  end

  def teardown
    # Clean up environment variables
    ENV.delete("ROBOT_LAB_DEFAULT_MODEL")
    ENV.delete("ROBOT_LAB_MAX_ITERATIONS")
    ENV.delete("ROBOT_LAB_STREAMING_ENABLED")
    ENV.delete("ROBOT_LAB_RUBY_LLM__REQUEST_TIMEOUT")

    # Reset config
    RobotLab.instance_variable_set(:@config, nil)
  end

  # New config accessor tests
  def test_config_returns_config_instance
    assert_instance_of RobotLab::Config, RobotLab.config
  end

  def test_config_is_singleton
    config1 = RobotLab.config
    config2 = RobotLab.config
    assert_same config1, config2
  end

  # Default values from defaults.yml
  def test_default_provider_from_config
    assert_nil RobotLab.config.ruby_llm.provider, "no provider by default; RubyLLM infers it from the model"
  end

  def test_default_model_from_config
    assert_equal "claude-sonnet-4-6", RobotLab.config.ruby_llm.model
  end

  def test_default_max_iterations_from_config
    assert_equal 10, RobotLab.config.max_iterations
  end

  def test_default_max_tool_iterations_from_config
    assert_equal 10, RobotLab.config.max_tool_iterations
  end

  def test_default_streaming_enabled_from_config
    # NOTE: In test environment this may be false per defaults.yml
    # This tests that the value is a boolean
    assert [true, false].include?(RobotLab.config.streaming_enabled)
  end

  def test_default_mcp_from_config
    assert_equal :none, RobotLab.config.mcp
  end

  def test_default_tools_from_config
    assert_equal :none, RobotLab.config.tools
  end

  # Nested ruby_llm configuration
  def test_ruby_llm_section_exists
    refute_nil RobotLab.config.ruby_llm
  end

  def test_ruby_llm_request_timeout_default
    assert_equal 120, RobotLab.config.ruby_llm.request_timeout
  end

  def test_ruby_llm_max_retries_default
    assert_equal 3, RobotLab.config.ruby_llm.max_retries
  end

  def test_ruby_llm_log_level_default
    # Default is :info but test environment might override to :warn
    assert_includes %i[info debug warn error], RobotLab.config.ruby_llm.log_level
  end

  # Environment predicates
  def test_environment_predicates_exist
    assert_respond_to RobotLab.config, :development?
    assert_respond_to RobotLab.config, :test?
    assert_respond_to RobotLab.config, :production?
  end

  def test_environment_method
    assert_respond_to RobotLab.config, :environment
    assert_includes %w[development test production], RobotLab.config.environment
  end

  # Reload functionality
  def test_reload_config_creates_new_instance
    config1 = RobotLab.config
    config2 = RobotLab.reload_config!

    refute_same config1, config2
  end

  # Logger attribute
  def test_logger_attribute_exists
    assert_respond_to RobotLab.config, :logger
    assert_respond_to RobotLab.config, :logger=
  end

  def test_logger_can_be_set
    custom_logger = Logger.new($stderr)
    RobotLab.config.logger = custom_logger
    assert_equal custom_logger, RobotLab.config.logger
  end

  # after_load hook
  def test_after_load_is_called
    # Just verify the method exists and can be called
    config = RobotLab::Config.new
    assert_respond_to config, :after_load
    # Should not raise
    config.after_load
  end

  # apply_ruby_llm_config! tests
  def test_apply_ruby_llm_config_method_exists
    config = RobotLab::Config.new
    assert_respond_to config, :apply_ruby_llm_config!
  end

  def test_logger_default_is_a_logger
    # Create a fresh config with no logger set to test the default_logger path
    config = RobotLab::Config.new
    config.instance_variable_set(:@logger, nil)
    logger = config.logger
    assert_respond_to logger, :info
    assert_respond_to logger, :error
  end

  def test_reload_config_returns_config
    result = RobotLab.reload_config!
    assert_instance_of RobotLab::Config, result
  ensure
    # Reset so other tests aren't affected
    RobotLab.instance_variable_set(:@config, nil)
  end

  def test_configure_method_yields_config
    yielded = nil
    RobotLab.configure { |c| yielded = c }
    assert_equal RobotLab.config, yielded
  end

  def test_resolved_template_path_with_rails_root
    # config.rb lines 166-167: Rails.root branch of resolved_template_path
    skip "Rails not defined in test env" if defined?(Rails)

    fake_root = Pathname.new("/fake/rails/root")
    fake_rails = Module.new do
      define_singleton_method(:root) { fake_root }
    end

    original_env = ENV.delete("ROBOT_LAB_TEMPLATE_PATH")
    Object.const_set(:Rails, fake_rails)
    # Build a fresh config with no template_path env var set
    config = RobotLab::Config.new
    path = config.send(:resolved_template_path)
    assert_equal "/fake/rails/root/app/prompts", path
  ensure
    ENV["ROBOT_LAB_TEMPLATE_PATH"] = original_env if original_env
    Object.send(:remove_const, :Rails) if defined?(Rails) rescue nil
  end

  def test_resolved_template_path_without_rails
    # config.rb line 169: else branch returns 'prompts'
    skip "Rails is defined, cannot test else branch" if defined?(Rails)
    original_env = ENV.delete("ROBOT_LAB_TEMPLATE_PATH")
    config = RobotLab::Config.new
    path = config.send(:resolved_template_path)
    assert_equal "prompts", path
  ensure
    ENV["ROBOT_LAB_TEMPLATE_PATH"] = original_env if original_env
  end

  def test_default_logger_uses_rails_logger_when_available
    # config.rb line 176: Rails.respond_to?(:logger) branch
    skip "Rails not defined in test env" if defined?(Rails)

    fake_logger = Logger.new($stderr)
    fake_rails = Module.new do
      define_singleton_method(:logger) { fake_logger }
      define_singleton_method(:respond_to?) { |m, *| m == :logger ? true : super }
    end

    Object.const_set(:Rails, fake_rails)
    config = RobotLab::Config.new
    config.instance_variable_set(:@logger, nil)
    result = config.logger
    assert_equal fake_logger, result
  ensure
    Object.send(:remove_const, :Rails) if defined?(Rails) rescue nil
  end

  # test_helper points ROBOT_LAB_TEMPLATE_PATH at examples/prompts.
  def test_render_template_returns_rendered_body
    rendered = RobotLab.render_template(:helper)
    assert_kind_of String, rendered
    assert_includes rendered, "helpful assistant"
  end

  def test_render_template_substitutes_parameters
    assert_includes RobotLab.render_template(:configurable, task_type: "summarization"), "summarization"
  end

  def test_render_template_uses_parameter_defaults
    assert_includes RobotLab.render_template(:configurable), "general"
  end

  # ruby_llm 2.3+ has its own claude_code provider, which needs the user's home.
  ClaudeCodeSettings = Struct.new(:claude_code_home)

  def test_claude_code_home_defaults_to_the_users_home
    settings = ClaudeCodeSettings.new
    RobotLab.config.send(:apply_claude_code_home, settings)
    assert_equal Dir.home, settings.claude_code_home
  end

  def test_claude_code_home_set_by_the_app_is_kept
    settings = ClaudeCodeSettings.new("/home/app")
    RobotLab.config.send(:apply_claude_code_home, settings)
    assert_equal "/home/app", settings.claude_code_home
  end

  def test_claude_code_home_is_skipped_on_older_ruby_llm
    assert_nil RobotLab.config.send(:apply_claude_code_home, Object.new)
  end
end
