#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 2: Build the hierarchy around the dependencies
#
# A wildfire mission. Three scouts survey different map sectors at the same
# time — nothing they do depends on each other. The planner cannot start
# until it has every scout's report, and the ground crew cannot move until
# the planner has chosen the access route. The network's dependency graph IS
# the org chart: parallel where work is independent, sequential where it
# is not.
#
# Demonstrates:
#   - task ..., depends_on: :none       — scouts start together, in parallel
#   - task context:                     — each scout gets its own sector data
#   - FanIn (team_common.rb)            — planner sees ALL scout reports
#   - depends_on: [:planner]            — crew waits for the plan
#   - network.execution_plan            — the hierarchy, printed
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/02_dependency_hierarchy.rb

require_relative "team_common"

team_banner "Build the hierarchy around the dependencies",
            paper: "ORCH — Organizational Principles Enable Collective Intelligence in Embodied AI",
            idea:  "Scouts work in parallel; the next crew needs their findings first."

SECTORS = {
  north: "Dense pine, heavy smoke, fire front moving south at 2 km/h. Logging road N1 open but smoke-covered.",
  east:  "Grassland, fire spotted near the river. Bridge E2 intact. Paved road E1 clear, wind from the west.",
  west:  "Rocky ridge, no fire seen. Trail W1 washed out. Helipad W3 usable."
}.freeze

# A scout that reads its sector from the task's context: instead of from the
# message alone. Task context arrives merged into the run context.
class SectorScout < RobotLab::Robot
  def call(result)
    ctx     = extract_run_context(result)
    message = "#{ctx[:message]}\n\nYour sector: #{ctx[:sector]}\nSurvey data: #{ctx[:survey]}"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    robot_result = run(message)
    robot_result.duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    result.with_context(@name.to_sym, robot_result).continue(robot_result)
  end
end

scout_prompt = "You are a drone scout. In two short sentences report fire status and which " \
               "routes in your sector are safe or unsafe for a ground crew."

scouts = SECTORS.keys.to_h do |sector|
  [sector, SectorScout.new(**llm_opts(:small), name: "scout_#{sector}", system_prompt: scout_prompt)]
end

planner = FanIn.new(
  **llm_opts(:small),
  inputs:        scouts.keys.map { :"scout_#{it}" },
  name:          "planner",
  system_prompt: "You plan ground access for a fire crew. Using every scout report, choose ONE " \
                 "access route and staging point. Answer in three short lines: Route, Staging, Why."
)

crew = RobotLab.build(
  **llm_opts(:small),
  name:          "crew",
  system_prompt: "You lead the ground crew. Given the access plan, list your first three actions, one line each."
)

network = RobotLab.create_network(name: "wildfire") do
  scouts.each do |sector, scout|
    task :"scout_#{sector}", scout, context: { sector: sector.to_s, survey: SECTORS[sector] }, depends_on: :none
  end
  task :planner, planner, depends_on: scouts.keys.map { :"scout_#{it}" }
  task :crew, crew, depends_on: [:planner]
end

section "Execution plan (the hierarchy)"
puts network.execution_plan
puts

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
result  = network.run(message: "Mission: get a ground crew safely to the fire's southern edge.")
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

tally = Tally.new
section "Scouts (parallel)"
scouts.each_key do |sector|
  scout_result = result.context[:"scout_#{sector}"]
  next unless scout_result

  tally.add(scout_result)
  say "scout_#{sector}", clean_reply(scout_result.reply)
end

section "Planner (after all scouts)"
say "planner", clean_reply(tally.add(result.context[:planner]).reply) if result.context[:planner]

section "Crew (after the plan)"
say "crew", clean_reply(tally.add(result.context[:crew]).reply) if result.context[:crew]

tally.report
puts "  Wall clock: #{format('%.1f', elapsed)}s (scouts ran in parallel, so the scout rows overlap)"
