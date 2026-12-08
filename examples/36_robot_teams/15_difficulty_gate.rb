#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 15: Save the full team for hard problems
#
# A team beats a single robot mostly on hard tasks, and costs several times
# as many tokens on every task. So gate it: a cheap classifier rates each
# task's difficulty. Easy tasks go to one small robot; hard tasks go to a
# three-robot network (planner → solver → checker). Each task gets its own
# Tally so the token gap is visible.
#
# Demonstrates:
#   - a difficulty classifier on the small model — JSON {difficulty, why}
#   - routing between a single robot and a network
#   - a sequential network: planner → solver → checker
#   - per-task cost comparison
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/15_difficulty_gate.rb

require_relative "team_common"

team_banner "Save the full team for hard problems",
            paper: "Learning How Much to Collaborate: Difficulty-Aware Topology Selection (DATS)",
            idea:  "Rate difficulty first; send only the hard tasks to the expensive team."

TASKS = [
  "Write a Ruby method that returns the sum of an array of integers.",
  "Write a Ruby method that, given meeting intervals [[start, end], ...], returns the minimum number " \
  "of rooms needed. Handle touching intervals (end == next start) as not overlapping."
].freeze

gate = RobotLab.build(
  **llm_opts(:small),
  name:          "gate",
  system_prompt: <<~PROMPT
    Rate how hard a coding task is for a single model to get fully right.
    "easy": routine, one obvious approach. "hard": edge cases, an algorithm, or
    easy-to-miss conditions. Reply ONLY with JSON: {"difficulty": "easy|hard", "why": "short reason"}
  PROMPT
)

solo = RobotLab.build(**llm_opts(:small), name: "solo",
                                          system_prompt: "You write correct, short Ruby. Code only, plus one line of explanation.")

def team_network
  planner = RobotLab.build(**llm_opts, name: "planner",
                                       system_prompt: "Plan the solution: approach, edge cases, test cases. Under 100 words. No code.")
  solver  = FanIn.new(inputs: %i[planner], **llm_opts, name: "solver",
                      system_prompt: "Implement the plan in short Ruby. Code only.")
  checker = FanIn.new(inputs: %i[planner solver], **llm_opts, name: "checker",
                      system_prompt: "Check the code against the plan's edge cases. Return corrected final code " \
                                     "and one line on what you changed.")

  RobotLab.create_network(name: "coding_team") do
    task :planner, planner, depends_on: :none
    task :solver,  solver,  depends_on: [:planner]
    task :checker, checker, depends_on: %i[planner solver]
  end
end

summary = []

TASKS.each_with_index do |task, i|
  section "Task #{i + 1}"
  say "Request", task
  tally = Tally.new

  verdict = parse_json(timed_run(gate, task, tally: tally).reply, fallback: {})
  level   = verdict["difficulty"].to_s == "hard" ? "hard" : "easy"
  puts "  gate: #{level} — #{verdict['why'] || '(no reason given)'}"
  puts

  if level == "easy"
    answer = timed_run(solo, task, tally: tally).reply
    route  = "single robot"
  else
    result = team_network.run(message: task)
    %i[planner solver checker].each { |k| tally.add(result.context[k]) if result.context[k] }
    answer = result.value.reply
    route  = "team (planner → solver → checker)"
  end

  say "Answer via #{route}", clean_reply(answer)
  tally.report "Cost of task #{i + 1}"
  summary << [i + 1, level, route, tally.total_tokens]
end

section "Summary"
summary.each do |n, level, route, tokens|
  puts format("  task %<n>d  %<level>-5s %<route>-36s %<tokens>7d tokens", n: n, level: level, route: route, tokens: tokens)
end
puts
puts <<~NOTE
  DATS found the full hierarchy gained 2.4 points on the easiest third of its
  coding tasks and 21.1 on the hardest third, at about ten times the tokens.
  The gate spends one small-model call to avoid paying that on easy work.
NOTE
