# frozen_string_literal: true

require 'myway_config'

module RobotLab
  # Modern configuration class using MywayConfig for RobotLab.
  #
  # Provides:
  # - Nested configuration with a dedicated `ruby_llm:` section
  # - Environment-specific settings (development, test, production)
  # - XDG config file loading (~/.config/robot_lab/robot_lab.yml — the filename
  #   repeats the `config_name`; `config.yml` is never read)
  # - Environment variable overrides (ROBOT_LAB_*)
  # - Automatic RubyLLM configuration application
  #
  # @example Access configuration values
  #   RobotLab.config.ruby_llm.model            #=> "claude-sonnet-4-6"
  #   RobotLab.config.ruby_llm.request_timeout  #=> 120
  #   RobotLab.config.development?              #=> true
  #
  # @example Override via environment variables
  #   # ROBOT_LAB_RUBY_LLM__MODEL=gpt-4
  #   # ROBOT_LAB_RUBY_LLM__ANTHROPIC_API_KEY=sk-ant-...
  #
  # @example User config file (~/.config/robot_lab/robot_lab.yml)
  #   # Flat keys, or a section named for the current environment. A `defaults:`
  #   # wrapper is IGNORED here — it applies only to the gem's bundled
  #   # defaults.yml. This file is NOT run through ERB, so keep secrets in
  #   # environment variables or in ./config/robot_lab.yml (which is).
  #   ruby_llm:
  #     model: claude-sonnet-4-6
  #     request_timeout: 120
  #
  class Config < MywayConfig::Base
    config_name :robot_lab
    env_prefix :robot_lab
    defaults_path File.expand_path('config/defaults.yml', __dir__)
    auto_configure!

    # @!attribute [rw] logger
    #   @return [Logger] the logger instance (runtime-only, not from config file)
    attr_writer :logger

    # Returns the logger instance.
    #
    # @return [Logger] the configured logger or default
    def logger
      @logger ||= default_logger
    end

    # Apply RubyLLM configuration after loading.
    #
    # This method should be called after initialization to configure
    # the RubyLLM gem with the values from the ruby_llm section,
    # and to set up the template library.
    #
    # @return [void]
    def after_load
      apply_ruby_llm_config!
      apply_prompt_manager!
    end

    # Apply all RubyLLM settings from the ruby_llm configuration section.
    #
    # @return [void]
    def apply_ruby_llm_config!
      return unless ruby_llm

      RubyLLM.configure do |c|
        apply_provider_api_keys(c)
        apply_provider_endpoints(c)
        apply_openai_options(c)
        apply_default_models(c)
        apply_connection_settings(c)
        apply_logging_options(c)
      end
    end

    private

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here (RuboCop allows it).
    # :reek:TooManyStatements -- one set_if_present line per supported provider credential; a loop would obscure the env-var mapping.
    def apply_provider_api_keys(c)
      # Fall back to standard provider env vars when not set in config.
      # This lets users set ANTHROPIC_API_KEY (etc.) directly without
      # needing the ROBOT_LAB_RUBY_LLM__ANTHROPIC_API_KEY prefix.
      set_if_present(c, :anthropic_api_key, :anthropic_api_key, 'ANTHROPIC_API_KEY')
      set_if_present(c, :openai_api_key, :openai_api_key, 'OPENAI_API_KEY')
      set_if_present(c, :gemini_api_key, :gemini_api_key, 'GEMINI_API_KEY')
      set_if_present(c, :deepseek_api_key, :deepseek_api_key, 'DEEPSEEK_API_KEY')
      set_if_present(c, :mistral_api_key, :mistral_api_key, 'MISTRAL_API_KEY')
      set_if_present(c, :perplexity_api_key, :perplexity_api_key, 'PERPLEXITY_API_KEY')
      set_if_present(c, :openrouter_api_key, :openrouter_api_key, 'OPENROUTER_API_KEY')
      set_if_present(c, :gpustack_api_key, :gpustack_api_key, 'GPUSTACK_API_KEY')
      set_if_present(c, :xai_api_key, :xai_api_key, 'XAI_API_KEY')

      # AWS Bedrock
      set_if_present(c, :bedrock_api_key, :bedrock_api_key, 'AWS_ACCESS_KEY_ID')
      set_if_present(c, :bedrock_secret_key, :bedrock_secret_key, 'AWS_SECRET_ACCESS_KEY')
      set_if_present(c, :bedrock_region, :bedrock_region, 'AWS_REGION')
      set_if_present(c, :bedrock_session_token, :bedrock_session_token, 'AWS_SESSION_TOKEN')

      # Google Vertex AI
      set_if_present(c, :vertexai_project_id, :vertexai_project_id, 'GOOGLE_CLOUD_PROJECT')
      set_if_present(c, :vertexai_location, :vertexai_location, 'GOOGLE_CLOUD_LOCATION')

      apply_claude_code_home(c)
    end

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def apply_provider_endpoints(c)
      c.openai_api_base = ruby_llm.openai_api_base if ruby_llm.openai_api_base
      c.gemini_api_base = ruby_llm.gemini_api_base if ruby_llm.gemini_api_base
      c.ollama_api_base = ruby_llm.ollama_api_base if ruby_llm.ollama_api_base
      c.gpustack_api_base = ruby_llm.gpustack_api_base if ruby_llm.gpustack_api_base
      c.xai_api_base = ruby_llm.xai_api_base if ruby_llm.xai_api_base
    end

    # RubyLLM's own claude_code provider (ruby_llm 2.3+) runs Claude Code on the
    # current user's login and only accepts that user's home directory. Older
    # ruby_llm versions have no such option. A value the app set is kept.
    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    # :reek:ManualDispatch -- the option exists only in ruby_llm 2.3 and later.
    def apply_claude_code_home(c)
      c.claude_code_home ||= Dir.home if c.respond_to?(:claude_code_home)
    end

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def apply_openai_options(c)
      c.openai_organization_id = ruby_llm.openai_organization_id if ruby_llm.openai_organization_id
      c.openai_project_id = ruby_llm.openai_project_id if ruby_llm.openai_project_id
      c.openai_use_system_role = ruby_llm.openai_use_system_role unless ruby_llm.openai_use_system_role.nil?
    end

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def apply_default_models(c)
      c.default_model = ruby_llm.default_model if ruby_llm.default_model
      c.default_embedding_model = ruby_llm.default_embedding_model if ruby_llm.default_embedding_model
      c.default_image_model = ruby_llm.default_image_model if ruby_llm.default_image_model
      c.default_moderation_model = ruby_llm.default_moderation_model if ruby_llm.default_moderation_model
    end

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def apply_connection_settings(c)
      c.request_timeout = ruby_llm.request_timeout if ruby_llm.request_timeout
      c.max_retries = ruby_llm.max_retries if ruby_llm.max_retries
      c.retry_interval = ruby_llm.retry_interval if ruby_llm.retry_interval
      c.retry_backoff_factor = ruby_llm.retry_backoff_factor if ruby_llm.retry_backoff_factor
      c.retry_interval_randomness = ruby_llm.retry_interval_randomness if ruby_llm.retry_interval_randomness
      c.http_proxy = ruby_llm.http_proxy if ruby_llm.http_proxy
    end

    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def apply_logging_options(c)
      c.log_file = ruby_llm.log_file if ruby_llm.log_file
      c.log_level = ruby_llm.log_level if ruby_llm.log_level
      c.log_stream_debug = ruby_llm.log_stream_debug unless ruby_llm.log_stream_debug.nil?
    end

    def apply_prompt_manager!
      path = resolved_template_path
      return unless path

      PM.configure do |c|
        c.prompts_dir = path
      end
    end

    # Set a RubyLLM config attribute from config value or standard env var.
    # Only sets when a non-nil value is found, to avoid overwriting defaults.
    # :reek:UncommunicativeParameterName -- `c` is the RubyLLM config being configured; conventional here.
    def set_if_present(c, setter, config_key, env_var)
      value = ruby_llm.public_send(config_key) || ENV.fetch(env_var, nil)
      c.public_send(:"#{setter}=", value) if value
    end

    def resolved_template_path
      return template_path if template_path

      if defined?(::Rails) && ::Rails.root
        ::Rails.root.join('app', 'prompts').to_s
      else
        'prompts'
      end
    end

    def default_logger
      if defined?(::Rails) && ::Rails.respond_to?(:logger)
        ::Rails.logger
      else
        require 'logger'
        Logger.new($stdout, level: Logger::INFO)
      end
    end
  end
end
