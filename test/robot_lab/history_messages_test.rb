# frozen_string_literal: true

require "test_helper"
require_relative "../support/history_fixtures"

class RobotLab::HistoryMessagesTest < Minitest::Test
  include HistoryFixtures

  HM = RobotLab::HistoryMessages

  def test_system_and_tool_messages_are_pinned
    assert HM.pinned_message?(system_msg)
    assert HM.pinned_message?(msg(:tool, "result"))
    assert HM.pinned_message?(msg(:tool_result, "result"))
  end

  def test_assistant_with_tool_calls_is_pinned_even_with_text
    assert HM.pinned_message?(tool_call_msg("Let me look that up"))
  end

  def test_blank_assistant_is_pinned
    assert HM.pinned_message?(assistant_msg(nil))
    assert HM.pinned_message?(assistant_msg("   "))
  end

  def test_plain_user_and_assistant_messages_are_not_pinned
    refute HM.pinned_message?(user_msg("hello"))
    refute HM.pinned_message?(assistant_msg("hi there"))
    refute HM.pinned_message?(msg(:assistant, "text", {}))
  end

  def test_message_without_tool_calls_method_is_classified_by_role
    bare = Struct.new(:role, :content).new(:user, "hello")
    refute HM.pinned_message?(bare)
  end

  def test_extract_text_handles_strings_part_arrays_and_other_content
    assert_equal "plain", HM.extract_text(user_msg("plain"))
    assert_equal "a b", HM.extract_text(user_msg([{ text: "a" }, { "text" => "b" }, { image: "x" }]))
    assert_nil HM.extract_text(user_msg(42))
  end

  def test_estimate_tokens_is_total_characters_over_four
    assert_equal 0, HM.estimate_tokens([])
    assert_equal 2, HM.estimate_tokens([user_msg("abcd"), assistant_msg("efgh"), assistant_msg(nil)])
    assert_equal 1, HM.estimate_tokens([user_msg("abcdefg")])
  end

  def test_unpinned_indices_lists_only_removable_messages
    history = [system_msg, user_msg("q"), tool_call_msg, tool_result_msg, assistant_msg("a")]
    assert_equal [1, 4], HM.unpinned_indices(history)
  end

  def test_non_negative_integer_accepts_zero_and_positive
    assert_equal 0, HM.non_negative_integer!(:limit, 0)
    assert_equal 7, HM.non_negative_integer!(:limit, 7)
  end

  def test_non_negative_integer_rejects_everything_else
    [-1, 1.5, "3", nil].each do |bad|
      error = assert_raises(ArgumentError) { HM.non_negative_integer!(:limit, bad) }
      assert_match(/limit must be a non-negative Integer/, error.message)
    end
  end

  def test_including_the_module_gives_private_helpers
    host = Class.new { include RobotLab::HistoryMessages }.new
    assert host.private_methods.include?(:pinned_message?)
    assert host.send(:pinned_message?, system_msg)
  end

  def test_history_compressor_shares_the_pinned_logic
    assert_includes RobotLab::HistoryCompressor.ancestors, RobotLab::HistoryMessages
  end
end
