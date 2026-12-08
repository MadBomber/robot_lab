#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 6: Give routine work to a smaller model
#
# The lead (the large model) owns the job: explain why a test fails. It does
# not read files itself. It has one tool, RobotLab::Delegate, and one worker,
# a scout running on the small model with read-only file tools. The lead's
# LLM decides when to send the scout to look at something, and uses what
# comes back to reach its own conclusion.
#
# Demonstrates:
#   - RobotLab::Delegate              — the lead's LLM chooses when to delegate
#   - a worker on a cheaper model     — llm_opts(:small)
#   - read-only worker tools          — ListFixtures / ReadFixture
#   - separate bills                  — lead tokens vs worker tokens
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/06_small_model_routine.rb

require_relative "team_common"

team_banner "Give routine work to a smaller model",
            paper: "Delegent: A Multi-Agent Harness That Reduces Cost without Sacrificing Performance",
            idea:  "The frontier model keeps the task; a smaller model inspects files on its behalf."

scout = RobotLab.build(
  **llm_opts(:small),
  name:          "scout",
  description:   "Reads files (source, tests, logs) and reports exactly what they contain. Cannot edit.",
  system_prompt: <<~PROMPT,
    You inspect files for a lead engineer. Use list_fixtures and read_fixture.
    Report facts: quote the relevant lines with their content. Do not diagnose
    or propose fixes; the lead decides.
  PROMPT
  local_tools:   [ListFixtures, ReadFixture]
)

delegate = RobotLab::Delegate.new(workers: [scout], max_calls: 4)

lead = RobotLab.build(
  **llm_opts(:large),
  name:          "lead",
  system_prompt: <<~PROMPT,
    You are the lead engineer. You cannot read files yourself: send the scout
    to read them with the delegate tool. Then give your diagnosis: the root
    cause, the exact line, and a one-line fix.
  PROMPT
  local_tools:   [delegate]
)

question = "CI is red on the ConfigLoader tests. Why does test_env_overrides_default fail?"
say "Question", question

tally  = Tally.new
result = timed_run(lead, question, tally: tally, tools: :inherit)
tally.add_delegations(delegate)

section "What the lead delegated"
delegate.records.each_with_index do |rec, i|
  puts "  #{i + 1}. [#{rec.worker}] #{rec.task.lines.first.strip}"
end
puts "  (none — the lead answered alone)" if delegate.records.empty?
puts

say "Lead's diagnosis", clean_reply(result.reply)

tally.report
puts <<~NOTE
  The lead's own bill is the "lead" row. In Delegent the saving is in that row:
  file contents land in the small model's context, and only the scout's short
  report lands in the lead's.
NOTE
