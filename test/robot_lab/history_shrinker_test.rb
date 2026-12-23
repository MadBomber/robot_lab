# frozen_string_literal: true

require "test_helper"
require_relative "../support/history_fixtures"

class RobotLab::HistoryShrinkerTest < Minitest::Test
  include HistoryFixtures

  Shrinker = RobotLab::HistoryShrinker

  def test_normalize_strategy_accepts_symbols_and_strings
    assert_equal :truncate, Shrinker.normalize_strategy(:truncate)
    assert_equal :summarize, Shrinker.normalize_strategy("summarize")
    assert_equal :compress, Shrinker.normalize_strategy(:compress)
  end

  def test_normalize_strategy_rejects_unknown_values
    [:shred, "nope", nil, 3].each do |bad|
      error = assert_raises(ArgumentError) { Shrinker.normalize_strategy(bad) }
      assert_match(/Unknown shrink strategy/, error.message)
      assert_match(/:compress, :truncate, :summarize/, error.message)
    end
  end

  def test_truncate_reports_its_strategy
    result = Shrinker.call(conversation(4), strategy: :truncate, max_messages: 2)
    assert_equal :truncate, result.strategy
    assert_equal ["You are helpful.", "q4", "a4"], contents(result.messages)
  end

  def test_summarize_with_a_summarizer
    result = Shrinker.call(conversation(4), strategy: "summarize", keep_turns: 1, summarizer: ->(_t) { "gist" })
    assert_equal :summarize, result.strategy
    assert_equal ["You are helpful.", "gist", "q4", "a4"], contents(result.messages)
  end

  def test_summarize_without_a_summarizer_falls_back_to_truncate_with_a_warning
    result = nil
    log = capture_log { result = Shrinker.call(conversation(5), strategy: :summarize, keep_turns: 2) }

    assert_equal :truncate, result.strategy
    assert_equal ["You are helpful.", "q4", "a4", "q5", "a5"], contents(result.messages)
    assert_match(/:summarize needs a summarizer.*falling back to :truncate/, log)
  end

  def test_summarize_fallback_uses_the_default_keep_turns
    result = capture_result { Shrinker.call(conversation(6), strategy: :summarize) }
    assert_equal 1 + (RobotLab::HistorySummarizer::DEFAULT_KEEP_TURNS * 2), result.messages.size
  end

  def test_summarize_fallback_still_validates_keep_turns
    assert_raises(ArgumentError) { capture_result { Shrinker.call(conversation(3), strategy: :summarize, keep_turns: -1) } }
  end

  def test_compress_is_the_default_strategy_and_is_a_no_op_inside_the_recent_window
    history = conversation(2)
    result  = Shrinker.call(history)
    assert_equal :compress, result.strategy
    assert_same history, result.messages
  end

  def test_compress_passes_its_options_through
    assert_raises(ArgumentError) { Shrinker.call(conversation(2), strategy: :compress, keep_threshold: 0.1, drop_threshold: 0.5) }
  end

  def test_unknown_option_for_a_strategy_raises
    assert_raises(ArgumentError) { Shrinker.call(conversation(2), strategy: :truncate, recent_turns: 3) }
  end

  def test_truncate_and_summarize_work_without_the_classifier_gem_but_compress_does_not
    long = [system_msg] + (1..6).flat_map do |n|
      [user_msg("question number #{n} about ruby routing conventions"),
       assistant_msg("answer number #{n} about ruby routing conventions")]
    end

    without_classifier do
      assert_equal 3, Shrinker.call(long, strategy: :truncate, max_messages: 2).messages.size
      assert_equal 4, Shrinker.call(long, strategy: :summarize, keep_turns: 1, summarizer: ->(_t) { "gist" }).messages.size
      assert_raises(RobotLab::DependencyError) { Shrinker.call(long, strategy: :compress, recent_turns: 1) }
    end
  end

  private

  def capture_result
    result = nil
    capture_log { result = yield }
    result
  end
end
