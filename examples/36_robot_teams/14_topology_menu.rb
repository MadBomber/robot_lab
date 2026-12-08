#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 14: Pick a communication pattern from a small menu
#
# Instead of designing a team for every task, keep a short menu of team
# shapes and pick one per task. Each shape carries a prior: how accurate it
# tends to be per task type, and what it costs relative to a single robot.
# A cheap classifier labels the task type; Ruby scores every shape as
# accuracy − λ·cost and runs the winner. Choosing is cheap and is timed
# separately from answering.
#
# Demonstrates:
#   - topologies as Ruby lambdas      — single, pipeline, parallel+aggregate, debate
#   - a static prior per task type     — accuracy and relative cost
#   - a cheap classifier + Ruby scoring to choose a topology
#   - selection time vs. answer time
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/14_topology_menu.rb

require_relative "team_common"

team_banner "Pick a communication pattern from a small menu",
            paper: "Codebook Agent: Amortized Topology Design for LLM Multi-Agent Systems",
            idea:  "Score a few known team shapes for expected accuracy and cost; run the best."

TASK_TYPES = %w[factual writing reasoning].freeze
LAMBDA     = 0.08 # accuracy points given up per unit of relative cost

# accuracy prior per task type, relative token cost (single robot = 1.0)
MENU = {
  single:   { cost: 1.0, accuracy: { "factual" => 0.85, "writing" => 0.70, "reasoning" => 0.55 } },
  pipeline: { cost: 2.0, accuracy: { "factual" => 0.86, "writing" => 0.85, "reasoning" => 0.62 } },
  parallel: { cost: 3.0, accuracy: { "factual" => 0.87, "writing" => 0.80, "reasoning" => 0.78 } },
  debate:   { cost: 4.0, accuracy: { "factual" => 0.86, "writing" => 0.75, "reasoning" => 0.82 } }
}.freeze

TALLY = Tally.new

def worker(name, prompt)
  RobotLab.build(**llm_opts, name: name, system_prompt: "#{prompt} Keep answers under 120 words.")
end

TOPOLOGIES = {
  single: lambda do |question|
    timed_run(worker("solo", "You answer questions."), question, tally: TALLY).reply
  end,

  pipeline: lambda do |question|
    draft = timed_run(worker("drafter", "You write a first draft."), question, tally: TALLY).reply
    timed_run(worker("editor", "You improve drafts: fix errors, tighten wording."),
              "Task: #{question}\n\nDraft:\n#{clean_reply(draft)}\n\nReturn the improved answer only.", tally: TALLY).reply
  end,

  parallel: lambda do |question|
    network = RobotLab.create_network(name: "parallel_drafts") do
      task :draft_a, worker("draft_a", "You answer carefully, step by step."), depends_on: :none
      task :draft_b, worker("draft_b", "You answer by checking each claim."), depends_on: :none
      task :aggregate,
           FanIn.new(inputs: %i[draft_a draft_b], **llm_opts, name: "aggregate",
                     system_prompt: "Merge the drafts into one best answer. Under 120 words."),
           depends_on: %i[draft_a draft_b]
    end
    result = network.run(message: question)
    %i[draft_a draft_b aggregate].each { |k| TALLY.add(result.context[k]) if result.context[k] }
    result.value.reply
  end,

  debate: lambda do |question|
    pro = worker("debater_a", "You argue for your answer and rebut objections.")
    con = worker("debater_b", "You challenge answers and propose better ones.")
    a = timed_run(pro, question, tally: TALLY).reply
    b = timed_run(con, "Task: #{question}\nProposed answer: #{clean_reply(a)}\nChallenge it and give yours.",
                  tally: TALLY).reply
    timed_run(pro, "Your opponent says:\n#{clean_reply(b)}\nGive your final answer to: #{question}", tally: TALLY).reply
  end
}.freeze

classifier = RobotLab.build(
  **llm_opts(:small),
  name:          "classifier",
  system_prompt: "Classify a task as one of: #{TASK_TYPES.join(', ')}. Reply ONLY with JSON: {\"type\": \"...\"}"
)

task = "A bat and a ball cost $1.10 in total. The bat costs $1.00 more than the ball. " \
       "How much does the ball cost? Explain briefly."
say "Task", task

# ── Selection (timed separately) ─────────────────────────────────────────────
classify_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
label = parse_json(timed_run(classifier, task, tally: TALLY).reply, fallback: {})["type"].to_s
label = "reasoning" unless TASK_TYPES.include?(label)
classify_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - classify_started) * 1000

score_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
scores = MENU.to_h { |name, prior| [name, prior[:accuracy][label] - (LAMBDA * prior[:cost])] }
choice = scores.max_by { |_, score| score }.first
score_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - score_started) * 1000

section "Scoring for task type: #{label}"
puts "  topology    accuracy   cost    score"
MENU.each do |name, prior|
  mark = name == choice ? "  ◀ chosen" : ""
  puts format("  %<t>-10s %<a>9.2f %<c>6.1f %<s>8.3f%<m>s",
              t: name, a: prior[:accuracy][label], c: prior[:cost], s: scores[name], m: mark)
end
puts
puts format("  classify (LLM): %<ms>8.0f ms", ms: classify_ms)
puts format("  score (Ruby):   %<ms>8.3f ms", ms: score_ms)
puts

# ── Answer ───────────────────────────────────────────────────────────────────
answer_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
answer = TOPOLOGIES.fetch(choice).call(task)
answer_s = Process.clock_gettime(Process::CLOCK_MONOTONIC) - answer_started

say "Answer (#{choice})", clean_reply(answer)
puts format("  answer time:    %<s>8.1f s", s: answer_s)
puts

TALLY.report
puts <<~NOTE
  Choosing a shape cost one cheap classifier call plus microseconds of Ruby.
  The priors here are hand-written; in Codebook Agent they are learned from
  past runs, and the menu is the handful of graphs that kept passing.
NOTE
