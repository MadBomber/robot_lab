#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 1: Change the org chart halfway through the task
#
# The team's shape changes with the phase of the work:
#
#   Phase 1 — explore:  three ideators work ALONE, in parallel, each proposing
#                       an approach to the puzzle (async Robot#delegate).
#   Phase 2 — develop:  the ideators are dismissed; a solver + checker PAIR
#                       works the most promising idea into an answer.
#   Phase 3 — judge:    a judge who was on neither team accepts or rejects.
#                       A rejection sends the pair back to the next idea.
#
# Demonstrates:
#   - async fan-out with Robot#delegate(async: true) + DelegationFuture#value
#   - a different team per phase, built from plain robots
#   - an external judge whose verdict (JSON) drives a retry loop
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/01_dynamic_org_chart.rb

require_relative "team_common"

team_banner "Change the org chart halfway through the task",
            paper: "Agent Management Science",
            idea:  "Independent ideas first, small teams to test them, and a separate judge."

PUZZLE = <<~TEXT.strip
  A farmer has chickens and cows. Together they have 30 heads and 74 legs.
  How many cows are there?
TEXT
MAX_ATTEMPTS     = 3
DELEGATE_TIMEOUT = Integer(ENV.fetch("DELEGATION_TIMEOUT", "600"))

tally = Tally.new
say "Puzzle", PUZZLE

# Prints the current org chart for a phase.
#
# @param phase [String]
# @param members [Array<String>]
def org_chart(phase, members)
  puts "#{ExOut::DIM}  org chart → #{phase}: #{members.join(' | ')}#{ExOut::RESET}"
  puts
end

# ── Phase 1: independent ideators ────────────────────────────────────────────
section "Phase 1: explore (independent ideators)"

coordinator = RobotLab.build(**llm_opts(:small), name: "coordinator", system_prompt: "You coordinate.")
ideators = %w[algebraist enumerator visualizer].map do |style|
  RobotLab.build(
    **llm_opts(:small),
    name:          style,
    system_prompt: "You are the #{style}. Propose ONE approach to the puzzle in two sentences, " \
                   "in your own style. Do not compute the final answer."
  )
end
org_chart("explore", ideators.map(&:name))

futures = ideators.map { coordinator.delegate(to: it, task: PUZZLE, async: true) }
ideas   = futures.map { tally.add(it.value(timeout: DELEGATE_TIMEOUT)) }
ideas.each { say "Idea from #{it.robot_name}", clean_reply(it.reply) }

# ── Phases 2 and 3: a pair develops, an outsider judges ──────────────────────
solver = RobotLab.build(
  **llm_opts(:small),
  name:          "solver",
  system_prompt: "Solve the puzzle using ONLY the approach you are given. Show brief working, end with 'Answer: N'."
)
checker = RobotLab.build(
  **llm_opts(:small),
  name:          "checker",
  system_prompt: "Check a worked solution step by step. Fix any arithmetic slip. End with 'Answer: N'."
)
judge = RobotLab.build(
  **llm_opts(:large),
  name:          "judge",
  system_prompt: 'You judge a proposed answer to a puzzle. Reply with JSON only: {"accept": true|false, "reason": "..."}'
)

accepted = nil
ideas.first(MAX_ATTEMPTS).each_with_index do |idea, attempt|
  section "Phase 2: develop idea #{attempt + 1} (pair)"
  org_chart("develop", %w[solver checker])

  worked  = timed_run(solver, "#{PUZZLE}\n\nApproach:\n#{clean_reply(idea.reply)}", tally: tally)
  checked = timed_run(checker, "#{PUZZLE}\n\nWorked solution:\n#{clean_reply(worked.reply)}", tally: tally)
  say "Pair's answer", clean_reply(checked.reply)

  section "Phase 3: judge (outside the team)"
  org_chart("judge", %w[judge])
  verdict_result = timed_run(judge, "Puzzle:\n#{PUZZLE}\n\nProposed solution:\n#{clean_reply(checked.reply)}",
                             tally: tally)
  verdict = parse_json(verdict_result.reply, fallback: { "accept" => false, "reason" => "unparseable verdict" })
  say "Verdict", "accept=#{verdict['accept']} — #{verdict['reason']}"

  if verdict["accept"] == true
    accepted = checked
    break
  end
  puts "  Rejected: back to the ideas, try the next one." if attempt + 1 < MAX_ATTEMPTS
end

section "Outcome"
puts accepted ? "  Accepted after the judge's review." : "  No idea survived #{MAX_ATTEMPTS} attempts."
puts "  (The correct answer is 7 cows.)"

tally.report
