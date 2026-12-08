#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 16: Make one agent responsible for checking the whole result
#
# Three builders each write one module of a tiny patient-vitals pipeline, in
# parallel: ingest, score, alert. Each builder can check its own module, but
# a problem in how the modules fit together (one emits Fahrenheit, another
# expects Celsius) belongs to no one. So an integration lead, on the large
# model, receives every module plus a WRITTEN list of system-wide
# requirements, and is responsible for the assembled whole: it may fix
# anyone's module, and names the module each issue came from.
#
# Demonstrates:
#   - parallel builders in a network     — three tasks with depends_on: :none
#   - a fan-in integration lead          — FanIn over all three modules
#   - written system-wide requirements   — more reliable than the role alone
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/16_integration_checker.rb

require_relative "team_common"

team_banner "Make one agent responsible for checking the whole result",
            paper: "Aligning AI Teams",
            idea:  "Builders own their modules; one lead owns the integrated system, with written requirements."

SYSTEM_REQUIREMENTS = <<~REQS
  1. Units: temperature is Celsius and heart rate is beats/minute everywhere, at every module boundary.
  2. Missing data: a missing or nil reading must never be treated as normal; it must raise an alert.
  3. Thresholds: alert when temperature >= 38.0 C or heart rate >= 120; boundaries inclusive.
  4. Interfaces: each module's output keys must match exactly what the next module reads.
REQS

MODULE_SPECS = {
  ingest: "Write a Ruby method ingest(row) that takes a hash from a device CSV row " \
          "{'temp_f' => '100.4', 'hr' => '88'} and returns {temp:, heart_rate:} as numbers.",
  score:  "Write a Ruby method score(reading) that takes {temp:, heart_rate:} and returns {risk: 0..2}: " \
          "+1 if temp > 38, +1 if heart_rate > 120.",
  alert:  "Write a Ruby method alert?(scored) that takes {risk:} and returns true when risk >= 1."
}.freeze

# A network step that runs its own module spec instead of the network's message.
class Builder < RobotLab::Robot
  def initialize(spec:, **)
    super(**)
    @spec = spec
  end

  def call(result)
    started      = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    robot_result = run(@spec)
    robot_result.duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    result.with_context(@name.to_sym, robot_result).continue(robot_result)
  end
end

builders = MODULE_SPECS.to_h do |name, spec|
  robot = Builder.new(spec: spec, **llm_opts(:small), name: "#{name}_builder",
                      system_prompt: "You write one small Ruby method exactly to spec. Code only, under 20 lines.")
  [name, robot]
end

lead = FanIn.new(
  inputs:        builders.values.map { it.name.to_sym },
  **llm_opts(:large),
  name:          "integration_lead",
  system_prompt: <<~PROMPT
    You are responsible for the integrated pipeline ingest -> score -> alert,
    not just one module. Check the assembled whole against these system-wide
    requirements:
    #{SYSTEM_REQUIREMENTS}
    List each violation as "- [module] requirement N: problem", then give the
    corrected code for every module you changed. Be concise.
  PROMPT
)

network = RobotLab.create_network(name: "vitals_pipeline") do
  builders.each_value { |robot| task robot.name.to_sym, robot, depends_on: :none }
  task :integration_lead, lead, depends_on: builders.values.map { it.name.to_sym }
end

say "System-wide requirements (given only to the lead)", SYSTEM_REQUIREMENTS

result = network.run(message: "Build the patient-vitals alert pipeline: ingest -> score -> alert.")

tally = Tally.new
builders.each_value do |robot|
  module_result = result.context[robot.name.to_sym]
  next unless module_result

  tally.add(module_result)
  say "Module from #{robot.name}", clean_reply(module_result.reply)
end

lead_result = result.context[:integration_lead]
if lead_result
  tally.add(lead_result)
  say "Integration lead's review", clean_reply(lead_result.reply)
end

tally.report
puts <<~NOTE
  Each spec is locally reasonable, yet ingest reads Fahrenheit, score compares
  against Celsius, the thresholds are exclusive, and nil readings fall through.
  Only a reviewer of the whole, holding written requirements, owns those gaps.
NOTE
