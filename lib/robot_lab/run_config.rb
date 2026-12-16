# frozen_string_literal: true

module RobotLab
  # Shared configuration object for LLM, tools, callbacks, and infrastructure.
  #
  # RunConfig provides a unified way to express operational defaults that flow
  # through the configuration hierarchy:
  #
  #   RobotLab.config -> Network -> Robot -> Template front matter -> Task -> Runtime
  #
  # Only explicitly set values are stored. Merge semantics: the more-specific
  # config's non-nil values win over the less-specific config.
  #
  # @example Keyword construction
  #   config = RunConfig.new(model: "claude-sonnet-4-6", temperature: 0.7)
  #
  # @example Block DSL
  #   config = RunConfig.new do |c|
  #     c.model "claude-sonnet-4-6"
  #     c.temperature 0.7
  #   end
  #
  # @example Merge (more-specific wins)
  #   network_config = RunConfig.new(model: "claude-sonnet-4-6", temperature: 0.5)
  #   robot_config   = RunConfig.new(temperature: 0.9)
  #   effective       = network_config.merge(robot_config)
  #   effective.temperature  #=> 0.9
  #   effective.model        #=> "claude-sonnet-4-6"
  #
  # :reek:RepeatedConditional -- `if value` guards in independent field loops; each skips unset fields.
  class RunConfig
    # LLM configuration fields (applied to chat via with_* methods)
    LLM_FIELDS = %i[
      model temperature top_p top_k max_tokens
      presence_penalty frequency_penalty stop
    ].freeze

    # Tool-related fields
    TOOL_FIELDS = %i[mcp tools].freeze

    # Callback fields (Procs)
    CALLBACK_FIELDS = %i[on_tool_call on_tool_result on_content on_tool_approval on_input_request].freeze

    # Infrastructure fields
    INFRA_FIELDS = %i[bus enable_cache max_tool_rounds token_budget cost_budget ractor_pool_size
                      max_concurrent_robots doom_loop_threshold auto_compact compact_threshold compact_at_messages
                      compact_at_tokens compact_strategy compact_options max_tools tool_approval].freeze

    # All recognized fields
    FIELDS = (LLM_FIELDS + TOOL_FIELDS + CALLBACK_FIELDS + INFRA_FIELDS).freeze

    # Fields that cannot be serialized to JSON (Procs, IO objects, etc.)
    # auto_compact is excluded because it may be a Proc.
    NON_SERIALIZABLE_FIELDS = (CALLBACK_FIELDS + %i[bus auto_compact]).freeze

    # Creates a new RunConfig.
    #
    # @param kwargs [Hash] field values to set
    # @yield [self] optional block for DSL-style configuration
    def initialize(**kwargs)
      @fields = {}

      kwargs.each do |key, value|
        set(key, value)
      end

      yield self if block_given?
    end

    # Define getter/setter DSL methods for each field.
    #
    # With no arguments: returns the current value (getter).
    # With one argument: sets the value and returns self (chainable setter).
    FIELDS.each do |field|
      define_method(field) do |value = :__unset__|
        if value == :__unset__
          @fields[field]
        else
          set(field, value)
          self
        end
      end
    end

    # Returns a duplicate of the internal fields hash.
    #
    # @return [Hash] only the fields that have been explicitly set
    def to_h
      @fields.dup
    end

    # Returns a JSON-safe hash (skips Procs, IO, and other non-serializable values).
    # Callable values inside compact_options (a summarizer) are left out too.
    #
    # @return [Hash]
    def to_json_hash
      hash    = @fields.except(*NON_SERIALIZABLE_FIELDS, :compact_options)
      options = serializable_compact_options
      options.empty? ? hash : hash.merge(compact_options: options)
    end

    # Merges another RunConfig (or Hash) on top of this one.
    # The other's non-nil values win. Returns a new RunConfig.
    #
    # @param other [RunConfig, Hash] the more-specific configuration
    # @return [RunConfig] a new merged RunConfig
    def merge(other)
      other_hash = other.is_a?(RunConfig) ? other.to_h : other
      merged = @fields.merge(other_hash) { |_k, old_v, new_v| new_v.nil? ? old_v : new_v }
      self.class.new(**merged)
    end

    # Fields that ruby_llm 2.0 accepts only through with_provider_options
    # (merged into the request payload in the provider's own vocabulary).
    PROVIDER_OPTION_FIELDS = %i[top_p top_k presence_penalty frequency_penalty stop].freeze

    # Applies LLM fields to a chat object via its with_* methods.
    #
    # +provider+/+assume_model_exists+ are threaded through to +with_model+
    # specifically (RunConfig itself has no provider field -- provider lives
    # on the Robot). Without this, re-applying a RunConfig after the chat's
    # provider/model were already set via Robot#initialize (e.g. during
    # template front-matter merging) drops that context on the floor and
    # `with_model` falls back to the static model registry lookup, which
    # raises ModelNotFoundError for any local-provider model (Ollama, etc.)
    # not in RubyLLM's bundled registry.
    #
    # ruby_llm 2.0 mapping: +max_tokens+ applies via with_max_output_tokens,
    # and the sampling knobs (top_p, top_k, penalties, stop) go through
    # with_provider_options, merged with any options the chat already has.
    #
    # @param chat [Object] a RubyLLM::Chat (or similar) that responds to with_model, with_temperature, etc.
    # @param provider [String, Symbol, nil] passed through to chat.with_model's provider: kwarg
    # @param assume_model_exists [Boolean] passed through to chat.with_model's assume_model_exists: kwarg
    # :reek:BooleanParameter -- assume_model_exists is a pass-through to RubyLLM's with_model kwarg.
    # :reek:FeatureEnvy -- configuring the chat object handed in is exactly what apply_to is for.
    # :reek:TooManyStatements -- one guarded application per LLM field group.
    def apply_to(chat, provider: nil, assume_model_exists: false)
      apply_model_to(chat, provider: provider, assume_model_exists: assume_model_exists)

      temperature = @fields[:temperature]
      chat.with_temperature(temperature) if temperature && chat.respond_to?(:with_temperature)

      max_tokens = @fields[:max_tokens]
      chat.with_max_output_tokens(max_tokens) if max_tokens && chat.respond_to?(:with_max_output_tokens)

      apply_provider_options_to(chat)
    end

    # Build a RunConfig from prompt_manager front matter metadata.
    #
    # @param metadata [Object] a PM::Metadata object (responds to field names)
    # @return [RunConfig]
    def self.from_front_matter(metadata)
      fields = {}

      # LLM, tool-related and auto-compaction fields
      (LLM_FIELDS + TOOL_FIELDS + CompactionPlan::FIELDS).each do |key|
        value = metadata.respond_to?(key) ? metadata.send(key) : nil
        fields[key] = value if value
      end

      new(**fields)
    end

    # @return [Boolean] true if no fields have been set
    def empty?
      @fields.empty?
    end

    # @param field [Symbol] the field name
    # @return [Boolean] true if the field has been explicitly set
    def key?(field)
      @fields.key?(field)
    end

    # @param other [RunConfig] the other RunConfig to compare
    # @return [Boolean]
    # :reek:FeatureEnvy -- equality naturally reads the other operand.
    def ==(other)
      other.is_a?(RunConfig) && to_h == other.to_h
    end

    # @return [String]
    def inspect
      "#<#{self.class} #{@fields.inspect}>"
    end

    private

    # compact_options without its callable values (a summarizer cannot be serialized).
    def serializable_compact_options
      (@fields[:compact_options] || {}).reject { |_key, value| value.respond_to?(:call) }
    end

    # Apply the model field, threading provider/assume_model_exists through
    # only when a provider was actually given -- preserves the original
    # single-arg call (and thus compatibility with any chat-like object
    # exposing only `with_model(value)`) for the common case.
    # :reek:BooleanParameter -- pass-through to RubyLLM's with_model kwarg.
    # :reek:FeatureEnvy -- configuring the chat handed in is exactly what apply_to delegates here.
    def apply_model_to(chat, provider:, assume_model_exists:)
      model = @fields[:model]
      return unless model && chat.respond_to?(:with_model)

      if provider
        chat.with_model(model, provider: provider, assume_model_exists: assume_model_exists)
      else
        chat.with_model(model)
      end
    end

    # Merge the sampling knobs into the chat's provider options.
    # with_provider_options replaces prior options wholesale, so merge with
    # the chat's current set to keep options applied earlier.
    # :reek:FeatureEnvy -- configuring the chat handed in is exactly what apply_to delegates here.
    def apply_provider_options_to(chat)
      options = @fields.slice(*PROVIDER_OPTION_FIELDS)
      return if options.empty? || !chat.respond_to?(:with_provider_options)

      current = chat.respond_to?(:provider_options) ? chat.provider_options.to_h : {}
      chat.with_provider_options(current.merge(options))
    end

    # Validates and stores a field value. Nil removes the key.
    # Auto-compaction fields are coerced and checked by CompactionPlan.normalize.
    def set(field, value)
      field = field.to_sym
      raise ArgumentError, "Unknown RunConfig field: #{field}" unless FIELDS.include?(field)

      if value.nil?
        @fields.delete(field)
      else
        @fields[field] = CompactionPlan.normalize(field, value)
      end
    end
  end
end
