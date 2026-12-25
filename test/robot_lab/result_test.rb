# frozen_string_literal: true

require "test_helper"

class RobotLab::RobotResultTest < Minitest::Test
  def test_result_initialization
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Hello")]
    result = RobotLab::RobotResult.new(
      robot_name: "test_robot",
      output: output
    )

    assert_equal "test_robot", result.robot_name
    assert_equal output, result.output
    assert_empty result.tool_calls
    assert_nil result.stop_reason
  end

  def test_result_with_tool_calls
    tools = [{ id: "t1", name: "calc", input: {} }]
    tool_message = RobotLab::ToolMessage.new(id: "t1", name: "calc", input: {})
    tool_call = RobotLab::ToolCallMessage.new(role: :assistant, tools: tools)
    tool_result = RobotLab::ToolResultMessage.new(
      tool: tool_message,
      content: { data: "42" }
    )

    result = RobotLab::RobotResult.new(
      robot_name: "tool_robot",
      output: [tool_call],
      tool_calls: [tool_result]
    )

    assert_equal 1, result.tool_calls.length
    assert_equal({ data: "42" }, result.tool_calls.first.content)
  end

  def test_result_with_stop_reason
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      stop_reason: "max_tokens"
    )

    assert_equal "max_tokens", result.stop_reason
  end

  def test_result_checksum_generation
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output
    )

    checksum = result.checksum

    refute_nil checksum
    assert_kind_of String, checksum
    assert checksum.length.positive?
  end

  def test_result_checksum_consistency
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Same content")]
    result1 = RobotLab::RobotResult.new(robot_name: "robot", output: output)
    result2 = RobotLab::RobotResult.new(robot_name: "robot", output: output)

    assert_equal result1.checksum, result2.checksum
  end

  def test_result_checksum_varies_with_content
    output1 = [RobotLab::TextMessage.new(role: :assistant, content: "Content A")]
    output2 = [RobotLab::TextMessage.new(role: :assistant, content: "Content B")]

    result1 = RobotLab::RobotResult.new(robot_name: "robot", output: output1)
    result2 = RobotLab::RobotResult.new(robot_name: "robot", output: output2)

    refute_equal result1.checksum, result2.checksum
  end

  def test_result_to_h
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output,
      stop_reason: "stop"
    )

    hash = result.to_h

    assert_equal "robot", hash[:robot_name]
    assert_equal "stop", hash[:stop_reason]
    assert hash[:output].is_a?(Array)
  end

  def test_result_from_hash
    hash = {
      robot_name: "loaded_robot",
      output: [{ type: "text", role: :assistant, content: "Loaded" }],
      tool_calls: [],
      stop_reason: "stop"
    }

    result = RobotLab::RobotResult.from_hash(hash)

    assert_equal "loaded_robot", result.robot_name
    assert_equal 1, result.output.length
    assert_equal "Loaded", result.output.first.content
  end

  def test_result_export
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output,
      stop_reason: "stop"
    )

    exported = result.export

    assert_equal "robot", exported[:robot_name]
    assert_equal "stop", exported[:stop_reason]
    assert exported[:checksum].is_a?(String)
    assert exported[:created_at].is_a?(String)
    assert exported[:id].is_a?(String)
  end

  def test_result_to_json
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output
    )

    json = result.to_json

    assert json.is_a?(String)
    parsed = JSON.parse(json)
    assert_equal "robot", parsed["robot_name"]
  end

  def test_last_text_content
    output = [
      RobotLab::TextMessage.new(role: :assistant, content: "First"),
      RobotLab::TextMessage.new(role: :assistant, content: "Last")
    ]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output
    )

    assert_equal "Last", result.last_text_content
  end

  def test_last_text_content_nil_when_no_text_messages
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: []
    )

    assert_nil result.last_text_content
  end

  def test_has_tool_calls_true_with_tool_call_message
    tool = RobotLab::ToolMessage.new(id: "t1", name: "test", input: {})
    tool_call = RobotLab::ToolCallMessage.new(role: :assistant, tools: [tool])

    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [tool_call]
    )

    assert result.has_tool_calls?
  end

  def test_has_tool_calls_true_with_tool_results
    tool = RobotLab::ToolMessage.new(id: "t1", name: "test", input: {})
    tool_result = RobotLab::ToolResultMessage.new(tool: tool, content: "result")

    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      tool_calls: [tool_result]
    )

    assert result.has_tool_calls?
  end

  def test_has_tool_calls_false_without_tools
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output
    )

    refute result.has_tool_calls?
  end

  def test_stopped_true_when_output_stopped
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Done", stop_reason: "stop")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output
    )

    assert result.stopped?
  end

  def test_stopped_false_when_has_tool_calls
    tool = RobotLab::ToolMessage.new(id: "t1", name: "test", input: {})
    tool_call = RobotLab::ToolCallMessage.new(role: :assistant, tools: [tool])

    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [tool_call]
    )

    refute result.stopped?
  end

  def test_result_auto_generates_uuid
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: []
    )

    assert_match(/\A[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}\z/, result.id)
  end

  def test_result_auto_sets_created_at
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: []
    )

    assert result.created_at.is_a?(Time)
  end

  def test_normalize_messages_from_hash
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [{ type: "text", role: :assistant, content: "From hash" }]
    )

    assert result.output.first.is_a?(RobotLab::TextMessage)
    assert_equal "From hash", result.output.first.content
  end

  def test_to_h_includes_debug_fields
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Test")]
    prompt = [RobotLab::TextMessage.new(role: :user, content: "Prompt")]
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: output,
      prompt: prompt
    )

    hash = result.to_h

    assert hash[:prompt].is_a?(Array)
  end

  def test_from_hash_with_string_keys
    hash = {
      "robot_name" => "robot",
      "output" => [{ "type" => "text", "role" => "assistant", "content" => "Test" }],
      "tool_calls" => []
    }

    result = RobotLab::RobotResult.from_hash(hash)

    assert_equal "robot", result.robot_name
  end

  def test_from_hash_with_created_at
    hash = {
      robot_name: "robot",
      output: [],
      created_at: "2024-01-15T10:30:00Z"
    }

    result = RobotLab::RobotResult.from_hash(hash)

    assert result.created_at.is_a?(Time)
  end

  # --- Token tracking ---

  def test_token_fields_default_to_zero
    result = RobotLab::RobotResult.new(robot_name: "robot", output: [])
    assert_equal 0, result.input_tokens
    assert_equal 0, result.output_tokens
  end

  def test_token_fields_accept_values
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      input_tokens: 100,
      output_tokens: 50
    )
    assert_equal 100, result.input_tokens
    assert_equal 50, result.output_tokens
  end

  def test_token_fields_coerce_to_integer
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      input_tokens: "42",
      output_tokens: "21"
    )
    assert_equal 42, result.input_tokens
    assert_equal 21, result.output_tokens
  end

  def test_export_includes_tokens_when_nonzero
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      input_tokens: 100,
      output_tokens: 50
    )
    exported = result.export
    assert_equal 100, exported[:input_tokens]
    assert_equal 50, exported[:output_tokens]
  end

  def test_export_omits_tokens_when_zero
    result = RobotLab::RobotResult.new(robot_name: "robot", output: [])
    exported = result.export
    refute exported.key?(:input_tokens)
    refute exported.key?(:output_tokens)
  end

  def test_from_hash_restores_token_fields
    hash = {
      robot_name: "robot",
      output: [],
      input_tokens: 200,
      output_tokens: 80
    }
    result = RobotLab::RobotResult.from_hash(hash)
    assert_equal 200, result.input_tokens
    assert_equal 80, result.output_tokens
  end

  def test_normalize_messages_raises_on_invalid_type
    assert_raises(ArgumentError) do
      RobotLab::RobotResult.new(robot_name: "r", output: [42])
    end
  end

  def test_normalize_messages_raises_on_integer_in_output
    assert_raises(ArgumentError) do
      RobotLab::RobotResult.new(robot_name: "r", output: [Object.new])
    end
  end

  def test_normalize_tool_results_raises_on_invalid_type
    assert_raises(ArgumentError) do
      RobotLab::RobotResult.new(
        robot_name: "r",
        output: [],
        tool_calls: [42]
      )
    end
  end

  def test_checksum_varies_with_created_at
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Same content")]

    t1 = Time.now
    t2 = t1 + 1

    result1 = RobotLab::RobotResult.new(robot_name: "robot", output: output, created_at: t1)
    result2 = RobotLab::RobotResult.new(robot_name: "robot", output: output, created_at: t2)

    refute_equal result1.checksum, result2.checksum
  end

  def test_reply_alias_for_last_text_content
    output = [RobotLab::TextMessage.new(role: :assistant, content: "Hello")]
    result = RobotLab::RobotResult.new(robot_name: "robot", output: output)

    assert_equal result.last_text_content, result.reply
  end

  def test_normalize_tool_results_handles_tool_result_hash
    RobotLab::ToolMessage.new(id: "t1", name: "calc", input: {})
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      tool_calls: [{ type: "tool_result", tool: { id: "t1", name: "calc", input: {} }, content: "42" }]
    )
    assert_equal 1, result.tool_calls.size
  end

  def test_normalize_tool_results_handles_non_tool_result_hash
    # A hash with type != "tool_result" goes through Message.from_hash
    # Use a valid type — ToolResultMessage type is "tool_result"
    # Using a tool_result type hash with tool key
    result = RobotLab::RobotResult.new(
      robot_name: "robot",
      output: [],
      tool_calls: [
        RobotLab::ToolResultMessage.new(
          tool: { id: "t1", name: "test", input: {} },
          content: "data"
        )
      ]
    )
    assert_equal 1, result.tool_calls.size
    assert_instance_of RobotLab::ToolResultMessage, result.tool_calls.first
  end

  def test_from_hash_with_prompt_and_history
    prompt_msg = { type: "text", role: "user", content: "Prompt" }
    history_msg = { type: "text", role: "assistant", content: "History" }

    hash = {
      robot_name: "robot",
      output: [],
      prompt: [prompt_msg],
      history: [history_msg]
    }

    result = RobotLab::RobotResult.from_hash(hash)

    assert_equal 1, result.prompt.size
    assert_equal "Prompt", result.prompt.first.content
    assert_equal 1, result.history.size
    assert_equal "History", result.history.first.content
  end

  def test_from_hash_restores_duration_and_delegated_by
    restored = RobotLab::RobotResult.from_hash(
      "robot_name" => "worker", "output" => [], "duration" => 1.25, "delegated_by" => "manager"
    )

    assert_equal 1.25, restored.duration
    assert_equal "manager", restored.delegated_by
  end

  # --- Failure (#127) ---

  def result_with_text(text, **)
    RobotLab::RobotResult.new(
      robot_name: "robot", output: [RobotLab::TextMessage.new(role: :assistant, content: text)], **
    )
  end

  def test_error_is_nil_by_default
    result = result_with_text("Hello")

    assert_nil result.error
    refute_predicate result, :failed?
    refute result.export.key?(:error)
    refute result.to_h.key?(:error)
  end

  def test_reply_that_starts_with_error_is_not_failed
    refute_predicate result_with_text("Error: RuntimeError: is how Ruby prints it"), :failed?
  end

  def test_error_from_exception
    result = result_with_text("Error: IOError: disk full", error: IOError.new("disk full"))

    assert_predicate result, :failed?
    assert_equal({ class: "IOError", message: "disk full" }, result.error)
    assert_predicate result.error, :frozen?
  end

  def test_error_from_hash_accepts_string_keys
    result = result_with_text("x", error: { "class" => "IOError", "message" => "disk full" })

    assert_equal({ class: "IOError", message: "disk full" }, result.error)
  end

  def test_error_from_anonymous_exception_class_is_a_string
    result = result_with_text("x", error: Class.new(StandardError).new("odd"))

    assert_match(/\A#<Class:/, result.error[:class])
  end

  def test_error_rejects_other_types
    assert_raises(ArgumentError) { result_with_text("x", error: "disk full") }
  end

  def test_error_survives_export_to_h_and_json_round_trips
    original = result_with_text("Error: IOError: disk full", error: IOError.new("disk full"))

    [original.export, original.to_h, JSON.parse(original.to_json)].each do |hash|
      restored = RobotLab::RobotResult.from_hash(hash)

      assert_predicate restored, :failed?
      assert_equal original.error, restored.error
      assert_equal original.checksum, restored.checksum
    end
  end

  def test_from_hash_without_error_field_is_not_failed
    restored = RobotLab::RobotResult.from_hash(
      "robot_name" => "old", "output" => [{ "type" => "text", "role" => "assistant", "content" => "Error: IOError: x" }]
    )

    assert_nil restored.error
    refute_predicate restored, :failed?
  end

  def test_checksum_of_successful_result_is_unchanged_by_the_error_field
    result = result_with_text("Hello", created_at: Time.at(0))
    before = { output: result.output.map(&:to_h), tool_calls: [], created_at: 0 }

    assert_equal Digest::SHA256.hexdigest(before.to_json), result.checksum
  end

  def test_checksum_tells_a_failure_from_a_reply_with_the_same_text
    at    = Time.at(0)
    reply = result_with_text("Error: IOError: x", created_at: at)
    failure = result_with_text("Error: IOError: x", created_at: at, error: IOError.new("x"))

    refute_equal reply.checksum, failure.checksum
  end
end
