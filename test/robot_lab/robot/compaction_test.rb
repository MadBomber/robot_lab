# frozen_string_literal: true

require "test_helper"
require_relative "../../support/history_fixtures"

# Issue #21: Robot#shrink_history and auto-compaction, on real RubyLLM
# messages. No test here reaches an LLM: generation is scripted and
# summarizers are lambdas.
class RobotLab::Robot::CompactionTest < Minitest::Test
  include HistoryFixtures

  class RecordingHook < RobotLab::Hook
    self.namespace = :compaction_recording
    class << self
      attr_accessor :events, :replacement

      def before_compaction(ctx)
        events << [:before, ctx.trigger, ctx.strategy, ctx.messages_before.size]
      end

      def on_compaction(ctx)
        ctx.compacted_messages = replacement if replacement
      end

      def after_compaction(ctx)
        events << [:after, ctx.trigger, ctx.strategy, ctx.compacted_messages.size, ctx.error&.message]
      end
    end
  end

  def setup
    RobotLab.clear_hooks!
    RecordingHook.events = []
    RecordingHook.replacement = nil
  end

  def teardown
    RobotLab.clear_hooks!
  end

  # ── helpers ──────────────────────────────────────────────────

  def robot_with_history(turns: 5, **config)
    robot = build_robot(name: "bot", config: RobotLab::RunConfig.new(**config))
    fill(robot, turns)
    robot
  end

  def fill(robot, turns)
    (1..turns).each do |n|
      robot.chat.add_message(role: :user, content: "q#{n}")
      robot.chat.add_message(role: :assistant, content: "a#{n}")
    end
  end

  def add_tool_exchange(robot, id: "call_1")
    robot.chat.add_message(role: :user, content: "use the tool")
    robot.chat.add_message(
      RubyLLM::Message.new(role: :assistant, content: "calling lookup",
                           tool_calls: { id => RubyLLM::ToolCall.new(id: id, name: "lookup", arguments: {}) })
    )
    robot.chat.add_message(role: :tool, content: "tool says 42", tool_call_id: id)
    robot.chat.add_message(role: :assistant, content: "the answer is 42")
  end

  def texts(robot)
    robot.chat.messages.reject { |m| m.role == :system }.map { |m| m.content.to_s }
  end

  def script_generation(robot, *replies)
    queue = replies.dup
    robot.chat.define_singleton_method(:generate) do |&_block|
      add_message(RubyLLM::Message.new(role: :assistant, content: queue.shift || "ok"))
    end
  end

  def gist = ->(_text) { "GIST" }

  # ── shrink_history: manual entry point ───────────────────────

  def test_truncate_by_max_messages_keeps_the_system_message_and_the_newest_turns
    robot = robot_with_history(turns: 5)

    assert_same robot, robot.shrink_history(strategy: :truncate, max_messages: 4)
    assert_equal :system, robot.chat.messages.first.role
    assert_equal %w[q4 a4 q5 a5], texts(robot)
  end

  def test_truncate_by_max_tokens_brings_the_estimate_under_the_budget
    robot = robot_with_history(turns: 0)
    20.times do |n|
      robot.chat.add_message(role: :user, content: "question #{n} " * 10)
      robot.chat.add_message(role: :assistant, content: "answer #{n} " * 10)
    end
    system_tokens = RobotLab::HistoryMessages.estimate_tokens(robot.chat.messages.first(1))
    budget = system_tokens + 120

    robot.shrink_history(strategy: :truncate, max_tokens: budget)

    assert_operator RobotLab::HistoryMessages.estimate_tokens(robot.chat.messages), :<=, budget
    assert_operator robot.chat.messages.size, :>, 1
    assert_equal :user, robot.chat.messages[1].role
  end

  def test_summarize_replaces_old_turns_with_a_single_summary_message
    robot = robot_with_history(turns: 5)
    seen  = nil

    robot.shrink_history(strategy: :summarize, keep_turns: 2, summarizer: ->(text) { (seen = text) && "GIST" })

    assert_equal %w[GIST q4 a4 q5 a5], texts(robot)
    assert_equal :assistant, robot.chat.messages[1].role
    assert_instance_of RubyLLM::Message, robot.chat.messages[1]
    assert_equal "User: q1\nAssistant: a1\nUser: q2\nAssistant: a2\nUser: q3\nAssistant: a3", seen
  end

  def test_summarizing_twice_keeps_one_rolling_summary
    robot = robot_with_history(turns: 4)
    robot.shrink_history(strategy: :summarize, keep_turns: 1, summarizer: gist)
    robot.chat.add_message(role: :user, content: "q5")
    robot.chat.add_message(role: :assistant, content: "a5")
    seen = nil
    robot.shrink_history(strategy: :summarize, keep_turns: 1, summarizer: ->(text) { (seen = text) && "GIST 2" })

    assert_equal ["GIST 2", "q5", "a5"], texts(robot)
    assert_equal "Assistant: GIST\nUser: q4\nAssistant: a4", seen
  end

  def test_summarize_without_summarizer_falls_back_to_truncate_and_warns
    robot = robot_with_history(turns: 5)
    log   = capture_log { robot.shrink_history(strategy: :summarize, keep_turns: 1) }

    assert_equal %w[q5 a5], texts(robot)
    assert_match(/falling back to :truncate/, log)
  end

  def test_summarizer_error_leaves_the_history_untouched
    robot  = robot_with_history(turns: 5)
    before = robot.chat.messages.dup

    assert_raises(RuntimeError) { robot.shrink_history(strategy: :summarize, summarizer: ->(_t) { raise "boom" }) }
    assert_equal before, robot.chat.messages
  end

  def test_a_no_op_shrink_does_not_rebuild_the_history
    robot    = robot_with_history(turns: 2)
    replaced = false
    robot.define_singleton_method(:replace_messages) { |_msgs| replaced = true }

    robot.shrink_history(strategy: :truncate, max_messages: 10)
    refute replaced
  end

  def test_tool_call_and_result_stay_paired_under_every_strategy
    %i[truncate summarize].each do |strategy|
      robot = robot_with_history(turns: 1)
      add_tool_exchange(robot)
      fill(robot, 3)
      options = strategy == :truncate ? { max_messages: 2 } : { keep_turns: 1, summarizer: gist }

      robot.shrink_history(strategy: strategy, **options)

      messages  = robot.chat.messages
      call_at   = messages.index(&:tool_call?)
      result    = messages[call_at + 1]
      assert_equal :tool, result.role, "#{strategy}: tool result must directly follow its call"
      assert_equal messages[call_at].tool_calls.keys.first, result.tool_call_id
      assert_equal :system, messages.first.role
      assert_equal(1, messages.count { |m| m.role == :tool })
      assert_equal %w[q3 a3], texts(robot).last(2)
    end
  end

  def test_compress_is_the_default_strategy_and_matches_compress_history
    via_shrink   = robot_with_history(turns: 2)
    via_compress = robot_with_history(turns: 2)
    calls = []
    via_shrink.define_singleton_method(:compress_history) { |**opts| calls << opts }

    via_shrink.shrink_history
    via_shrink.shrink_history(strategy: :compress, recent_turns: 5)
    assert_equal [{}, { recent_turns: 5 }], calls

    assert_same via_compress, via_compress.compress_history(recent_turns: 3, keep_threshold: 0.6,
                                                            drop_threshold: 0.2, summarizer: nil)
    assert_equal %w[q1 a1 q2 a2], texts(via_compress)
  end

  def test_compress_history_still_validates_its_thresholds
    robot = robot_with_history(turns: 1)
    assert_raises(ArgumentError) { robot.compress_history(keep_threshold: 0.1, drop_threshold: 0.5) }
    assert_raises(ArgumentError) { robot.compress_history(max_messages: 3) }
  end

  def test_unknown_strategy_raises_a_clear_error
    robot = robot_with_history(turns: 1)
    error = assert_raises(ArgumentError) { robot.shrink_history(strategy: :shred) }
    assert_match(/Unknown shrink strategy :shred/, error.message)
  end

  def test_truncate_without_a_limit_raises
    assert_raises(ArgumentError) { robot_with_history(turns: 1).shrink_history(strategy: :truncate) }
  end

  def test_truncate_and_summarize_work_without_the_classifier_gem
    without_classifier do
      robot = robot_with_history(turns: 5)
      robot.shrink_history(strategy: :truncate, max_messages: 4)
      assert_equal %w[q4 a4 q5 a5], texts(robot)

      robot.shrink_history(strategy: :summarize, keep_turns: 1, summarizer: gist)
      assert_equal %w[GIST q5 a5], texts(robot)
    end
  end

  # ── auto-compaction ──────────────────────────────────────────

  def test_message_threshold_alone_truncates_before_the_llm_call
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :truncate,
                               compact_options: { max_messages: 2 })
    RobotLab.on(RecordingHook)
    script_generation(robot, "a6")

    robot.run("q6")

    assert_equal %w[q5 a5 q6 a6], texts(robot)
    assert_equal [[:before, :messages, :truncate, 11], [:after, :messages, :truncate, 3, nil]], RecordingHook.events
  end

  def test_token_threshold_triggers_and_defaults_the_truncate_target
    robot = robot_with_history(turns: 0, compact_at_tokens: 200, compact_strategy: :truncate)
    robot.clear_messages(keep_system: false)
    10.times do |n|
      robot.chat.add_message(role: :user, content: "u#{n}" * 30)
      robot.chat.add_message(role: :assistant, content: "a#{n}" * 30)
    end
    RobotLab.on(RecordingHook)

    robot.send(:maybe_compact)

    assert_equal %i[before after], RecordingHook.events.map(&:first)
    assert_equal :tokens, RecordingHook.events.first[1]
    assert_operator RobotLab::HistoryMessages.estimate_tokens(robot.chat.messages), :<=, 100
    refute_empty robot.chat.messages
  end

  def test_nothing_fires_below_the_thresholds
    robot = robot_with_history(turns: 2, compact_at_messages: 50, compact_at_tokens: 50_000,
                               compact_strategy: :truncate)
    RobotLab.on(RecordingHook)

    robot.send(:maybe_compact)

    assert_empty RecordingHook.events
    assert_equal %w[q1 a1 q2 a2], texts(robot)
  end

  def test_auto_compact_none_overrides_thresholds
    robot = robot_with_history(turns: 5, auto_compact: :none, compact_at_messages: 1, compact_strategy: :truncate)
    robot.send(:maybe_compact)
    assert_equal 10, texts(robot).size
  end

  def test_context_window_with_truncate_works_without_the_classifier_gem
    robot = robot_with_history(turns: 5, auto_compact: :context_window, compact_threshold: 0.0,
                               compact_strategy: :truncate, compact_options: { max_messages: 2 })
    RobotLab.on(RecordingHook)

    log = capture_log { without_classifier { robot.send(:maybe_compact) } }

    assert_equal %w[q5 a5], texts(robot)
    assert_equal [:after, :context_window, :truncate, 3, nil], RecordingHook.events.last
    assert_empty log
  end

  def test_context_window_default_strategy_still_warns_and_skips_without_classifier
    robot = robot_with_history(turns: 0, auto_compact: :context_window, compact_threshold: 0.0)
    6.times do |n|
      robot.chat.add_message(role: :user, content: "question number #{n} about ruby routing conventions")
      robot.chat.add_message(role: :assistant, content: "answer number #{n} about ruby routing conventions")
    end
    RobotLab.on(RecordingHook)

    log = capture_log { without_classifier { robot.send(:maybe_compact) } }

    assert_match(/\[bot\] auto_compact: .*classifier.*skipping compaction/, log)
    assert_equal 12, texts(robot).size
    assert_equal :compress, RecordingHook.events.last[2]
    assert_match(/classifier/, RecordingHook.events.last[4])
  end

  def test_auto_summarize_with_a_summarizer_in_compact_options
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { keep_turns: 1, summarizer: gist })
    RobotLab.on(RecordingHook)

    robot.send(:maybe_compact)

    assert_equal %w[GIST q5 a5], texts(robot)
    assert_equal [:after, :messages, :summarize, 4, nil], RecordingHook.events.last
  end

  def test_large_tool_results_do_not_wipe_out_the_current_exchange
    robot = robot_with_history(turns: 2, compact_at_tokens: 50, compact_strategy: :truncate)
    add_tool_exchange(robot)
    robot.chat.add_message(role: :tool, content: "r" * 1_000, tool_call_id: "call_1")
    robot.chat.add_message(role: :user, content: "my name is Zed")
    robot.chat.add_message(role: :assistant, content: "hello Zed")

    2.times { robot.send(:maybe_compact) }

    assert_equal ["my name is Zed", "hello Zed"], texts(robot).last(2)
    refute_includes texts(robot), "q1"
  end

  def test_summarizer_is_not_called_every_turn_when_pinned_messages_exceed_the_limit
    calls = 0
    count = lambda do |_text|
      calls += 1
      "GIST"
    end
    robot = robot_with_history(turns: 0, compact_at_messages: 4, compact_strategy: :summarize,
                               compact_options: { keep_turns: 1, summarizer: count })
    3.times { |n| add_tool_exchange(robot, id: "call_#{n}") }

    9.times do |n|
      robot.send(:maybe_compact)
      robot.chat.add_message(role: :user, content: "n#{n}")
      robot.chat.add_message(role: :assistant, content: "r#{n}")
    end

    assert_includes 1..4, calls
  end

  def test_hook_reports_truncate_when_summarize_falls_back
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { keep_turns: 1 })
    RobotLab.on(RecordingHook)

    capture_log { robot.send(:maybe_compact) }

    assert_equal [:before, :messages, :summarize, 11], RecordingHook.events.first
    assert_equal [:after, :messages, :truncate, 3, nil], RecordingHook.events.last
    assert_equal %w[q5 a5], texts(robot)
  end

  def test_failing_summarizer_is_logged_and_skipped_and_the_run_completes
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { summarizer: ->(_t) { raise "llm down" } })
    RobotLab.on(RecordingHook)
    script_generation(robot, "a6")
    result = nil

    log = capture_log { result = robot.run("q6") }

    assert_equal "a6", result.reply
    assert_match(/\[bot\] auto_compact: llm down; skipping compaction/, log)
    assert_equal 12, texts(robot).size
    assert_equal [:after, :messages, :summarize, 11, "llm down"], RecordingHook.events.last
  end

  def test_a_cancelled_summarizer_stops_the_run_instead_of_being_skipped
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { summarizer: ->(_t) { raise RubyLLM::CancelledError } })

    log = capture_log { assert_raises(RubyLLM::CancelledError) { robot.run("q6") } }

    assert_empty log
    assert_equal 10, texts(robot).size
  end

  def test_invalid_compact_options_are_logged_and_skipped
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :truncate,
                               compact_options: { max_messages: -2 })

    log = capture_log { robot.send(:maybe_compact) }

    assert_match(/auto_compact: max_messages must be a non-negative Integer/, log)
    assert_equal 10, texts(robot).size
  end

  def test_proc_errors_still_propagate
    robot = robot_with_history(turns: 1, auto_compact: ->(_r) { raise ArgumentError, "app bug" })
    assert_raises(ArgumentError) { robot.send(:maybe_compact) }
    refute robot.instance_variable_get(:@compacting)
  end

  def test_proc_can_use_shrink_history
    robot = robot_with_history(turns: 5, auto_compact: ->(r) { r.shrink_history(strategy: :truncate, max_messages: 2) })
    RobotLab.on(RecordingHook)

    robot.send(:maybe_compact)

    assert_equal %w[q5 a5], texts(robot)
    assert_equal [:after, :custom, :custom, 3, nil], RecordingHook.events.last
  end

  def test_fires_once_per_llm_call
    robot = robot_with_history(turns: 5, compact_at_messages: 4, compact_strategy: :truncate,
                               compact_options: { max_messages: 2 })
    RobotLab.on(RecordingHook)
    script_generation(robot, "a6", "a7")

    robot.run("q6")
    assert_equal(1, RecordingHook.events.count { |event| event.first == :before })

    robot.run("q7")
    assert_equal(2, RecordingHook.events.count { |event| event.first == :before })
    assert_equal %w[q6 a6 q7 a7], texts(robot)
  end

  def test_summarizer_running_the_same_robot_does_not_recurse
    calls = 0
    robot = nil
    summarizer = lambda do |_text|
      calls += 1
      robot.run("summarize yourself").reply
    end
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { keep_turns: 1, summarizer: summarizer })
    RobotLab.on(RecordingHook)
    script_generation(robot, "NESTED GIST", "a6")

    robot.run("q6")

    assert_equal 1, calls
    assert_equal(1, RecordingHook.events.count { |event| event.first == :before })
    assert_includes texts(robot), "NESTED GIST"
    assert_equal %w[q6 a6], texts(robot).last(2)
    refute robot.instance_variable_get(:@compacting)
  end

  def test_on_compaction_handler_replaces_any_strategy
    robot = robot_with_history(turns: 5, compact_at_messages: 8, compact_strategy: :summarize,
                               compact_options: { summarizer: ->(_t) { flunk "strategy must not run" } })
    RecordingHook.replacement = [{ role: :user, content: "replaced" }]
    RobotLab.on(RecordingHook)

    robot.send(:maybe_compact)

    assert_equal(["replaced"], robot.chat.messages.map { |m| m.content.to_s })
    assert_equal [:after, :messages, :summarize, 1, nil], RecordingHook.events.last
  end

  # ── configuration sources ────────────────────────────────────

  def test_network_config_default_applies_and_the_robot_config_wins
    network_config = RobotLab::RunConfig.new(compact_at_messages: 8, compact_strategy: :truncate,
                                             compact_options: { max_messages: 2 })
    inheriting = robot_with_history(turns: 5)
    inheriting.send(:maybe_compact, network_config: network_config)
    assert_equal %w[q5 a5], texts(inheriting)

    overriding = robot_with_history(turns: 5, compact_options: { max_messages: 4 })
    overriding.send(:maybe_compact, network_config: network_config)
    assert_equal %w[q4 a4 q5 a5], texts(overriding)

    opted_out = robot_with_history(turns: 5, auto_compact: :none)
    opted_out.send(:maybe_compact, network_config: network_config)
    assert_equal 10, texts(opted_out).size
  end

  def test_run_passes_the_network_config_to_auto_compaction
    robot = robot_with_history(turns: 5)
    script_generation(robot, "a6")

    robot.run("q6", network_config: RobotLab::RunConfig.new(compact_at_messages: 8, compact_strategy: :truncate,
                                                            compact_options: { max_messages: 2 }))

    assert_equal %w[q5 a5 q6 a6], texts(robot)
  end

  def test_network_level_default_reaches_a_robot_running_in_the_network
    response = Data.define(:content, :tool_calls, :stop_reason, :tokens)
    worker   = robot_with_history(turns: 5)
    worker.chat.define_singleton_method(:ask) do |_msg = nil, **_kw, &_b|
      response.new(content: "done", tool_calls: nil, stop_reason: "end_turn", tokens: nil)
    end
    config  = RobotLab::RunConfig.new(compact_at_messages: 8, compact_strategy: :truncate,
                                      compact_options: { max_messages: 2 })
    network = RobotLab::Network.new(name: "compacting", config: config) do
      task :worker, worker, depends_on: :none
    end

    network.run(message: "go")

    assert_equal %w[q5 a5], texts(worker)
  end

  def test_template_front_matter_configures_auto_compaction
    robot = build_robot(name: "bot", template: :compaction_test)

    assert_equal 30, robot.config.compact_at_messages
    assert_equal :truncate, robot.config.compact_strategy
    assert_equal({ max_messages: 15 }, robot.config.compact_options)
    assert_equal 30, robot.effective_config[:compact_at_messages]

    fill(robot, 20)
    robot.send(:maybe_compact)
    # 15 allowed; the 15th-newest is an assistant reply without its question, so 14 stay
    assert_equal 14, texts(robot).size
    assert_equal "q14", texts(robot).first
  end

  def test_front_matter_compaction_applies_through_the_skills_path
    robot = build_robot(name: "bot", template: :compaction_test, skills: [:skill_b_test])
    assert_equal :truncate, robot.config.compact_strategy
  end

  def test_constructor_config_beats_front_matter_compaction
    robot = build_robot(name: "bot", template: :compaction_test,
                        config: RobotLab::RunConfig.new(compact_at_messages: 99, compact_strategy: :summarize))

    assert_equal 99, robot.config.compact_at_messages
    assert_equal :summarize, robot.config.compact_strategy
    assert_equal({ max_messages: 15 }, robot.config.compact_options)
  end

  def test_effective_config_lists_the_compaction_fields
    robot = robot_with_history(turns: 0, compact_at_tokens: 500, compact_strategy: :truncate,
                               compact_options: { max_tokens: 100 })

    assert_equal 500, robot.effective_config[:compact_at_tokens]
    assert_equal :truncate, robot.effective_config[:compact_strategy]
    assert_equal({ max_tokens: 100 }, robot.effective_config[:compact_options])
  end

  def test_context_window_size_falls_back_when_the_model_is_unknown
    robot = robot_with_history(turns: 0)
    robot.define_singleton_method(:model) { raise "registry unavailable" }
    assert_equal RobotLab::CompactionPlan::DEFAULT_CONTEXT_WINDOW, robot.send(:context_window_size)
  end
end
