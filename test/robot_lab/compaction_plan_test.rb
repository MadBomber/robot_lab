# frozen_string_literal: true

require "test_helper"
require_relative "../support/history_fixtures"

class RobotLab::CompactionPlanTest < Minitest::Test
  include HistoryFixtures

  Plan = RobotLab::CompactionPlan

  def plan_for(messages = conversation(3), window: 1_000, **fields)
    @window_lookups = 0
    lookup = lambda do
      @window_lookups += 1
      window
    end
    Plan.for(config: RobotLab::RunConfig.new(**fields), messages: messages, context_window: lookup)
  end

  # ── enabling ─────────────────────────────────────────────────

  def test_nothing_configured_means_no_plan
    assert_nil plan_for
    assert_equal 0, @window_lookups
  end

  def test_empty_history_never_compacts
    assert_nil plan_for([], auto_compact: :context_window, compact_threshold: 0.0, compact_at_messages: 1)
    assert_nil plan_for([], auto_compact: ->(_robot) {})
  end

  def test_a_threshold_alone_enables_auto_compaction
    plan = plan_for(compact_at_messages: 5)
    assert_equal :messages, plan.trigger
    assert_equal 0, @window_lookups
  end

  def test_auto_compact_none_disables_every_trigger
    assert_nil plan_for(auto_compact: :none, compact_at_messages: 1, compact_at_tokens: 1)
  end

  def test_unknown_auto_compact_value_arms_nothing
    assert_nil plan_for(auto_compact: :sometimes)
  end

  def test_proc_owns_the_decision_and_ignores_the_compact_fields
    received = nil
    plan = plan_for(auto_compact: ->(robot) { received = robot }, compact_at_messages: 1, compact_strategy: :truncate)

    assert plan.custom?
    assert_equal :custom, plan.trigger
    assert_equal :custom, plan.strategy
    assert_equal({}, plan.options)
    plan.call_custom(:the_robot)
    assert_equal :the_robot, received
  end

  # ── triggers ─────────────────────────────────────────────────

  def test_message_trigger_fires_only_above_the_limit
    assert_nil plan_for(conversation(3), compact_at_messages: 7)
    assert_equal :messages, plan_for(conversation(3), compact_at_messages: 6).trigger
  end

  def test_token_trigger_fires_only_above_the_limit
    history = [user_msg("x" * 400)] # 100 estimated tokens
    assert_nil plan_for(history, compact_at_tokens: 100)
    assert_equal :tokens, plan_for(history, compact_at_tokens: 99).trigger
  end

  def test_context_window_trigger_uses_threshold_fraction_of_the_window
    history = [user_msg("x" * 400)] # 100 estimated tokens
    assert_nil plan_for(history, window: 1_000, auto_compact: :context_window)
    assert_equal :context_window, plan_for(history, window: 125, auto_compact: :context_window).trigger
    assert_equal :context_window,
                 plan_for(history, window: 1_000, auto_compact: :context_window, compact_threshold: 0.1).trigger
    assert_equal 1, @window_lookups
  end

  def test_context_window_trigger_needs_auto_compact_context_window
    assert_nil plan_for([user_msg("x" * 400)], window: 10, compact_threshold: 0.1)
    assert_equal 0, @window_lookups
  end

  def test_first_fired_trigger_wins_in_messages_tokens_window_order
    history = conversation(3) + [user_msg("x" * 400)]
    all = { auto_compact: :context_window, compact_threshold: 0.0, compact_at_messages: 1, compact_at_tokens: 1 }

    assert_equal :messages, plan_for(history, **all).trigger
    assert_equal :tokens, plan_for(history, **all, compact_at_messages: 100).trigger
    assert_equal :context_window, plan_for(history, **all, compact_at_messages: 100, compact_at_tokens: 9_999).trigger
  end

  def test_context_window_plan_is_not_custom
    refute plan_for(auto_compact: :context_window, compact_threshold: 0.0).custom?
  end

  # ── strategy and options ─────────────────────────────────────

  def test_default_strategy_is_compress_with_no_options
    plan = plan_for(auto_compact: :context_window, compact_threshold: 0.0)
    assert_equal :compress, plan.strategy
    assert_equal({}, plan.options)
  end

  def test_configured_strategy_and_options_are_passed_through
    plan = plan_for(compact_at_messages: 2, compact_strategy: :summarize, compact_options: { keep_turns: 4 })
    assert_equal :summarize, plan.strategy
    assert_equal({ keep_turns: 4 }, plan.options)
  end

  def test_truncate_without_a_target_gets_half_the_fired_limit
    assert_equal({ max_messages: 2 }, plan_for(compact_at_messages: 5, compact_strategy: :truncate).options)

    history = [user_msg("x" * 400)]
    assert_equal({ max_tokens: 25 }, plan_for(history, compact_at_tokens: 50, compact_strategy: :truncate).options)
    assert_equal({ max_tokens: 40 },
                 plan_for(history, window: 100, auto_compact: :context_window, compact_strategy: :truncate).options)
  end

  def test_truncate_with_an_explicit_target_is_left_alone
    plan = plan_for(compact_at_messages: 5, compact_strategy: :truncate, compact_options: { max_tokens: 9 })
    assert_equal({ max_tokens: 9 }, plan.options)
  end

  def test_default_target_does_not_mutate_the_configured_options
    config = RobotLab::RunConfig.new(compact_at_messages: 5, compact_strategy: :truncate, compact_options: {})
    Plan.for(config: config, messages: conversation(3), context_window: -> { 1 })
    assert_equal({}, config.compact_options)
  end

  # ── normalize ────────────────────────────────────────────────

  def test_normalize_coerces_yaml_strings
    assert_equal :context_window, Plan.normalize(:auto_compact, "context_window")
    assert_equal :truncate, Plan.normalize(:compact_strategy, "truncate")
    assert_equal({ max_messages: 15 }, Plan.normalize(:compact_options, { "max_messages" => 15 }))
  end

  def test_normalize_leaves_other_values_alone
    callable = ->(_robot) {}
    assert_same callable, Plan.normalize(:auto_compact, callable)
    assert_equal :none, Plan.normalize(:auto_compact, :none)
    assert_in_delta 0.5, Plan.normalize(:compact_threshold, 0.5)
    assert_equal "gpt-4", Plan.normalize(:model, "gpt-4")
    assert_equal 12, Plan.normalize(:compact_at_messages, 12)
  end

  def test_normalize_rejects_bad_values
    assert_raises(ArgumentError) { Plan.normalize(:compact_strategy, :shred) }
    assert_raises(ArgumentError) { Plan.normalize(:compact_at_messages, 0) }
    assert_raises(ArgumentError) { Plan.normalize(:compact_at_messages, -3) }
    assert_raises(ArgumentError) { Plan.normalize(:compact_at_tokens, 1.5) }
    assert_raises(ArgumentError) { Plan.normalize(:compact_at_tokens, "100") }
    assert_raises(ArgumentError) { Plan.normalize(:compact_options, 5) }
  end
end
