#!/usr/bin/env ruby
# frozen_string_literal: true

# Run every team-pattern example in this directory, in order.
# Ctrl-C skips the current example and moves on to the next.
#
#   bundle exec ruby examples/36_robot_teams/run_all.rb
#   LLM_PROFILE=small bundle exec ruby examples/36_robot_teams/run_all.rb

require_relative "../run_all"

RunAll.run(RunAll.demo_files(__dir__))
