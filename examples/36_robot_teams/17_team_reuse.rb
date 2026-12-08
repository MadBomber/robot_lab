#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 17: Reuse teams that have worked well together
#
# A team is more than a roster. Here a team is saved as data: its roles, each
# role's instructions, the handoff order, and what each member passes to the
# next. The spec is written to JSON, a network is built from it for topic A,
# then the JSON is reloaded and the same team (same division of labor, same
# handoffs) is applied to an unrelated topic B.
#
# Demonstrates:
#   - a team spec as plain data      — roles, prompts, handoffs, hand-on content
#   - building a network from a spec — FanIn steps that receive named inputs
#   - persistence and reuse          — JSON round-trip, then a new topic
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/17_team_reuse.rb

require_relative "team_common"
require "fileutils"

team_banner "Reuse teams that have worked well together",
            paper: "EvoTeam: Multi-Agent Collaboration via Evolving Teams",
            idea:  "Save how a team divides work and what members pass on; bring it back for a new topic."

OUTPUT_DIR = File.join(TEAM_DIR, "output")
SPEC_PATH  = File.join(OUTPUT_DIR, "explainer_team.json")

TEAM_SPEC = {
  "name"  => "explainer_team",
  "about" => "Turns a technical topic into a short explainer for newcomers.",
  "roles" => [
    { "name" => "researcher", "inputs" => [],
      "passes_on" => "three key facts and one common misconception",
      "prompt" => "List three key facts about the topic and one common misconception. Bullets only." },
    { "name" => "explainer", "inputs" => ["researcher"],
      "passes_on" => "a draft explainer built only from the researcher's facts",
      "prompt" => "Write a 90-word explainer for a newcomer using only the facts given. Address the misconception." },
    { "name" => "critic", "inputs" => %w[researcher explainer],
      "passes_on" => "the final explainer, corrected against the facts",
      "prompt" => "Check the draft against the facts; fix anything unsupported. Return only the final explainer." }
  ]
}.freeze

# Build a network from a team spec. Each role becomes a FanIn step that sees
# the original request plus the replies of the roles named in its inputs.
#
# @param spec [Hash]
# @return [RobotLab::Network]
def build_team(spec)
  roles = spec.fetch("roles")
  RobotLab.create_network(name: spec.fetch("name")) do
    roles.each do |role|
      inputs = role["inputs"].map(&:to_sym)
      robot  = FanIn.new(inputs: inputs, **llm_opts(:small), name: role["name"],
                         system_prompt: "#{role['prompt']} You pass on: #{role['passes_on']}.")
      task role["name"].to_sym, robot, depends_on: inputs.empty? ? :none : inputs
    end
  end
end

# Run a team on a topic and print each member's contribution.
#
# @param spec [Hash]
# @param topic [String]
# @return [Tally]
def run_team(spec, topic)
  section "#{spec['name']} on: #{topic}"
  result = build_team(spec).run(message: "Topic: #{topic}")
  tally  = Tally.new
  spec["roles"].each do |role|
    member = result.context[role["name"].to_sym]
    next unless member

    tally.add(member)
    say role["name"], clean_reply(member.reply)
  end
  tally
end

# ── Save the team ────────────────────────────────────────────────────────────
FileUtils.mkdir_p(OUTPUT_DIR)
File.write(SPEC_PATH, JSON.pretty_generate(TEAM_SPEC))

section "Team spec (saved to #{SPEC_PATH.delete_prefix("#{Dir.pwd}/")})"
TEAM_SPEC["roles"].each do |role|
  from = role["inputs"].empty? ? "the request" : role["inputs"].join(" + ")
  puts "  #{role['name'].ljust(11)} ← #{from.ljust(22)} passes on: #{role['passes_on']}"
end
puts

# ── Topic A with the team as defined ─────────────────────────────────────────
tally_a = run_team(TEAM_SPEC, "How public-key cryptography lets strangers share secrets")

# ── Topic B with the team reloaded from disk ─────────────────────────────────
reloaded = JSON.parse(File.read(SPEC_PATH))
puts "Reloaded #{reloaded['name']} from JSON: #{reloaded['roles'].map { it['name'] }.join(' → ')}"
tally_b = run_team(reloaded, "Why sourdough bread rises without commercial yeast")

tally_a.report "Cost — topic A"
tally_b.report "Cost — topic B"
puts <<~NOTE
  The topics share nothing, but the team's shape carried over intact: who
  researches, who drafts from what, and who checks against which facts.
  EvoTeam also lets individual members join other teams with their skills.
NOTE
