# frozen_string_literal: true

require "test_helper"

class RobotLab::DelegateTest < Minitest::Test
  Tokens   = Data.define(:input, :output)
  Response = Data.define(:content, :tool_calls, :stop_reason, :tokens)

  # Make +robot+ answer every ask with +content+, recording what it was asked.
  def stub_reply(robot, content, input: 10, output: 5)
    asked = []
    resp  = Response.new(content: content, tool_calls: nil, stop_reason: "end_turn",
                         tokens: Tokens.new(input: input, output: output))
    robot.instance_variable_get(:@chat).define_singleton_method(:ask) do |msg = nil, **_kw, &_b|
      asked << msg
      resp
    end
    asked
  end

  def stub_failure(robot, error)
    robot.instance_variable_get(:@chat).define_singleton_method(:ask) { |*_a, **_kw, &_b| raise error }
  end

  def setup
    @scout  = build_robot(name: "scout",  description: "Reads files", system_prompt: "scout")
    @tester = build_robot(name: "tester", template: nil, system_prompt: "tester")
    @tool   = RobotLab::Delegate.new(workers: [@scout, @tester])
  end

  # ── Construction and schema ──────────────────────────────

  def test_requires_at_least_one_worker
    assert_raises(ArgumentError) { RobotLab::Delegate.new(workers: []) }
  end

  def test_indexes_array_workers_by_name
    assert_equal %w[scout tester], @tool.workers.keys
  end

  def test_accepts_hash_of_workers_with_custom_names
    tool = RobotLab::Delegate.new(workers: { reader: @scout })

    assert_equal ["reader"], tool.workers.keys
  end

  def test_name_is_delegate
    assert_equal "delegate", @tool.name
  end

  def test_description_lists_workers_and_their_descriptions
    assert_includes @tool.description, "- scout: Reads files"
    assert_includes @tool.description, "- tester: (no description)"
  end

  def test_schema_constrains_worker_to_known_names
    worker = @tool.parameters_schema.dig("properties", "worker")

    assert_equal %w[scout tester], worker["enum"]
    assert_equal %w[worker task], @tool.parameters_schema["required"]
  end

  # ── Delegating ───────────────────────────────────────────

  def test_returns_worker_reply
    stub_reply(@scout, "found 3 files")

    assert_equal "found 3 files", @tool.call(worker: "scout", task: "list files")
  end

  def test_unknown_worker_returns_recoverable_message
    reply = @tool.call(worker: "ghost", task: "anything")

    assert_includes reply, "No worker named \"ghost\""
    assert_includes reply, "scout, tester"
    assert_equal 0, @tool.call_count
  end

  def test_records_tokens_and_duration
    stub_reply(@scout, "ok", input: 40, output: 7)

    @tool.call(worker: "scout", task: "look")
    record = @tool.records.first

    assert_equal "scout", record.worker
    assert_equal "look", record.task
    assert_equal 40, record.input_tokens
    assert_equal 7, record.output_tokens
    assert_kind_of Float, record.duration
    refute record.failed?
  end

  def test_sums_worker_tokens_across_calls
    stub_reply(@scout, "a", input: 10, output: 1)
    stub_reply(@tester, "b", input: 20, output: 2)

    @tool.call(worker: "scout", task: "x")
    @tool.call(worker: "tester", task: "y")

    assert_equal 30, @tool.worker_input_tokens
    assert_equal 3, @tool.worker_output_tokens
  end

  def test_worker_failure_is_recorded_and_returned_as_text
    stub_failure(@scout, RuntimeError.new("model offline"))

    reply = @tool.call(worker: "scout", task: "look")

    assert_includes reply, "Delegation to scout failed"
    assert_includes reply, "model offline"
    assert @tool.records.first.failed?
  end

  def test_worker_cancellation_passes_through_and_is_not_recorded
    stub_failure(@scout, RubyLLM::CancelledError.new)

    assert_raises(RubyLLM::CancelledError) { @tool.call(worker: "scout", task: "look") }
    assert_empty @tool.records
    assert_equal 1, @tool.call_count

    stub_reply(@scout, "back")
    assert_equal "back", @tool.call(worker: "scout", task: "look")
  end

  # ── Call limit ───────────────────────────────────────────

  def test_max_calls_stops_further_delegation
    tool = RobotLab::Delegate.new(workers: [@scout], max_calls: 1)
    stub_reply(@scout, "done")

    tool.call(worker: "scout", task: "one")
    reply = tool.call(worker: "scout", task: "two")

    assert_includes reply, "Delegation limit of 1 reached"
    assert_equal 1, tool.records.size
  end

  def test_max_calls_holds_under_concurrent_calls
    tool = RobotLab::Delegate.new(workers: [@scout, @tester], max_calls: 3)
    stub_reply(@scout, "s")
    stub_reply(@tester, "t")

    threads = 8.times.map { |i| Thread.new { tool.call(worker: i.even? ? "scout" : "tester", task: "t#{i}") } }
    threads.each(&:join)

    assert_equal 3, tool.call_count
    assert_equal 3, tool.records.size
  end

  def test_reset_clears_records_and_count
    stub_reply(@scout, "ok")
    @tool.call(worker: "scout", task: "x")

    @tool.reset!

    assert_empty @tool.records
    assert_equal 0, @tool.call_count
  end

  # ── Forwarding the original request ──────────────────────

  def test_compose_task_appends_original_request
    message = @tool.compose_task("find the release year", "When did the novel The Calamity Club come out?")

    assert_includes message, "find the release year"
    assert_includes message, RobotLab::Delegate::FORWARD_HEADER
    assert_includes message, "the novel The Calamity Club"
  end

  def test_compose_task_skips_when_task_already_contains_request
    assert_equal "Q: abc", @tool.compose_task("Q: abc", "abc")
  end

  def test_compose_task_skips_blank_request
    assert_equal "task", @tool.compose_task("task", "  ")
    assert_equal "task", @tool.compose_task("task", nil)
  end

  def test_compose_task_respects_forward_request_false
    tool = RobotLab::Delegate.new(workers: [@scout], forward_request: false)

    assert_equal "task", tool.compose_task("task", "original")
  end

  def test_original_request_is_nil_without_lead
    assert_nil @tool.original_request
  end

  def test_original_request_reads_leads_latest_user_message
    lead = build_robot(name: "lead", system_prompt: "lead")
    lead.chat.add_message(role: :user, content: "first question")
    lead.chat.add_message(role: :assistant, content: "thinking")
    lead.chat.add_message(role: :user, content: "the real question")
    tool = RobotLab::Delegate.new(workers: [@scout], robot: lead)

    assert_equal "the real question", tool.original_request
  end

  def test_worker_receives_forwarded_request
    lead = build_robot(name: "lead", system_prompt: "lead")
    lead.chat.add_message(role: :user, content: "Why is the build red?")
    tool  = RobotLab::Delegate.new(workers: [@scout], robot: lead)
    asked = stub_reply(@scout, "ok")

    tool.call(worker: "scout", task: "read ci.log")

    assert_includes asked.first.to_s, "read ci.log"
    assert_includes asked.first.to_s, "Why is the build red?"
  end

  def test_sets_delegated_by_from_lead
    lead = build_robot(name: "lead", system_prompt: "lead")
    tool = RobotLab::Delegate.new(workers: [@scout], robot: lead, forward_request: false)
    stub_reply(@scout, "ok")
    seen = nil
    @scout.define_singleton_method(:run) do |msg, **kw|
      super(msg, **kw).tap { seen = it }
    end

    tool.call(worker: "scout", task: "x")

    assert_equal "lead", seen.delegated_by
  end

  # ── Options ──────────────────────────────────────────────

  def test_fresh_clears_worker_conversation_first
    tool = RobotLab::Delegate.new(workers: [@scout], fresh: true)
    stub_reply(@scout, "ok")
    cleared = false
    @scout.define_singleton_method(:clear_messages) { |**| cleared = true }

    tool.call(worker: "scout", task: "x")

    assert cleared
  end

  def test_passes_run_options_to_worker
    tool = RobotLab::Delegate.new(workers: [@scout], run_options: { tools: :none })
    received = nil
    @scout.define_singleton_method(:run) do |_msg, **kw|
      received = kw
      RobotLab::RobotResult.new(robot_name: "scout", output: [])
    end

    tool.call(worker: "scout", task: "x")

    assert_equal({ tools: :none }, received)
  end

  def test_default_run_options_inherit_worker_tools
    received = nil
    @scout.define_singleton_method(:run) do |_msg, **kw|
      received = kw
      RobotLab::RobotResult.new(robot_name: "scout", output: [])
    end

    @tool.call(worker: "scout", task: "x")

    assert_equal({ tools: :inherit }, received)
  end

  # ── Owner binding ────────────────────────────────────────

  def test_robot_binds_itself_as_owner_of_local_tools
    tool = RobotLab::Delegate.new(workers: [@scout])
    lead = build_robot(name: "lead", system_prompt: "lead", local_tools: [tool])
    stub_reply(lead, "done")

    lead.run("hello")

    assert_same lead, tool.robot
  end

  def test_robot_keeps_an_existing_owner_binding
    other = build_robot(name: "other", system_prompt: "other")
    tool  = RobotLab::Delegate.new(workers: [@scout], robot: other)
    lead  = build_robot(name: "lead", system_prompt: "lead", local_tools: [tool])
    stub_reply(lead, "done")

    lead.run("hello")

    assert_same other, tool.robot
  end

  def test_text_of_handles_content_objects_and_strings
    assert_equal "plain", RobotLab::Delegate.text_of("plain")
    assert_equal "rich", RobotLab::Delegate.text_of(Data.define(:text).new(text: "rich"))
  end
end
