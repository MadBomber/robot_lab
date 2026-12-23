# frozen_string_literal: true

require "test_helper"
require_relative "../support/history_fixtures"

class RobotLab::HistorySummarizerTest < Minitest::Test
  include HistoryFixtures

  def setup
    @seen = []
    @summarizer = lambda do |text|
      @seen << text
      "SUMMARY ##{@seen.size}"
    end
  end

  def summarize(messages, keep_turns: 1, summarizer: @summarizer, **)
    RobotLab::HistorySummarizer.new(messages: messages, keep_turns: keep_turns, summarizer: summarizer, **).call
  end

  def test_replaces_old_turns_with_one_assistant_summary_before_the_recent_window
    result = summarize(conversation(4), keep_turns: 2)

    assert_equal ["You are helpful.", "SUMMARY #1", "q3", "a3", "q4", "a4"], contents(result)
    assert_equal :assistant, result[1].role
    assert_instance_of RobotLab::HistoryCompressor::SUMMARY_STRUCT, result[1]
    assert_equal 1, @seen.size
  end

  def test_summarizer_receives_a_role_labelled_transcript_of_the_old_turns
    summarize(conversation(3), keep_turns: 1)
    assert_equal "User: q1\nAssistant: a1\nUser: q2\nAssistant: a2", @seen.first
  end

  def test_pinned_messages_are_neither_summarized_nor_moved
    call    = tool_call_msg("looking up")
    answer  = tool_result_msg("r1")
    history = [system_msg, user_msg("q1"), call, answer, assistant_msg("a1"),
               user_msg("q2"), assistant_msg("a2")]

    result = summarize(history, keep_turns: 1)

    assert_equal [history[0], call, answer], result.first(3)
    assert_equal "SUMMARY #1", result[3].content
    assert_equal [history[5], history[6]], result.last(2)
    refute_includes @seen.first, "r1"
    refute_includes @seen.first, "looking up"
  end

  def test_nothing_old_enough_is_a_no_op_without_a_summarizer_call
    history = conversation(2)
    assert_same history, summarize(history, keep_turns: 2)
    assert_same history, summarize(history, keep_turns: 5)
    assert_empty @seen
  end

  def test_a_single_old_message_is_left_alone
    history = [system_msg, assistant_msg("greeting"), user_msg("q1"), assistant_msg("a1")]
    assert_same history, summarize(history, keep_turns: 1)
    assert_empty @seen
  end

  def test_repeated_summarization_keeps_a_single_rolling_summary
    first = summarize(conversation(3), keep_turns: 1)
    assert_equal ["You are helpful.", "SUMMARY #1", "q3", "a3"], contents(first)

    # Same history again: only the earlier summary is old, so nothing happens
    assert_same first, summarize(first, keep_turns: 1)
    assert_equal 1, @seen.size

    # One more turn ages out: the earlier summary is folded into the new one
    grown  = first + [user_msg("q4"), assistant_msg("a4")]
    second = summarize(grown, keep_turns: 1)

    assert_equal ["You are helpful.", "SUMMARY #2", "q4", "a4"], contents(second)
    assert_equal "Assistant: SUMMARY #1\nUser: q3\nAssistant: a3", @seen.last
  end

  def test_keep_turns_zero_summarizes_every_non_pinned_message
    result = summarize(conversation(2), keep_turns: 0)
    assert_equal ["You are helpful.", "SUMMARY #1"], contents(result)
  end

  def test_window_opens_on_a_user_message_even_with_uneven_turns
    history = [user_msg("q1"), assistant_msg("a1"), user_msg("q2"), assistant_msg("a2a"),
               assistant_msg("a2b"), user_msg("q3"), assistant_msg("a3")]
    result = summarize(history, keep_turns: 2)
    assert_equal ["SUMMARY #1", "q2", "a2a", "a2b", "q3", "a3"], contents(result)
  end

  def test_content_without_text_is_left_out_of_the_transcript
    history = [user_msg(42), assistant_msg("a1"), user_msg("q2"), assistant_msg("a2")]
    summarize(history, keep_turns: 1)
    assert_equal "Assistant: a1", @seen.first
  end

  def test_attachments_are_named_in_the_transcript
    file    = RubyLLM::Attachment.new(StringIO.new("data"), filename: "plan.txt")
    history = [RubyLLM::Message.new(role: :user, content: "see this", attachments: [file]), assistant_msg("a1"),
               RubyLLM::Message.new(role: :user, content: "", attachments: [file]), assistant_msg("a2"),
               user_msg("q3"), assistant_msg("a3")]
    summarize(history, keep_turns: 1)

    assert_equal "User: see this [attachments: plan.txt]\nAssistant: a1\nUser: [attachments: plan.txt]\nAssistant: a2",
                 @seen.first
  end

  def test_min_messages_waits_until_enough_messages_have_aged_out
    history = conversation(3) # 4 messages older than the last turn
    assert_same history, summarize(history, keep_turns: 1, min_messages: 5)
    assert_empty @seen

    assert_equal ["You are helpful.", "SUMMARY #1", "q3", "a3"],
                 contents(summarize(history, keep_turns: 1, min_messages: 4))
  end

  def test_rejects_invalid_min_messages
    assert_raises(ArgumentError) { summarize(conversation(3), min_messages: -1) }
  end

  def test_blank_or_nil_summary_leaves_history_unchanged_and_warns
    history = conversation(3)
    [nil, "", "   \n"].each do |blank|
      log = capture_log { assert_same history, summarize(history, summarizer: ->(_text) { blank }) }
      assert_match(/summarizer returned no text/, log)
    end
  end

  def test_non_string_summary_is_converted_with_to_s
    result = summarize(conversation(3), summarizer: ->(_text) { 42 })
    assert_equal "42", result[1].content
  end

  def test_summarizer_error_propagates
    history = conversation(3)
    error = assert_raises(RuntimeError) { summarize(history, summarizer: ->(_text) { raise "llm down" }) }
    assert_equal "llm down", error.message
  end

  def test_does_not_mutate_the_input
    history = conversation(3)
    before  = history.dup
    summarize(history)
    assert_equal before, history
  end

  def test_requires_a_callable_summarizer
    assert_raises(ArgumentError) { summarize(conversation(3), summarizer: nil) }
    assert_raises(ArgumentError) { summarize(conversation(3), summarizer: "not callable") }
  end

  def test_rejects_invalid_keep_turns
    assert_raises(ArgumentError) { summarize(conversation(3), keep_turns: -1) }
    assert_raises(ArgumentError) { summarize(conversation(3), keep_turns: 1.5) }
  end

  def test_shares_the_pinned_message_logic
    assert_includes RobotLab::HistorySummarizer.ancestors, RobotLab::HistoryMessages
  end

  def test_works_without_the_classifier_gem
    without_classifier do
      assert_equal ["You are helpful.", "SUMMARY #1", "q3", "a3"], contents(summarize(conversation(3)))
    end
  end
end
