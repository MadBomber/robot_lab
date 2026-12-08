#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 18: Improve the research plan and the researchers together
#
# A small research loop with three parts:
#   - executor     plain Ruby, fixed: scores a pair of parameters (x, y)
#                  against a function the robots never see
#   - coordinator  decides how to split each round's experiment budget
#                  between two research directions
#   - scientist    turns that allocation into concrete (x, y) guesses
#
# After every round the results update BOTH the coordinator's notes (which
# direction is paying off) and the scientist's notes (which guesses worked),
# and those notes are carried into their next prompts. The executor never
# changes, so any improvement comes from the planning, not the measurement.
#
# Demonstrates:
#   - a fixed, deterministic executor in Ruby
#   - two robots whose prompts carry their own evolving notes
#   - allocation → hypotheses → results → updated notes, per round
#   - best score per round
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/18_coevolving_research.rb

require_relative "team_common"

team_banner "Improve the research plan and the researchers together",
            paper: "MELD: Recursive Self-Improvement via Hierarchical Coordination for Scientific Discovery",
            idea:  "Experiment results update both how the coordinator allocates and how the scientist plans."

ROUNDS = 3
BUDGET = 4 # experiments per round

DIRECTIONS = {
  "low_x"  => "x in [0, 5]",
  "high_x" => "x in [5, 10]"
}.freeze

# The hidden objective. The robots only see the scores it returns.
# Peak 100 at x = 7.0, y = 3.0; y range [0, 10].
#
# @param x [Numeric]
# @param y [Numeric]
# @return [Float]
def run_experiment(x, y)
  x = x.to_f.clamp(0.0, 10.0)
  y = y.to_f.clamp(0.0, 10.0)
  (100.0 - (4.0 * ((x - 7.0)**2)) - (3.0 * ((y - 3.0)**2))).round(2)
end

coordinator = RobotLab.build(
  **llm_opts(:small),
  name:          "coordinator",
  system_prompt: "You allocate an experiment budget between research directions to find the highest score. " \
                 "Reply ONLY with JSON."
)

scientist = RobotLab.build(
  **llm_opts(:small),
  name:          "scientist",
  system_prompt: "You propose experiments as parameter pairs (x, y), each in [0, 10], to maximize a score. " \
                 "Reply ONLY with JSON."
)

# Fallback allocation when the coordinator's reply doesn't parse: split evenly.
#
# @param raw [Object]
# @return [Hash{String=>Integer}]
def normalize_allocation(raw)
  counts = DIRECTIONS.keys.to_h { [it, Integer(raw.is_a?(Hash) ? raw[it] || 0 : 0, exception: false) || 0] }
  counts = DIRECTIONS.keys.to_h { [it, BUDGET / DIRECTIONS.size] } if counts.values.sum <= 0
  counts.transform_values { it.clamp(0, BUDGET) }
end

# Coordinator: split this round's budget between the directions.
#
# @return [Hash{String=>Integer}]
def allocate(coordinator, notes, tally)
  prompt = <<~PROMPT
    Directions: #{DIRECTIONS.map { |k, v| "#{k} (#{v})" }.join(', ')}.
    Budget this round: #{BUDGET} experiments.
    Your notes from earlier rounds:
    #{notes.empty? ? '(none yet)' : notes.join("\n")}
    Reply as JSON: {"low_x": n, "high_x": n, "why": "short reason"} with n summing to #{BUDGET}.
  PROMPT
  plan       = parse_json(timed_run(coordinator, prompt, tally: tally).reply, fallback: {})
  allocation = normalize_allocation(plan)
  why        = plan.is_a?(Hash) && plan["why"] ? plan["why"] : "even split"
  puts "  coordinator: #{allocation.map { |k, v| "#{k}=#{v}" }.join(', ')} — #{why}"
  allocation
end

# Scientist: turn an allocation into concrete (x, y) experiments.
#
# @return [Array<Hash>]
def propose(scientist, allocation, notes, tally)
  prompt = <<~PROMPT
    Allocation: #{allocation.map { |k, v| "#{v} experiment(s) in #{k} (#{DIRECTIONS[k]})" }.join('; ')}.
    Your notes from earlier rounds:
    #{notes.empty? ? '(none yet)' : notes.join("\n")}
    Reply as JSON: {"experiments": [{"direction": "low_x|high_x", "x": n, "y": n}, ...]}
  PROMPT
  proposed    = parse_json(timed_run(scientist, prompt, tally: tally).reply, fallback: {})
  experiments = Array(proposed.is_a?(Hash) ? proposed["experiments"] : nil).grep(Hash).first(BUDGET)
  experiments.empty? ? [{ "direction" => "low_x", "x" => 2.5, "y" => 5 }] : experiments
end

# Executor: score each experiment with the fixed function.
#
# @return [Array<Array(Hash, Float)>]
def run_experiments(experiments)
  experiments.map do |exp|
    score = run_experiment(exp["x"], exp["y"])
    puts format("  %<dir>-7s x=%<x>-5s y=%<y>-5s → %<score>7.2f",
                dir: exp["direction"], x: exp["x"], y: exp["y"], score: score)
    [exp, score]
  end
end

# One-line note for the coordinator: which direction paid off.
def coordinator_note(round, results)
  by_direction = results.group_by { |exp, _| exp["direction"].to_s }
  summary = by_direction.map { |dir, rs| "#{dir}: best #{rs.map(&:last).max} over #{rs.size} run(s)" }
  "Round #{round}: #{summary.join('; ')}."
end

# One-line note for the scientist: which guesses scored what.
def scientist_note(round, results)
  best_exp, best_score = results.max_by(&:last)
  tried = results.map { |e, s| "(#{e['x']},#{e['y']})=#{s}" }.join(" ")
  "Round #{round}: best so far x=#{best_exp['x']}, y=#{best_exp['y']} scored #{best_score}; tried #{tried}."
end

coordinator_notes = []
scientist_notes   = []
best_per_round    = []
tally             = Tally.new

1.upto(ROUNDS) do |round|
  section "Round #{round}"
  allocation  = allocate(coordinator, coordinator_notes, tally)
  experiments = propose(scientist, allocation, scientist_notes, tally)
  results     = run_experiments(experiments)

  coordinator_notes << coordinator_note(round, results)
  scientist_notes   << scientist_note(round, results)
  best_per_round    << [round, *results.max_by(&:last)]
end

section "Best score per round"
best_per_round.each do |round, exp, score|
  puts format("  round %<round>d  %<score>7.2f  at x=%<x>s, y=%<y>s (%<dir>s)",
              round: round, score: score, x: exp["x"], y: exp["y"], dir: exp["direction"])
end
puts "  (the optimum is 100.0, unknown to the robots)"
puts

tally.report
puts <<~NOTE
  The executor is the same function every round. What changes is the
  coordinator's allocation (from its notes on which direction pays off) and
  the scientist's guesses (from its notes on what scored well). MELD learns
  both levels during the search; here the "learning" is notes in the prompt.
NOTE
