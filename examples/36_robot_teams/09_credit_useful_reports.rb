#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 9: Train the lead and workers together (the credit signal)
#
# LEAD-RL trains a lead and its workers jointly, and the key change is how
# credit is assigned: a worker is rewarded only when its report was USEFUL to
# a correct answer, not merely for being on a team that got it right.
#
# There is no training in this example. robot_lab does not train models.
# What it shows is the credit signal itself, computed from one run, so you
# can see how it differs from shared team credit. Logged over many runs, the
# same signal could drive prompt tuning or worker selection.
#
# Demonstrates:
#   - several workers reporting on one question
#   - a lead that answers and names the reports it relied on (JSON)
#   - shared credit vs per-worker usefulness credit, side by side
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/09_credit_useful_reports.rb

require_relative "team_common"

team_banner "Credit workers for useful reports",
            paper: "From Delegation to Coordination: Learning Efficient Multi-Agent Deep Research (LEAD-RL)",
            idea:  "Reward a worker when its report helps the lead answer correctly, not just for being there."

QUESTION     = "What port does the app listen on when settings.yml exists and APP_PORT is unset?"
KNOWN_ANSWER = "4000" # settings.yml sets port: 4000; the default is 3000

# Each worker sees a different slice of the evidence.
WORKERS = {
  "defaults_reader" => "Report what config_loader.rb sets as DEFAULTS.",
  "file_reader"     => "Report what settings.yml contains.",
  "log_reader"      => "Report what ci.log says about failures."
}.freeze

tally   = Tally.new
reports = WORKERS.to_h do |name, task|
  worker = RobotLab.build(**llm_opts(:small), name: name,
                                              system_prompt: "Use read_fixture. Report facts in at most three lines.",
                                              local_tools: [ListFixtures, ReadFixture])
  [name, clean_reply(timed_run(worker, task, tally: tally, tools: :inherit).reply)]
end

reports.each { |name, text| say "Report from #{name}", text }

lead = RobotLab.build(
  **llm_opts(:large),
  name:          "lead",
  system_prompt: <<~PROMPT
    Answer the question from the worker reports. Reply with JSON only:
      {"answer": "<short answer>", "used": ["<worker names whose reports you relied on>"]}
  PROMPT
)

prompt  = "Question: #{QUESTION}\n\n" + reports.map { |name, text| "## #{name}\n#{text}" }.join("\n\n")
verdict = parse_json(timed_run(lead, prompt, tally: tally).reply, fallback: {})
answer  = verdict["answer"].to_s
used    = Array(verdict["used"]).map(&:to_s)
correct = answer.include?(KNOWN_ANSWER)

say "Lead's answer", "#{answer.empty? ? '(unparseable)' : answer}  — #{correct ? 'correct' : "wrong (expected #{KNOWN_ANSWER})"}"

section "Credit"
puts "  worker           used?    shared credit  usefulness credit"
WORKERS.each_key do |name|
  shared = correct ? 1 : 0
  useful = correct && used.include?(name) ? 1 : 0
  puts format("  %<w>-16s %<u>-8s %<s>-14d %<c>d", w: name, u: used.include?(name) ? "yes" : "no", s: shared, c: useful)
end
puts

tally.report
puts <<~NOTE
  Shared credit gives every worker the team's reward. Usefulness credit gives
  it only to the workers the lead actually relied on, so a worker that returns
  plausible but irrelevant reports stops being rewarded for them.
NOTE
