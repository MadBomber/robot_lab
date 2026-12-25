# frozen_string_literal: true

require "test_helper"
require "timeout"

class RobotLab::ToolTest < Minitest::Test
  # ── Subclass pattern ──────────────────────────────────────────

  def test_subclass_inherits_from_ruby_llm_tool
    assert RobotLab::Tool < RubyLLM::Tool
  end

  def test_subclass_with_description_and_params
    klass = Class.new(RobotLab::Tool) do
      description "Adds two numbers"
      parameter :a, type: "number", description: "First number"
      parameter :b, type: "number", description: "Second number"

      def execute(a:, b:)
        a + b
      end
    end

    tool = klass.new
    assert_equal "Adds two numbers", tool.description
    props = tool.parameters_schema["properties"]
    assert props.key?("a")
    assert props.key?("b")
  end

  def test_subclass_execute
    klass = Class.new(RobotLab::Tool) do
      description "Doubles a value"
      parameter :value, type: "number", description: "Value to double"

      def execute(value:)
        value * 2
      end
    end

    tool = klass.new
    result = tool.call(**{ "value" => 10 })
    assert_equal 20, result
  end

  # ── robot: accessor ──────────────────────────────────────────

  def test_robot_accessor_in_constructor
    mock_robot = Object.new
    klass = Class.new(RobotLab::Tool) do
      description "Test tool"
      def execute(**); end
    end

    tool = klass.new(robot: mock_robot)
    assert_equal mock_robot, tool.robot
  end

  def test_robot_accessor_is_writable
    tool = Class.new(RobotLab::Tool) { def execute(**); end }.new
    mock_robot = Object.new

    tool.robot = mock_robot
    assert_equal mock_robot, tool.robot
  end

  def test_robot_accessible_in_execute
    captured_robot = nil
    klass = Class.new(RobotLab::Tool) do
      description "Captures robot"
      parameter :x, type: "string", description: "Ignored"

      define_method(:execute) do |**_args|
        captured_robot = robot
        "done"
      end
    end

    mock_robot = Object.new
    tool = klass.new(robot: mock_robot)
    tool.call(**{ "x" => "test" })

    assert_equal mock_robot, captured_robot
  end

  def test_robot_defaults_to_nil
    tool = Class.new(RobotLab::Tool) { def execute(**); end }.new
    assert_nil tool.robot
  end

  # ── Tool.create factory ──────────────────────────────────────

  def test_create_with_name_and_description
    tool = RobotLab::Tool.create(
      name: "get_time",
      description: "Get the current time"
    ) { |_args| Time.now.to_s }

    assert_equal "get_time", tool.name
    assert_equal "Get the current time", tool.description
  end

  def test_create_with_parameters
    tool = RobotLab::Tool.create(
      name: "search",
      description: "Search for items",
      parameters: {
        type: "object",
        properties: {
          query: { type: "string", description: "Search query" },
          limit: { type: "integer", description: "Max results" }
        },
        required: ["query"]
      }
    ) { |args| args }

    schema = tool.parameters_schema
    assert schema
    props = schema[:properties] || schema["properties"]
    assert props
    assert props.key?(:query) || props.key?("query")
  end

  def test_create_executes_handler_block
    tool = RobotLab::Tool.create(
      name: "adder",
      description: "Adds numbers"
    ) { |args| args[:a] + args[:b] }

    result = tool.call(**{ "a" => 2, "b" => 3 })
    assert_equal 5, result
  end

  def test_create_with_robot
    mock_robot = Object.new
    tool = RobotLab::Tool.create(
      name: "test",
      description: "Test",
      robot: mock_robot
    ) { |_args| "ok" }

    assert_equal mock_robot, tool.robot
  end

  def test_create_with_symbol_name
    tool = RobotLab::Tool.create(name: :symbol_name) { |_args| "ok" }
    assert_equal "symbol_name", tool.name
  end

  # ── MCP ──────────────────────────────────────────────────────

  def test_create_no_longer_takes_an_mcp_marker
    # MCP tools are RubyLLM::MCP::Tool instances owned by their server (see RobotLab::MCP).
    assert_raises(ArgumentError) { RobotLab::Tool.create(name: "mcp_tool", mcp: "github") { |_args| "ok" } }
    refute RobotLab::Tool.method_defined?(:mcp?)
  end

  # ── name ─────────────────────────────────────────────────────

  def test_name_from_class_on_subclass
    # RubyLLM::Tool derives name from class name
    klass = Class.new(RobotLab::Tool) { def execute(**); end }
    tool = klass.new
    # Anonymous classes have nil name, so RubyLLM falls through
    # Named classes would work: class MyTool < RobotLab::Tool => "my"
    assert tool.name.is_a?(String)
  end

  def test_name_explicit_on_create
    tool = RobotLab::Tool.create(name: "explicit_name") { |_args| "ok" }
    assert_equal "explicit_name", tool.name
  end

  # ── call (inherited from RubyLLM::Tool) ─────────────────────

  def test_call_transforms_string_keys_to_symbols
    received_args = nil
    tool = RobotLab::Tool.create(
      name: "test",
      description: "Test",
      parameters: {
        type: "object",
        properties: { key: { type: "string" } },
        required: ["key"]
      }
    ) do |args|
      received_args = args
      "ok"
    end

    tool.call(**{ "key" => "value" })
    assert_equal({ key: "value" }, received_args)
  end

  def test_call_with_symbol_keys
    received_args = nil
    tool = RobotLab::Tool.create(name: "test") do |args|
      received_args = args
      "ok"
    end

    tool.call(key: "value")
    assert_equal({ key: "value" }, received_args)
  end

  # ── to_json_schema ──────────────────────────────────────────

  def test_to_json_schema_with_no_parameters
    tool = RobotLab::Tool.create(name: "simple", description: "A simple tool") { |_args| "ok" }

    schema = tool.to_json_schema

    assert_equal "simple", schema[:name]
    assert_equal "A simple tool", schema[:description]
    assert schema[:parameters]
  end

  def test_to_json_schema_with_parameters
    tool = RobotLab::Tool.create(
      name: "search",
      description: "Search",
      parameters: {
        type: "object",
        properties: {
          query: { type: "string", description: "Search query" }
        },
        required: ["query"]
      }
    ) { |_args| "ok" }

    schema = tool.to_json_schema

    assert_equal "search", schema[:name]
    assert schema[:parameters]
  end

  def test_to_json_schema_excludes_nil_description
    tool = RobotLab::Tool.create(name: "minimal") { |_args| "ok" }

    schema = tool.to_json_schema

    # nil description should be compacted out
    refute schema.key?(:description) if tool.description.nil?
  end

  # ── to_h ────────────────────────────────────────────────────

  def test_to_h_includes_name_and_description
    tool = RobotLab::Tool.create(name: "full", description: "Full tool") { |_args| "ok" }

    hash = tool.to_h

    assert_equal "full", hash[:name]
    assert_equal "Full tool", hash[:description]
  end

  def test_to_h_excludes_nil_values
    tool = RobotLab::Tool.create(name: "minimal") { |_args| "ok" }

    hash = tool.to_h

    assert_equal({ name: "minimal" }, hash)
  end

  # ── to_json ─────────────────────────────────────────────────

  def test_to_json_returns_json_string
    tool = RobotLab::Tool.create(name: "json_tool", description: "Test") { |_args| "ok" }

    json = tool.to_json

    assert json.is_a?(String)
    parsed = JSON.parse(json)
    assert_equal "json_tool", parsed["name"]
    assert_equal "Test", parsed["description"]
  end

  # ── parameters_schema (inherited) ──────────────────────────────

  def test_parameters_schema_from_param_dsl
    klass = Class.new(RobotLab::Tool) do
      parameter :x, type: "integer", description: "An integer"
      def execute(x:) = x
    end

    tool = klass.new
    schema = tool.parameters_schema

    assert schema
    assert schema[:properties]&.key?(:x) || schema["properties"]&.key?("x")
  end

  def test_parameters_schema_nil_without_parameters
    klass = Class.new(RobotLab::Tool) { def execute(**); end }
    tool = klass.new

    # RubyLLM::Tool returns nil when no params defined
    # (or an empty schema depending on version)
    schema = tool.parameters_schema
    assert schema.nil? || schema.is_a?(Hash)
  end

  # ── provider_options (inherited) ────────────────────────────

  def test_provider_options_defaults_to_empty_hash
    klass = Class.new(RobotLab::Tool) { def execute(**); end }
    tool = klass.new

    assert_equal({}, tool.provider_options)
  end

  def test_provider_options_with_strict
    klass = Class.new(RobotLab::Tool) do
      provider_options(strict: true)
      def execute(**); end
    end

    tool = klass.new
    assert tool.provider_options[:strict]
  end

  # ── Error handling ─────────────────────────────────────────

  def test_execute_error_returns_plain_string
    tool = RobotLab::Tool.create(name: "error_tool") do |_args|
      raise StandardError, "Something went wrong"
    end

    result = tool.call
    assert_equal 'Error (error_tool): Something went wrong', result
  end

  def test_tool_error_without_retryable_flag_has_no_suffix
    tool = RobotLab::Tool.create(name: "tool_error_tool") do |_args|
      raise RobotLab::ToolError, "bad input"
    end

    result = tool.call
    assert_equal "Error (tool_error_tool): bad input", result
  end

  def test_tool_error_with_retryable_flag_is_marked_in_result
    tool = RobotLab::Tool.create(name: "retryable_tool_error_tool") do |_args|
      raise RobotLab::ToolError.new("timeout", retryable: true)
    end

    result = tool.call
    assert_equal "Error (retryable_tool_error_tool): timeout (retryable)", result
  end

  def test_execute_error_is_logged
    tool = RobotLab::Tool.create(name: "log_tool") do |_args|
      raise "disk full"
    end

    log_output = StringIO.new
    original_logger = RobotLab.config.logger
    RobotLab.config.logger = Logger.new(log_output)

    tool.call

    RobotLab.config.logger = original_logger
    assert_match(/Tool 'log_tool' error: RuntimeError: disk full/, log_output.string)
  end

  def test_raise_on_error_propagates
    klass = Class.new(RobotLab::Tool) do
      self.raise_on_error = true
      description "Critical tool"

      def execute(**)
        raise StandardError, "critical failure"
      end
    end

    tool = klass.new
    assert_raises(StandardError) { tool.call }
  ensure
    klass.raise_on_error = false
  end

  def test_raise_on_error_defaults_to_false
    klass = Class.new(RobotLab::Tool) { def execute(**); end }
    refute klass.raise_on_error?
  end

  # ── Questions (Tool#ask) ──────────────────────────────────────

  class ToolCallRecorder < RobotLab::Hook
    self.namespace = :global
    class << self
      attr_accessor :events

      def before_tool_call(_ctx) = events << [:before]

      def around_tool_call(ctx)
        yield
        events << [:around, ctx.paused?, ctx.tool_result, ctx.tool_error]
      rescue StandardError => e
        events << [:swallowed, e.class]
      end

      def after_tool_call(ctx) = events << [:after, ctx.tool_result]
    end
  end

  def asking_tool(raise_on_error: false)
    Class.new(RobotLab::Tool) do
      self.raise_on_error = raise_on_error
      def name = 'asker'
      def execute(**) = ask('Which city?')
    end.new
  end

  def test_a_question_passes_through_call_without_being_logged
    logged = StringIO.new
    original_logger = RobotLab.config.logger
    RobotLab.config.logger = Logger.new(logged)
    [false, true].each do |raise_on_error|
      error = assert_raises(RubyLLM::InputRequiredError) { asking_tool(raise_on_error:).call }
      assert_equal ['Which city?'], error.requests.map(&:message)
    end
    assert_empty logged.string
  ensure
    RobotLab.config.logger = original_logger
  end

  def test_an_mcp_question_raised_inside_execute_passes_through_call
    question = RubyLLM::MCP::InputRequest.new('env', { 'mode' => 'form', 'message' => 'Which environment?' })
    tool = RobotLab::Tool.create(name: 'deploy') do
      raise RubyLLM::MCP::InputRequiredError.new('deploy', { 'requests' => [question] })
    end

    assert_raises(RubyLLM::MCP::InputRequiredError) { tool.call }
  end

  def test_tool_call_hooks_see_a_question_as_a_pause_and_cannot_swallow_it
    ToolCallRecorder.events = []
    RobotLab.on(ToolCallRecorder)

    assert_raises(RubyLLM::InputRequiredError) { asking_tool.call }
    assert_equal [[:before], [:around, true, nil, nil]], ToolCallRecorder.events
  ensure
    RobotLab.clear_hooks!
  end

  # ── Cancellation ──────────────────────────────────────────────

  def raising_tool(error, raise_on_error: false)
    RobotLab::Tool.create(name: 'slow') { raise error }.tap { it.class.raise_on_error = raise_on_error }
  end

  def test_a_cancellation_passes_through_call_without_being_logged
    logged = StringIO.new
    original_logger = RobotLab.config.logger
    RobotLab.config.logger = Logger.new(logged)
    subclass = Class.new(RubyLLM::CancelledError)
    [RubyLLM::CancelledError, subclass].product([false, true]).each do |error_class, raise_on_error|
      assert_raises(error_class) { raising_tool(error_class.new, raise_on_error:).call }
    end
    assert_empty logged.string
  ensure
    RobotLab.config.logger = original_logger
  end

  # How ruby_llm 2.3 stops a call past its timeout; works on every version.
  def test_a_call_interrupted_with_a_cancellation_subclass_raises_it
    expiry = Class.new(RubyLLM::CancelledError)
    tool   = RobotLab::Tool.create(name: 'slow') { sleep 5 }

    assert_raises(expiry) { Timeout.timeout(0.05, expiry) { tool.call } }
  end

  def test_tool_call_hooks_see_a_cancellation_and_cannot_swallow_it
    ToolCallRecorder.events = []
    RobotLab.on(ToolCallRecorder)

    assert_raises(RubyLLM::CancelledError) { raising_tool(RubyLLM::CancelledError.new).call }
    assert_equal [[:before], [:around, false, nil, nil]], ToolCallRecorder.events
  ensure
    RobotLab.clear_hooks!
  end

  def test_successful_execute_passes_through
    tool = RobotLab::Tool.create(name: "ok_tool") { |_args| "all good" }
    assert_equal "all good", tool.call
  end

  def test_factory_tool_gets_error_wrapper
    tool = RobotLab::Tool.create(name: "factory_fail") do |_args|
      raise ArgumentError, "bad input"
    end

    result = tool.call
    assert_equal "Error (factory_fail): bad input", result
  end

  def test_subclass_gets_error_wrapper
    klass = Class.new(RobotLab::Tool) do
      description "Failing subclass"
      parameter :x, type: "string", description: "ignored"

      def execute(x:)
        raise TypeError, "wrong type"
      end
    end

    tool = klass.new
    result = tool.call(**{ "x" => "test" })
    assert_equal "Error (#{tool.name}): wrong type", result
  end

  def test_raise_on_error_is_per_class
    safe_class = Class.new(RobotLab::Tool) do
      def execute(**) = raise("oops")
    end

    critical_class = Class.new(RobotLab::Tool) do
      self.raise_on_error = true
      def execute(**) = raise("oops")
    end

    # Safe class returns error string
    result = safe_class.new.call
    assert result.is_a?(String)
    assert result.start_with?("Error")

    # Critical class propagates
    assert_raises(RuntimeError) { critical_class.new.call }
  ensure
    critical_class.raise_on_error = false
  end

  # NOTE: ruby_llm 2.0 removed Tool#halt — the caller controls the
  # conversation loop (chat.step / chat.complete?) instead of a tool
  # halting it from inside.

  # ── is_a? checks ───────────────────────────────────────────

  def test_tool_is_a_ruby_llm_tool
    tool = RobotLab::Tool.create(name: "test") { |_args| "ok" }

    assert tool.is_a?(RubyLLM::Tool)
    assert tool.is_a?(RobotLab::Tool)
  end

  def test_subclass_is_a_ruby_llm_tool
    klass = Class.new(RobotLab::Tool) { def execute(**); end }
    tool = klass.new

    assert tool.is_a?(RubyLLM::Tool)
    assert tool.is_a?(RobotLab::Tool)
  end

  # ── ractor_safe macro ───────────────────────────────────────────

  def test_ractor_safe_defaults_to_false
    klass = Class.new(RobotLab::Tool) do
      description "Test"
      def execute(**); end
    end
    refute klass.ractor_safe?
  end

  def test_ractor_safe_can_be_enabled
    klass = Class.new(RobotLab::Tool) do
      description "Safe tool"
      ractor_safe true
      def execute(**); end
    end
    assert klass.ractor_safe?
  end

  def test_ractor_safe_is_inherited
    parent = Class.new(RobotLab::Tool) do
      description "Parent"
      ractor_safe true
      def execute(**); end
    end
    child = Class.new(parent)
    assert child.ractor_safe?
  end

  def test_non_ractor_safe_tool_call_runs_inline
    klass = Class.new(RobotLab::Tool) do
      description "Inline tool"
      parameter :x, type: "string", description: "Input"
      def execute(x:) = "inline:#{x}"
    end
    tool = klass.new
    assert_equal "inline:hello", tool.call(**{ "x" => "hello" })
  end
end
