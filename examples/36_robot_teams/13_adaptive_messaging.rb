#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 13: Choose who gets each message as the work changes
#
# Four analysts each hold one piece of an incident report. In round 1 every
# analyst shares its finding with everyone (a full broadcast). In round 2 the
# topology narrows: each analyst says, as JSON, which peers it still needs and
# what to ask them, and Ruby delivers only those questions. One analyst is
# configured to stay independent; it never sends or receives in round 2, so
# its answer is a check on the others. Analysts that ask no one are switched
# off for the rest of the run.
#
# Demonstrates:
#   - a topology that changes per round  — broadcast, then targeted asks
#   - routing decided by the agents      — JSON {ask: [...], question: "..."}
#   - an independent checker              — excluded from round-2 traffic
#   - a who-talked-to-whom matrix per round
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/13_adaptive_messaging.rb

require_relative "team_common"

team_banner "Choose who gets each message as the work changes",
            paper: "Learning Who Talks to Whom: Role-Aware Communication Topology Scheduling (ACTS)",
            idea:  "Share widely at first, then let each agent ask only the peers it still needs."

CLUES = {
  "network" => "Latency on the checkout API jumped from 80ms to 2s at 14:02. No packet loss.",
  "deploys" => "Release 4.12 went out at 13:58. It added a new index-less query on the orders table.",
  "database" => "The orders table CPU hit 95% at 14:01. Slow-query log shows full table scans.",
  "support" => "Customers report checkout spinning since about 2pm. Nothing else is affected."
}.freeze

INDEPENDENT = "support" # stays out of round 2 as a check

QUESTION = "What caused the checkout slowdown, and what should be done first?"

analysts = CLUES.to_h do |name, clue|
  robot = RobotLab.build(
    **llm_opts(:small),
    name:          name,
    system_prompt: "You are the #{name} analyst on an incident. Your only first-hand evidence: #{clue} " \
                   "Be brief: 1-3 sentences."
  )
  [name, robot]
end

tally   = Tally.new
matrix  = Hash.new { |h, k| h[k] = Hash.new(0) } # round => "from->to" => count
names   = analysts.keys

# Print a sender × receiver grid for one round.
def print_matrix(title, names, edges)
  section title
  puts "  #{'from\to'.ljust(10)} #{names.map { it[0, 8].ljust(9) }.join}"
  names.each do |from|
    cells = names.map { |to| (edges["#{from}->#{to}"].positive? ? "  ●" : "  ·").ljust(9) }
    puts "  #{from.ljust(10)} #{cells.join}"
  end
  puts
end

# ── Round 1: everyone shares a finding with everyone ─────────────────────────
section "Round 1 — broadcast"
findings = names.to_h do |name|
  result = timed_run(analysts[name], "State your key finding about: #{QUESTION}", tally: tally)
  names.each { |to| matrix[1]["#{name}->#{to}"] += 1 unless to == name }
  puts "  [#{name}] #{clean_reply(result.reply).lines.first&.strip}"
  [name, clean_reply(result.reply)]
end
puts
print_matrix "Round 1 — who talked to whom", names, matrix[1]

# ── Round 2: each analyst picks whom to ask ──────────────────────────────────
section "Round 2 — targeted asks"
board  = findings.map { |n, f| "#{n}: #{f}" }.join("\n")
active = names - [INDEPENDENT]
off    = [INDEPENDENT]
asks   = {}

active.each do |name|
  peers  = names - [name, INDEPENDENT]
  prompt = <<~PROMPT
    Findings so far:
    #{board}

    Which of these peers do you still need to question to answer "#{QUESTION}"?
    Peers: #{peers.join(', ')}. Ask none if you already know enough.
    Reply ONLY with JSON: {"ask": ["peer", ...], "question": "one short question"}
  PROMPT
  plan = parse_json(timed_run(analysts[name], prompt, tally: tally).reply, fallback: {})
  wanted = Array(plan["ask"]).map(&:to_s) & peers
  if wanted.empty?
    off << name
    puts "  [#{name}] asks no one — switched off"
  else
    asks[name] = { to: wanted, question: plan["question"].to_s }
    puts "  [#{name}] asks #{wanted.join(', ')}: #{plan['question']}"
  end
end
puts

answers = Hash.new { |h, k| h[k] = [] }
asks.each do |from, ask|
  ask[:to].each do |to|
    reply = timed_run(analysts[to], "The #{from} analyst asks: #{ask[:question]}", tally: tally)
    matrix[2]["#{from}->#{to}"] += 1
    answers[from] << "#{to}: #{clean_reply(reply.reply)}"
  end
end
print_matrix "Round 2 — who talked to whom", names, matrix[2]
puts "  Switched off in round 2: #{off.join(', ')} (#{INDEPENDENT} by design, as the independent check)"
puts

# ── Conclusions ──────────────────────────────────────────────────────────────
section "Conclusions"
asks.each_key do |name|
  prompt = "Answers to your question:\n#{answers[name].join("\n")}\n\n#{QUESTION} Two sentences."
  say "#{name} (after targeted asks)", clean_reply(timed_run(analysts[name], prompt, tally: tally).reply)
end

check = timed_run(analysts[INDEPENDENT], "From your evidence alone: #{QUESTION} Two sentences.", tally: tally)
say "#{INDEPENDENT} (independent check)", clean_reply(check.reply)

tally.report
puts <<~NOTE
  Round 1 is a full mesh (#{names.size * (names.size - 1)} messages). Round 2 carries only the
  questions agents chose to ask, and agents with nothing to ask go quiet.
  The independent analyst never sees round 2, so agreement with it is evidence,
  not echo.
NOTE
