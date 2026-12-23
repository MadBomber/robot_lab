# frozen_string_literal: true

require "test_helper"
require_relative "../support/history_fixtures"

class RobotLab::TruncatorTest < Minitest::Test
  include HistoryFixtures

  def truncate(messages, **) = RobotLab::Truncator.new(messages: messages, **).call

  # ── max_messages ─────────────────────────────────────────────

  def test_keeps_the_newest_non_pinned_messages
    result = truncate(conversation(5), max_messages: 4)
    assert_equal ["You are helpful.", "q4", "a4", "q5", "a5"], contents(result)
  end

  def test_returns_the_same_array_when_nothing_has_to_go
    history = conversation(2)
    assert_same history, truncate(history, max_messages: 4)
    assert_same history, truncate(history, max_messages: 100)
  end

  def test_empty_history
    assert_equal [], truncate([], max_messages: 3)
  end

  def test_does_not_mutate_the_input
    history = conversation(4)
    before  = history.dup
    truncate(history, max_messages: 2)
    assert_equal before, history
  end

  def test_max_messages_counts_only_non_pinned_messages
    history = [system_msg, user_msg("q1"), tool_call_msg, tool_result_msg, assistant_msg("a1"),
               user_msg("q2"), assistant_msg("a2")]
    result = truncate(history, max_messages: 2)

    assert_equal(2, result.count { |m| !RobotLab::HistoryMessages.pinned_message?(m) })
    assert_equal 5, result.size
  end

  def test_max_messages_zero_keeps_only_pinned_messages
    history = [system_msg, user_msg("q1"), tool_call_msg, tool_result_msg, assistant_msg("a1")]
    assert_equal [history[0], history[2], history[3]], truncate(history, max_messages: 0)
  end

  # ── tool-call integrity and ordering ─────────────────────────

  def test_tool_call_and_its_results_survive_together_in_order
    call    = tool_call_msg("checking")
    result1 = tool_result_msg("r1")
    result2 = tool_result_msg("r2")
    history = [system_msg, user_msg("old"), call, result1, result2, assistant_msg("old answer"),
               user_msg("new"), assistant_msg("new answer")]

    result = truncate(history, max_messages: 2)

    assert_equal [history[0], call, result1, result2, history[6], history[7]], result
    assert_equal result.index(call) + 1, result.index(result1)
    assert_equal result.index(result1) + 1, result.index(result2)
  end

  def test_original_order_is_preserved_and_system_stays_first
    history = conversation(6)
    result  = truncate(history, max_messages: 6)

    assert_equal :system, result.first.role
    assert_equal(result, history.select { |m| result.include?(m) })
  end

  # ── turn boundary ────────────────────────────────────────────

  def test_window_never_starts_with_an_orphaned_assistant_reply
    # last 3 non-pinned would be [a4, q5, a5]: a4's question is gone, so a4 goes too
    result = truncate(conversation(5), max_messages: 3)
    assert_equal ["You are helpful.", "q5", "a5"], contents(result)
  end

  def test_window_with_no_user_message_is_kept_as_is
    result = truncate(conversation(3), max_messages: 1)
    assert_equal ["You are helpful.", "a3"], contents(result)
  end

  # ── max_tokens ───────────────────────────────────────────────

  def test_max_tokens_keeps_the_estimate_within_budget
    history = [system_msg("s" * 8)] + (1..6).flat_map { [user_msg("u" * 40), assistant_msg("a" * 40)] }
    result  = truncate(history, max_tokens: 50)

    assert_operator RobotLab::HistoryMessages.estimate_tokens(result), :<=, 50
    assert_equal 5, result.size
    assert_equal :user, result[1].role
  end

  def test_max_tokens_returns_same_array_when_already_within_budget
    history = conversation(3)
    assert_same history, truncate(history, max_tokens: 10_000)
  end

  def test_max_tokens_window_is_contiguous_from_the_end
    # the big message does not fit; older small ones are not pulled in around it
    history = [user_msg("tiny"), assistant_msg("x" * 400), user_msg("q"), assistant_msg("a")]
    result  = truncate(history, max_tokens: 10)
    assert_equal %w[q a], contents(result)
  end

  def test_pinned_messages_over_budget_drop_everything_else_and_stay
    history = [system_msg("s" * 400), user_msg("q1"), tool_call_msg, tool_result_msg("r" * 400),
               assistant_msg("a1")]
    result = truncate(history, max_tokens: 10)

    assert_equal [history[0], history[2], history[3]], result
    assert_operator RobotLab::HistoryMessages.estimate_tokens(result), :>, 10
  end

  def test_max_tokens_zero_keeps_only_pinned_messages
    assert_equal ["You are helpful."], contents(truncate(conversation(2), max_tokens: 0))
  end

  def test_both_limits_apply_and_the_stricter_wins
    history = conversation(5)
    assert_equal %w[q5 a5], contents(truncate(history, max_messages: 2, max_tokens: 10_000)).last(2)
    assert_equal 3, truncate(history, max_messages: 2, max_tokens: 10_000).size

    # 8 messages allowed, but only one 2-char turn fits beside the 16-char system message
    tight = truncate(history, max_messages: 8, max_tokens: 5)
    assert_equal ["You are helpful.", "q5", "a5"], contents(tight)
  end

  # ── keep_turns ───────────────────────────────────────────────

  def test_keep_turns_protects_the_newest_turns_when_pinned_messages_exceed_the_budget
    history = [user_msg("q1"), tool_call_msg, tool_result_msg("r" * 400), assistant_msg("a1"),
               user_msg("q2"), assistant_msg("a2")]
    result = truncate(history, max_tokens: 10, keep_turns: 1)

    assert_equal [history[1], history[2], history[4], history[5]], result
  end

  def test_keep_turns_is_a_floor_not_a_limit
    assert_equal ["You are helpful.", "q3", "a3", "q4", "a4"],
                 contents(truncate(conversation(4), max_messages: 4, keep_turns: 1))
    assert_equal ["You are helpful.", "q3", "a3", "q4", "a4"],
                 contents(truncate(conversation(4), max_messages: 0, keep_turns: 2))
  end

  def test_keep_turns_beyond_the_history_keeps_every_turn
    history = conversation(2)
    assert_same history, truncate(history, max_messages: 0, keep_turns: 5)
  end

  def test_keep_turns_without_any_user_message_protects_nothing
    assert_empty truncate([assistant_msg("a1"), assistant_msg("a2")], max_messages: 0, keep_turns: 1)
  end

  def test_rejects_invalid_keep_turns
    assert_raises(ArgumentError) { truncate(conversation(1), max_messages: 1, keep_turns: -1) }
    assert_raises(ArgumentError) { truncate(conversation(1), max_messages: 1, keep_turns: 1.5) }
  end

  # ── validation ───────────────────────────────────────────────

  def test_requires_at_least_one_limit
    error = assert_raises(ArgumentError) { truncate(conversation(1)) }
    assert_match(%r{max_messages: and/or max_tokens:}, error.message)
  end

  def test_rejects_negative_and_non_integer_limits
    assert_raises(ArgumentError) { truncate(conversation(1), max_messages: -1) }
    assert_raises(ArgumentError) { truncate(conversation(1), max_messages: 2.5) }
    assert_raises(ArgumentError) { truncate(conversation(1), max_tokens: -5) }
    assert_raises(ArgumentError) { truncate(conversation(1), max_tokens: "100") }
  end

  def test_shares_the_pinned_message_logic
    assert_includes RobotLab::Truncator.ancestors, RobotLab::HistoryMessages
  end

  # ── no optional dependency ───────────────────────────────────

  def test_works_without_the_classifier_gem
    without_classifier do
      assert_equal ["You are helpful.", "q3", "a3"], contents(truncate(conversation(3), max_messages: 2))
      assert_equal ["You are helpful."], contents(truncate(conversation(3), max_tokens: 4))
    end
  end
end
