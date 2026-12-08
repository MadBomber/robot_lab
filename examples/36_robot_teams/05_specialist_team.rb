#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 5: Keep a small specialist team
#
# A "surgical team": an architect, an engineer and a tester, each with one
# job. Nobody sits in on everyone else's conversation. A coordinator — plain
# Ruby, no LLM — passes each specialist only the results it needs:
#
#   architect  gets  the request
#   engineer   gets  the request + the architect's design
#   tester     gets  the design's contract + the engineer's code (not the
#                    architect's reasoning, not the engineer's chat)
#
# Then it assembles the pieces. The per-specialist token counts show that no
# one carried the whole project in context.
#
# Demonstrates:
#   - a plain-Ruby coordinator with explicit, minimal handoffs
#   - per-robot accounting with Tally
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/05_specialist_team.rb

require_relative "team_common"

team_banner "Keep a small specialist team",
            paper: "When the Mythical Man-Month Meets Agentic Web Systems",
            idea:  "Architect, engineer and tester divide the work; a coordinator passes results between them."

REQUEST = "A Ruby method slugify(title) for blog URLs: lowercase, words joined by hyphens, " \
          "punctuation dropped, no leading or trailing hyphens."

architect = RobotLab.build(
  **llm_opts, # honors LLM_PROFILE: a large thinking model can spend minutes here
  name:          "architect",
  system_prompt: "You are the architect. Reply with: 'Contract:' (signature, inputs, outputs, " \
                 "edge cases, max 5 bullets) then 'Notes:' (one line). No code."
)
engineer = RobotLab.build(
  **llm_opts(:small),
  name:          "engineer",
  system_prompt: "You are the engineer. Implement exactly the contract you are given. Reply with Ruby code only."
)
tester = RobotLab.build(
  **llm_opts(:small),
  name:          "tester",
  system_prompt: "You are the tester. Given a contract and code, list up to 4 inputs with expected " \
                 "outputs, mark each PASS or FAIL by reading the code, one line each."
)

tally = Tally.new

# Coordinator: each step sees only what it needs.
design = clean_reply(timed_run(architect, REQUEST, tally: tally).reply)
contract = design[/Contract:(.*?)(?:Notes:|\z)/m, 1].to_s.strip
contract = design if contract.empty?

code = clean_reply(timed_run(engineer, "Request: #{REQUEST}\n\nDesign:\n#{design}", tally: tally).reply)
review = clean_reply(timed_run(tester, "Contract:\n#{contract}\n\nCode:\n#{code}", tally: tally).reply)

section "What each specialist received"
puts <<~TEXT
  architect ← request (#{REQUEST.length} chars)
  engineer  ← request + design (#{REQUEST.length + design.length} chars)
  tester    ← contract + code (#{contract.length + code.length} chars) — no architect notes, no chat history
TEXT
puts

say "Architect's design", design
say "Engineer's code", code
say "Tester's review", review

tally.report
puts <<~NOTE
  The paper found per-agent token use fell as such a team grew, then rose
  again past roughly eight agents — the point where passing "only what you
  need" stops being cheaper than everyone sharing a context.
NOTE
