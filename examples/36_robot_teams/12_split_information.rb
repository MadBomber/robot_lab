#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 12: Pass around facts that no one agent has
#
# Three detectives each hold ONE clue to a small whodunit. No single clue
# names the thief; any two together do.
#
#   Arm 1 — each detective answers alone; the team takes a majority vote.
#   Arm 2 — each detective posts its clue to shared RobotLab::Memory, then
#           answers with its peers' forwarded facts in front of it.
#
# Both arms cost the same: one LLM call per detective. Forwarding a fact is
# a memory write, not an extra model call. The research finding this mirrors:
# forwarding helps when information is SPLIT; when everyone already has the
# same facts, a plain vote does about as well.
#
# Demonstrates:
#   - RobotLab::Memory as a shared fact board (set / get)
#   - a matched-budget comparison against independent voting
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/12_split_information.rb

require_relative "team_common"

team_banner "Pass around facts that no one agent has",
            paper: "Recursive Collective Intelligence: Emergence on an Equal-Budget Ladder in Multi-Agent LLM Systems",
            idea:  "When each agent sees a different clue, forward the clue to whoever needs it."

SUSPECTS = %w[Ava Ben Cy].freeze
CULPRIT  = "Cy"

CLUES = {
  "holmes"  => "The thief is left-handed. Of the suspects, Ava and Cy are left-handed.",
  "marple"  => "The thief was in the library at 9pm. Ben and Cy were in the library at 9pm.",
  "poirot"  => "Whoever did it had a key to the study. Ava, Ben and Cy all had keys."
}.freeze

PROMPT = <<~TEXT.freeze
  You are a detective. Suspects: #{SUSPECTS.join(', ')}. Exactly one is the
  thief. Reason briefly from the facts you have, then end with a final line
  "THIEF: <name>".
TEXT

# @param reply [String]
# @return [String, nil] the named suspect
def accused(reply)
  clean_reply(reply)[/THIEF:\s*(\w+)/i, 1]&.capitalize
end

tally = Tally.new

# ── Arm 1: independent answers, majority vote ────────────────────────────────
independent = CLUES.to_h do |name, clue|
  robot = RobotLab.build(**llm_opts(:small), name: "#{name}_solo", system_prompt: PROMPT)
  [name, accused(timed_run(robot, "Your clue: #{clue}", tally: tally).reply)]
end
vote = independent.values.compact.tally.max_by { |_name, count| count }&.first

# ── Arm 2: forward clues through shared memory ───────────────────────────────
board = RobotLab::Memory.new
CLUES.each { |name, clue| board.set(name.to_sym, clue) } # each detective posts its fact

forwarded = CLUES.to_h do |name, clue|
  peers = (CLUES.keys - [name]).map { |peer| "- from #{peer}: #{board.get(peer.to_sym)}" }.join("\n")
  robot = RobotLab.build(**llm_opts(:small), name: "#{name}_shared", system_prompt: PROMPT)
  [name, accused(timed_run(robot, "Your clue: #{clue}\n\nFacts forwarded by your peers:\n#{peers}", tally: tally).reply)]
end
consensus = forwarded.values.compact.tally.max_by { |_name, count| count }&.first

section "Who each detective accused"
puts "  detective  alone          with peers' facts"
CLUES.each_key do |name|
  puts format("  %<d>-10s %<a>-14s %<f>s", d: name, a: independent[name] || "?", f: forwarded[name] || "?")
end
puts

section "Team answers (thief: #{CULPRIT})"
puts "  Arm 1 majority vote:      #{vote || '?'} #{vote == CULPRIT ? '(right)' : '(wrong)'}"
puts "  Arm 2 forwarded facts:    #{consensus || '?'} #{consensus == CULPRIT ? '(right)' : '(wrong)'}"
puts

tally.report
puts <<~NOTE
  In arm 1 the right answer is reachable only by luck: each clue leaves two
  or three suspects. In arm 2 every detective can intersect the clues.
NOTE
