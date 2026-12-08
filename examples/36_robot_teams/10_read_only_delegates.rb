#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 10: Test delegation without retraining first
#
# Before changing anything else, give the SAME lead cheaper, read-only
# helpers and measure what changes. This example runs one code-review task
# twice:
#
#   Arm A — the lead alone, with file-reading tools of its own
#   Arm B — the lead with no file tools, delegating reads to small helpers
#
# and compares the lead's bill, the workers' bill, and the two answers.
# One run proves nothing about quality; the point is the harness.
#
# Demonstrates:
#   - an A/B comparison with fresh robots per arm
#   - RobotLab::Delegate with read-only workers (they cannot edit anything)
#   - separating the lead's tokens from the total
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/10_read_only_delegates.rb

require_relative "team_common"

team_banner "Test delegation without retraining first",
            paper: "Does Training-Free Delegation Improve Cost Efficiency in Multi-Agent Software Engineering Systems?",
            idea:  "Give the same lead read-only helpers and measure cost and quality before retraining anything."

TASK = "Review config_loader.rb. List up to three real bugs, each with its line and a one-line fix."

REVIEW_PROMPT = "You are a senior Ruby reviewer. Be concise: at most three findings."

# Arm A: the lead reads files itself.
solo_tally = Tally.new
solo_lead  = RobotLab.build(**llm_opts(:large), name: "lead",
                                                system_prompt: "#{REVIEW_PROMPT} Read files with read_fixture.",
                                                local_tools: [ListFixtures, ReadFixture])
solo = timed_run(solo_lead, TASK, tally: solo_tally, tools: :inherit)

# Arm B: the lead delegates reading to read-only helpers.
team_tally = Tally.new
helpers = %w[reader checker].map do |name|
  RobotLab.build(**llm_opts(:small), name: name,
                                     description: "Reads files and quotes the lines asked for. Read-only.",
                                     system_prompt: "Use read_fixture. Quote lines with their numbers. No opinions.",
                                     local_tools: [ListFixtures, ReadFixture])
end
delegate  = RobotLab::Delegate.new(workers: helpers, max_calls: 4)
team_lead = RobotLab.build(**llm_opts(:large), name: "lead",
                                               system_prompt: "#{REVIEW_PROMPT} You cannot read files; " \
                                                              "ask a helper via the delegate tool.",
                                               local_tools: [delegate])
team = timed_run(team_lead, TASK, tally: team_tally, tools: :inherit)
team_tally.add_delegations(delegate)

say "Arm A — lead alone", clean_reply(solo.reply)
say "Arm B — lead + read-only helpers (#{delegate.call_count} delegation(s))", clean_reply(team.reply)

lead_tokens = ->(r) { r.input_tokens.to_i + r.output_tokens.to_i }

section "Comparison"
ROW = "  %<label>-28s %<alone>10s %<team>10s"

puts format(ROW, label: "", alone: "alone", team: "delegated")
puts format(ROW, label: "lead tokens", alone: lead_tokens.call(solo), team: lead_tokens.call(team))
puts format(ROW, label: "worker tokens", alone: 0, team: delegate.worker_input_tokens + delegate.worker_output_tokens)
puts format(ROW, label: "total tokens", alone: solo_tally.total_tokens, team: team_tally.total_tokens)
puts format(ROW, label: "lead seconds", alone: solo.duration.to_f.round(1), team: team.duration.to_f.round(1))
puts

puts <<~NOTE
  Read the two answers yourself: equal quality at a lower lead bill is the
  win the paper measured. Run it several times before drawing conclusions;
  a single run of a local model varies a lot.
NOTE
