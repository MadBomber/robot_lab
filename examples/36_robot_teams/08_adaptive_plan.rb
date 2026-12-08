#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 8: Let the plan change as results come in
#
# A fixed network decides the whole workflow up front. Here a planner robot
# decides only the NEXT step, after seeing what the workers found so far:
#
#   plan -> run the independent tasks concurrently -> add findings -> replan
#
# Findings are kept in an evidence list that survives replanning, so a dead
# end costs one round, not everything learned before it.
#
# Demonstrates:
#   - a planner that returns JSON {done, answer, next: [{worker, task}]}
#   - Robot#delegate(async: true) to run independent tasks concurrently
#   - an evidence list carried across rounds
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/08_adaptive_plan.rb

require_relative "team_common"

team_banner "Let the plan change as results come in",
            paper: "HTN-Orchestrate: A Hierarchical Task Network Framework for Multi-Agent Orchestration",
            idea:  "Start independent work at once; decide the dependent work only after its inputs arrive."

MAX_ROUNDS = 4
GOAL = "Find out why ConfigLoaderTest#test_env_overrides_default fails in CI, and name the fix."

WORKER_PROMPT = <<~PROMPT
  You inspect files with list_fixtures and read_fixture. Answer the task in
  at most five lines, quoting the relevant lines. Facts only.
PROMPT

# Each round gets fresh workers so their chats don't grow without bound.
# @param name [String]
# @return [RobotLab::Robot]
def build_worker(name)
  RobotLab.build(**llm_opts(:small), name: name, system_prompt: WORKER_PROMPT,
                                     local_tools: [ListFixtures, ReadFixture])
end

# Run one round's independent tasks concurrently and add their findings to
# +evidence+. A failed task is kept as a dead end rather than dropped.
def run_round(planner, steps, round, evidence, tally)
  futures = steps.each_with_index.map do |step, i|
    worker = build_worker("w#{round + 1}_#{i + 1}")
    [step, planner.delegate(to: worker, task: step["task"].to_s, async: true, tools: :inherit)]
  end

  futures.each do |step, future|
    result = future.value(timeout: Integer(ENV.fetch("DELEGATION_TIMEOUT", "600")))
    tally.add(result)
    evidence << "#{step['task']} => #{clean_reply(result.reply).tr("\n", ' ')[0, 400]}"
  rescue StandardError => e
    evidence << "#{step['task']} => dead end (#{e.class}); try another route."
  end
end

planner = RobotLab.build(
  **llm_opts(:large),
  name:          "planner",
  system_prompt: <<~PROMPT
    You plan an investigation one step at a time. Workers can list and read
    files (source, tests, CI logs). Given the goal and the evidence so far,
    reply with JSON only:
      {"done": false, "answer": null, "next": [{"worker": "w1", "task": "..."}]}
    Put tasks that do not depend on each other in the same "next" list (at
    most 3). When the evidence is enough, reply {"done": true, "answer": "...", "next": []}.
  PROMPT
)

tally    = Tally.new
evidence = []
answer   = nil

say "Goal", GOAL

MAX_ROUNDS.times do |round|
  planner.clear_messages
  findings = evidence.empty? ? "(none yet)" : evidence.map { "- #{it}" }.join("\n")
  prompt   = "Goal: #{GOAL}\n\nEvidence so far:\n#{findings}"
  plan     = parse_json(timed_run(planner, prompt, tally: tally).reply, fallback: {})

  if plan["done"]
    answer = plan["answer"]
    break
  end

  steps = Array(plan["next"]).first(3)
  if steps.empty?
    evidence << "Round #{round + 1}: planner produced no usable plan (kept prior evidence)."
    next
  end

  section "Round #{round + 1}: #{steps.size} task(s) in parallel"
  steps.each { puts "  - #{it['task']}" }
  puts

  run_round(planner, steps, round, evidence, tally)
end

section "Evidence collected"
evidence.each { puts wrap("- #{it}", indent: 2) }
puts

say "Answer", answer || "No conclusion within #{MAX_ROUNDS} rounds; the evidence above is what was learned."
tally.report
