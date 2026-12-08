#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 7: Decide what to hand off from past runs
#
# Before handing anything off, look at how each model did on each KIND of
# work in earlier runs. Where the small model scored about as well as the
# large one, route that kind of task to the small model; where it fell
# short, keep it on the large one.
#
# The trace table below is invented for the demo: it stands in for numbers
# you would mine from your own audit logs (robot_lab-audit records every
# robot run with tokens and duration).
#
# Demonstrates:
#   - a routing policy derived from past-run data, not from guesses
#   - a cheap classifier robot labelling incoming work
#   - routing each task to llm_opts(:small) or llm_opts(:large)
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/07_partial_routing.rb

require_relative "team_common"

team_banner "Decide what to hand off from past runs",
            paper: "Partial Routing: Trace-Tuned Delegation for Resource-Efficient Agentic Workflows",
            idea:  "Past runs show which jobs the cheap model handles as well as the lead; route only those."

# Pass rates per task category from (imagined) earlier runs.
PAST_RUNS = {
  "markup"      => { small: 0.91, large: 0.93 },
  "env_setup"   => { small: 0.88, large: 0.90 },
  "backend"     => { small: 0.61, large: 0.84 },
  "verification" => { small: 0.55, large: 0.81 }
}.freeze

# Route to the small model when it is within this many points of the large one.
TOLERANCE = 0.05

# Rough relative cost of one call; the large model is assumed ~5x the small.
COST = { small: 1.0, large: 5.0 }.freeze

# @param category [String]
# @return [Symbol] :small or :large
def route_for(category)
  rates = PAST_RUNS[category]
  return :large unless rates # unknown work stays with the lead

  rates[:large] - rates[:small] <= TOLERANCE ? :small : :large
end

TASKS = [
  "Add a <nav> bar with Home, Docs and Blog links to the page header.",
  "Write a Dockerfile that installs Ruby 3.4 and runs bundle install.",
  "Fix the race condition when two requests update the same order total.",
  "Check that the refund endpoint rejects amounts larger than the original charge."
].freeze

classifier = RobotLab.build(
  **llm_opts(:small),
  name:          "classifier",
  system_prompt: <<~PROMPT
    Label a software task with exactly one category from this list:
    #{PAST_RUNS.keys.join(', ')}.
    Reply with the category word only.
  PROMPT
)

tally = Tally.new

section "Past-run trace (pass rates)"
PAST_RUNS.each do |category, rates|
  puts format("  %<cat>-13s small %<small>.2f  large %<large>.2f  -> %<route>s",
              cat: category, small: rates[:small], large: rates[:large], route: route_for(category))
end
puts

decisions = TASKS.map do |task|
  classifier.clear_messages
  reply    = timed_run(classifier, task, tally: tally).reply
  label    = clean_reply(reply).downcase[/#{PAST_RUNS.keys.join('|')}/] || "unknown"
  { task: task, category: label, route: route_for(label) }
end

section "Routing decisions"
decisions.each do |d|
  puts format("  %<route>-6s %<cat>-13s %<task>s", route: d[:route], cat: d[:category], task: d[:task][0, 46])
end
puts

# Do the work, on the routed model, with a short answer.
workers = {
  small: RobotLab.build(**llm_opts(:small), name: "small_worker",
                                            system_prompt: "Answer in at most three sentences."),
  large: RobotLab.build(**llm_opts(:large), name: "large_worker",
                                            system_prompt: "Answer in at most three sentences.")
}

section "Work"
decisions.each do |d|
  worker = workers.fetch(d[:route])
  worker.clear_messages
  result = timed_run(worker, d[:task], tally: tally)
  say "#{d[:route]} -> #{d[:task][0, 50]}", clean_reply(result.reply)
end

routed_cost = decisions.sum { COST[it[:route]] }
all_large   = decisions.size * COST[:large]
tally.report

puts <<~NOTE
  Estimated call cost with routing: #{routed_cost} units vs #{all_large} units all-large
  (#{((1 - (routed_cost / all_large)) * 100).round}% lower, with the large/small ratio assumed above).
  The pass rates come from past runs, so the savings only hold if new work
  resembles old work. Re-mine the traces as the workload changes.
NOTE
