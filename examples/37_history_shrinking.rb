#!/usr/bin/env ruby
# frozen_string_literal: true

# Example 37: History Shrinking — Truncate, Summarize, and Auto-Compaction
#
# Drives RobotLab::HistoryShrinker (the strategy dispatcher behind
# Robot#shrink_history) over a synthetic transcript, so each strategy's
# decisions are visible without spending any tokens. Neither strategy shown
# here needs the optional 'classifier' gem.
#
# Demonstrates:
#   - strategy: :truncate with max_messages: / max_tokens:
#   - pinned messages (system, tool call + tool result) surviving every strategy
#   - the turn-boundary rule: the kept window always starts on a user message
#   - strategy: :summarize with keep_turns: and a summarizer lambda
#   - :summarize without a summarizer falling back to :truncate
#   - RobotLab::CompactionPlan — which trigger fires for a RunConfig
#
# The summarizer below is a plain lambda. On a live robot it would be a call
# to a second, cheaper robot; the final section shows that form.
#
# Usage:
#   ruby examples/37_history_shrinking.rb   # no LLM calls

require_relative "common"

# The strategies read only role, content and tool_calls, so a small Struct
# stands in for RubyLLM::Message and keeps the fixture readable.
FakeMsg = Struct.new(:role, :content, :tool_calls)

def fake(role, content, tool_calls = nil)
  FakeMsg.new(role.to_sym, content, tool_calls)
end

def show(title, messages)
  tokens = RobotLab::HistoryMessages.estimate_tokens(messages)
  lines  = messages.map do |m|
    pin = RobotLab::HistoryMessages.pinned_message?(m) ? "pinned" : "      "
    format("  %-6<pin>s %-9<role>s %<text>s", pin: pin, role: m.role, text: m.content.to_s[0, 60])
  end
  puts <<~TEXT
    #{title}  (#{messages.size} messages, ~#{tokens} tokens)
    #{lines.join("\n")}

  TEXT
end

banner "History Shrinking"

history = [
  fake(:system,    "You are a concise travel assistant."),
  fake(:user,      "I want to plan a week in Portugal in May."),
  fake(:assistant, "Lisbon for three nights, then Porto for three, with a day in Sintra."),
  fake(:user,      "What will the weather be like?"),
  fake(:assistant, "Checking the forecast.", { "call_1" => :weather_lookup }),
  fake(:tool,      '{"lisbon":"22C sunny","porto":"19C showers"}'),
  fake(:assistant, "Lisbon about 22C and sunny; Porto about 19C with showers."),
  fake(:user,      "Which train should I take from Lisbon to Porto?"),
  fake(:assistant, "The Alfa Pendular from Santa Apolonia takes just under three hours."),
  fake(:user,      "And how do I get to Sintra?"),
  fake(:assistant, "A suburban train from Rossio station, about forty minutes each way.")
]

show "Original history", history

# ---------------------------------------------------------------------------
section "strategy: :truncate, max_messages: 4"
# ---------------------------------------------------------------------------
puts "Keeps the 4 newest non-pinned messages. The system message and the tool"
puts "call/result pair are pinned, so they stay where they were."
puts
result = RobotLab::HistoryShrinker.call(history, strategy: :truncate, max_messages: 4)
show "Truncated", result.messages

# ---------------------------------------------------------------------------
section "strategy: :truncate, max_messages: 3  (turn boundary)"
# ---------------------------------------------------------------------------
puts "The 3 newest would start with an assistant reply whose question was"
puts "dropped. That orphan goes too, so the window opens on a user message."
puts
result = RobotLab::HistoryShrinker.call(history, strategy: :truncate, max_messages: 3)
show "Truncated", result.messages

# ---------------------------------------------------------------------------
section "strategy: :truncate, max_tokens: 60"
# ---------------------------------------------------------------------------
puts "Budget for the whole result (characters / 4), pinned messages included."
puts
result = RobotLab::HistoryShrinker.call(history, strategy: :truncate, max_tokens: 60)
show "Truncated", result.messages

# ---------------------------------------------------------------------------
section "strategy: :summarize, keep_turns: 1"
# ---------------------------------------------------------------------------
puts "Everything older than the last turn becomes ONE assistant summary."
puts "The summarizer receives this transcript:"
puts

summarizer = lambda do |text|
  puts text.gsub(/^/, "    | ")
  puts
  "Earlier: planning a May week in Portugal (Lisbon, Porto, Sintra); weather and the Lisbon-Porto train covered."
end

result = RobotLab::HistoryShrinker.call(history, strategy: :summarize, keep_turns: 1, summarizer: summarizer)
show "Summarized", result.messages

# ---------------------------------------------------------------------------
section "strategy: :summarize without a summarizer"
# ---------------------------------------------------------------------------
puts "Falls back to :truncate (keeping keep_turns * 2 messages) and logs a"
puts "warning. The result reports the strategy that actually ran."
puts
result = RobotLab::HistoryShrinker.call(history, strategy: :summarize, keep_turns: 1)
puts "  result.strategy => #{result.strategy.inspect}"
puts
show "Fallback result", result.messages

# ---------------------------------------------------------------------------
section "Auto-compaction: which trigger fires?"
# ---------------------------------------------------------------------------
puts "CompactionPlan is the decision Robot#run makes before each LLM call."
puts

configs = {
  "nothing configured"                       => {},
  "compact_at_messages: 8, :truncate"        => { compact_at_messages: 8, compact_strategy: :truncate },
  "compact_at_tokens: 50, :truncate"         => { compact_at_tokens: 50, compact_strategy: :truncate },
  "auto_compact: :none, compact_at_messages" => { auto_compact: :none, compact_at_messages: 8 }
}

configs.each do |label, fields|
  plan = RobotLab::CompactionPlan.for(
    config:         RobotLab::RunConfig.new(**fields),
    messages:       history,
    context_window: -> { 200_000 }
  )
  outcome = plan ? "fires on :#{plan.trigger} -> #{plan.strategy} #{plan.options}" : "no compaction"
  puts format("  %-42<label>s %<outcome>s", label: label, outcome: outcome)
end
puts

# ---------------------------------------------------------------------------
section "On a live robot"
# ---------------------------------------------------------------------------
puts "The same strategies applied in place, manually or before each run."
show_code <<~RUBY
  # Manual
  robot.shrink_history(strategy: :truncate, max_messages: 20)
  robot.shrink_history(strategy: :summarize, keep_turns: 5,
                       summarizer: ->(text) { summarizer_bot.run("Summarize: \#{text}").reply })

  # Automatic: truncate to 20 messages whenever the history passes 40
  robot = RobotLab.build(
    name:   "analyst",
    config: RobotLab::RunConfig.new(
      compact_at_messages: 40,
      compact_strategy:    :truncate,
      compact_options:     { max_messages: 20 }
    )
  )
RUBY

puts "Done."
