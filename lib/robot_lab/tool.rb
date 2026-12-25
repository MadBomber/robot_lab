# frozen_string_literal: true

module RobotLab
  # A tool that robots can use, built on RubyLLM::Tool.
  #
  # Provides two patterns for defining tools:
  #
  # 1. **Subclass pattern** — for reusable, robot-aware tools:
  #
  #   class GetWeather < RobotLab::Tool
  #     description "Get weather for a location"
  #     parameter :location, type: "string", description: "City name"
  #
  #     def execute(location:)
  #       WeatherService.fetch(location)
  #     end
  #   end
  #
  # 2. **Factory pattern** — for dynamic/inline tools:
  #
  #   tool = RobotLab::Tool.create(
  #     name: "get_time",
  #     description: "Get the current time"
  #   ) { |args| Time.now.to_s }
  #
  # Subclasses have access to the owning +robot+ via an accessor,
  # enabling tools that modify their robot's state (temperature,
  # system prompt, spawning, etc.).
  #
  # :reek:InstanceVariableAssumption -- @custom_name is set by Tool.create via instance_variable_set,
  #   @raise_on_error/@ractor_safe are class-level DSL ivars; every read is defined?-guarded.
  class Tool < RubyLLM::Tool
    # @!attribute [rw] robot
    #   @return [Robot, nil] the robot that owns this tool
    attr_accessor :robot

    class << self
      # When true, exceptions from #execute propagate instead of being caught.
      # Default: false (graceful error handling).
      #
      # @return [Boolean]
      attr_writer :raise_on_error

      def raise_on_error?
        defined?(@raise_on_error) ? @raise_on_error : false
      end

      # Declare that this tool class is safe to run inside a Ractor.
      #
      # Ractor-safe tools must be stateless — no captured mutable closures
      # and no non-shareable class-level state. The tool is instantiated
      # fresh inside the Ractor worker for each call.
      #
      # With no argument, acts as a getter (walks the inheritance chain).
      # With a Boolean argument, sets the value.
      #
      # @param value [Boolean, nil]
      # @return [Boolean]
      def ractor_safe(value = nil)
        if value.nil?
          if instance_variable_defined?(:@ractor_safe)
            @ractor_safe
          elsif superclass.respond_to?(:ractor_safe)
            superclass.ractor_safe
          else
            false
          end
        else
          @ractor_safe = value
        end
      end

      alias ractor_safe? ractor_safe
    end

    # Creates a new Tool instance.
    #
    # @param robot [Robot, nil] the owning robot
    def initialize(robot: nil)
      super()
      @robot = robot
    end

    # Invokes the tool, routing through the Ractor worker pool if ractor_safe.
    #
    # For Ractor-safe tools with a resolvable class name: submits to
    # RobotLab.ractor_pool and blocks for the frozen result. Anonymous
    # classes (name.nil?) fall through to the inline path.
    #
    # For non-Ractor-safe tools: runs execute directly in the calling thread.
    #
    # An exception from #execute becomes an error string for the LLM, unless
    # the class sets raise_on_error. A question asked with +ask+ is not an
    # error but a pause: it always propagates, so the chat can put it to
    # on_input_request and run the call again with the answer. A cancelled
    # call is not an error either: RubyLLM::CancelledError and its subclasses
    # (ruby_llm 2.3 and later stop a call past its +timeout+ with one) always
    # propagate, so the chat can stop the run or report the timeout.
    #
    # @param tool_call [RubyLLM::ToolCall, nil] the originating tool call (supplied by the chat)
    # @param args [Hash] the tool arguments from the LLM
    # @return [Object] the tool result or an error string
    # @raise [RubyLLM::InputRequiredError] when the tool asks a question nobody has answered yet
    # @raise [RubyLLM::CancelledError] when the call is cancelled or runs past its timeout
    # :reek:TooManyStatements -- hook-wrapped dispatch with per-error-class handling; the rescue clauses are the method.
    def call(tool_call: nil, **args)
      context = ToolCallHookContext.new(tool: self, tool_args: args, robot: @robot)
      signal  = nil

      RobotLab::Hooks.run(:tool_call, context, **tool_hook_options) do
        context.tool_result = use_ractor_pool? ? execute_ractor_tool_call(args) : super
      rescue RubyLLM::InputRequiredError => e
        # This and a cancellation are raised again below, outside the hooks,
        # so that an around hook cannot swallow them or report a failure.
        signal = e
        context.paused = true
      rescue RubyLLM::CancelledError => e
        signal = e
        context.cancelled = true
      rescue RobotLab::ToolError => e
        handle_tool_error(context, e)
      rescue StandardError => e
        handle_standard_error(context, e)
      end
      raise signal if signal

      context.tool_result
    end

    # Override name to support explicit names for dynamic tools.
    #
    # @return [String] the tool name
    def name
      defined?(@custom_name) && @custom_name ? @custom_name : super
    end

    # Factory for dynamic (inline) tools.
    #
    # @param name [String, Symbol] the tool name
    # @param description [String, nil] what the tool does
    # @param parameters [Hash, nil] JSON Schema parameter definition
    # @param robot [Robot, nil] the owning robot
    # @yield [args] block that executes the tool logic
    # @return [Tool] a new tool instance
    #
    # @example Simple factory tool
    #   tool = RobotLab::Tool.create(
    #     name: "get_time",
    #     description: "Get the current time"
    #   ) { |args| Time.now.to_s }
    #
    # @example With a parameter schema
    #   tool = RobotLab::Tool.create(
    #     name: "search",
    #     description: "Search the web",
    #     parameters: { type: "object", properties: { q: { type: "string" } }, required: ["q"] }
    #   ) { |args| WebSearch.run(args[:q]) }
    #
    # :reek:TooManyStatements -- anonymous-class factory: DSL application and instance wiring form one linear build.
    def self.create(name:, description: nil, parameters: nil, robot: nil, &handler)
      desc_text = description
      params_hash = parameters
      block = handler

      tool_class = Class.new(self) do
        description(desc_text) if desc_text

        # ruby_llm 2.0's parameters() accepts a raw JSON Schema hash, so the
        # full schema (including nested items/objects) survives verbatim.
        parameters(params_hash) if params_hash.is_a?(Hash) && params_hash[:properties]

        define_method(:execute) do |**args|
          block.call(args)
        end
      end

      instance = tool_class.new(robot: robot)
      instance.instance_variable_set(:@custom_name, name.to_s)
      instance
    end

    # Convert to JSON Schema for LLM function calling.
    # Used by RobotLab adapters for provider-specific formatting.
    #
    # @return [Hash] JSON Schema representation
    def to_json_schema
      schema = parameters_schema || { "type" => "object", "properties" => {}, "required" => [] }
      {
        name: name,
        description: description,
        parameters: deep_symbolize_keys(schema)
      }.compact
    end

    # Hash representation.
    #
    # @return [Hash]
    def to_h
      {
        name: name,
        description: description
      }.compact
    end

    # JSON representation.
    #
    # @param args [Array] arguments passed to to_json
    # @return [String]
    def to_json(*)
      to_h.to_json(*)
    end

    private

    def tool_hook_options
      hook_scope = RobotLab.current_hook_scope

      {
        registries: tool_hook_registries(hook_scope),
        per_run_hooks: hook_scope && hook_scope[:per_run_hooks]
      }
    end

    def tool_hook_registries(hook_scope)
      return hook_scope[:registries] if hook_scope

      [RobotLab.hooks, robot_hook_registry]
    end

    def robot_hook_registry
      @robot.hooks if @robot.respond_to?(:hooks)
    end

    def execute_ractor_tool_call(args)
      RobotLab.ractor_pool.submit(self.class.name, args)
    end

    def use_ractor_pool?
      self.class.ractor_safe? && !self.class.name.nil? && RobotLab.extension_loaded?(:ractor)
    end

    def handle_tool_error(context, error)
      context.tool_error = error
      raise if self.class.raise_on_error?

      suffix = RobotLab::Errors.retryable?(error) ? " (retryable)" : ""
      context.tool_result = "Error (#{name}): #{error.message}#{suffix}"
    end

    def handle_standard_error(context, error)
      context.tool_error = error
      raise if self.class.raise_on_error?

      RobotLab.config.logger.warn("Tool '#{name}' error: #{error.class}: #{error.message}")
      context.tool_result = "Error (#{name}): #{error.message}"
    end

    def deep_symbolize_keys(obj)
      case obj
      when Hash
        obj.each_with_object({}) { |(k, v), h| h[k.to_sym] = deep_symbolize_keys(v) }
      when Array
        obj.map { |v| deep_symbolize_keys(v) }
      else
        obj
      end
    end
  end
end
