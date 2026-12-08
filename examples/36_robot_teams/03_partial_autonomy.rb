#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 3: Give workers some autonomy, not all of it
#
# How much a worker decides for itself is two choices: how big the
# assignment is, and who decides how to do it. Here each assignment carries
# an autonomy setting, and that setting is just data:
#
#   autonomy: :step     — the lead decides HOW. It writes one exact
#                         instruction; the worker executes it and nothing else.
#   autonomy: :subtask  — the lead hands over a GOAL. The worker writes its
#                         own short plan first, then carries it out.
#
# The lead keeps control where the result must be predictable and lets go
# where the worker's judgment is the point.
#
# Demonstrates:
#   - code-driven Robot#delegate with two handoff shapes
#   - an autonomy level stored per assignment, not hard-coded per robot
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/03_partial_autonomy.rb

require_relative "team_common"

team_banner "Give workers some autonomy, not all of it",
            paper: "Degrees of Freedom in Multi-Agent Coordination",
            idea:  "Workers plan some assignments; the lead keeps control of others."

Assignment = Data.define(:title, :goal, :autonomy)

ASSIGNMENTS = [
  Assignment.new(title:    "Release note headline",
                 goal:     "A headline for release 2.4, which adds offline mode and fixes a sync crash.",
                 autonomy: :step),
  Assignment.new(title:    "Onboarding email",
                 goal:     "A short welcome email that gets a new user to create their first project.",
                 autonomy: :subtask)
].freeze

lead = RobotLab.build(
  **llm_opts(:large),
  name:          "lead",
  system_prompt: "You are a lead editor. When asked for an instruction, reply with ONE precise " \
                 "instruction a junior writer can follow exactly (one sentence, no preamble)."
)

worker = RobotLab.build(
  **llm_opts(:small),
  name:          "writer",
  system_prompt: "You are a junior writer. Be brief."
)

tally = Tally.new

# The message the worker receives, by autonomy level.
#
# @param assignment [Assignment]
# @param step [String, nil] the lead's exact instruction for :step
# @return [String]
def handoff(assignment, step)
  case assignment.autonomy
  when :step
    "Do exactly this and nothing more:\n#{step}"
  when :subtask
    "Goal: #{assignment.goal}\n\nFirst write 'Plan:' with at most three bullets you choose. " \
    "Then write 'Result:' and carry the plan out."
  end
end

ASSIGNMENTS.each do |assignment|
  section "#{assignment.title} (autonomy: #{assignment.autonomy})"

  step = nil
  if assignment.autonomy == :step
    step = clean_reply(timed_run(lead, "Write the instruction for: #{assignment.goal}", tally: tally).reply)
    say "Lead decides how", step
  else
    say "Lead hands over the goal", assignment.goal
  end

  worker.clear_messages # each assignment starts clean
  result = tally.add(lead.delegate(to: worker, task: handoff(assignment, step)))
  say "Worker output", clean_reply(result.reply)
end

tally.report
puts <<~NOTE
  Switching an assignment between :step and :subtask is a one-word change in
  ASSIGNMENTS. The paper found different domains favor different settings,
  so keep it as data you can tune, not structure you have to rebuild.
NOTE
