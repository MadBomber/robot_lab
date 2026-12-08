# frozen_string_literal: true

# Shared helpers for the robot-team pattern examples (36_robot_teams/).
#
# Each script in this directory demonstrates one way of organizing a team of
# robots, taken from the Turing Post survey "18 ways to organize an agent
# team". The scripts are deliberately small: a pattern, the robot_lab pieces
# that implement it, and a printed account of who did what and what it cost.
#
# Run one:   bundle exec ruby examples/36_robot_teams/06_small_model_routine.rb
# Faster:    LLM_PROFILE=small bundle exec ruby examples/36_robot_teams/06_small_model_routine.rb

require_relative "../common"
require "json"

require_lms!

TEAM_DIR     = __dir__
FIXTURES_DIR = File.join(TEAM_DIR, "fixtures")

# ── Output ────────────────────────────────────────────────────────────────────

# Header naming the pattern. Uses the script's own number ("Team pattern 6"),
# so it is not confused with the top-level example of the same number.
#
# @param title [String]
# @param paper [String, nil] the research the pattern comes from
# @param idea [String, nil] one-paragraph summary of the pattern
def team_banner(title, paper: nil, idea: nil)
  num = File.basename($PROGRAM_NAME, ".rb")[/^\d+/]&.to_i
  bar = "=" * ExOut::WIDTH
  puts
  puts "#{ExOut::BOLD}#{bar}#{ExOut::RESET}"
  puts "#{ExOut::BOLD} Team pattern #{num}: #{title}#{ExOut::RESET}"
  puts "#{ExOut::DIM} Source: #{paper}#{ExOut::RESET}" if paper
  puts "#{ExOut::BOLD}#{bar}#{ExOut::RESET}"
  puts wrap(idea, indent: 1) if idea
  puts
end

# Print a labeled block of text, wrapped and indented.
#
# @param label [String]
# @param text [String]
def say(label, text)
  puts "#{ExOut::BOLD}#{label}#{ExOut::RESET}"
  puts wrap(text.to_s.strip, indent: 2)
  puts
end

# Word-wrap +text+ to the example width.
#
# @param text [String]
# @param indent [Integer]
# @return [String]
def wrap(text, indent: 0)
  pad   = " " * indent
  width = ExOut::WIDTH - indent
  text.to_s.split("\n", -1).map do |line|
    line.gsub(/(.{1,#{width}})(\s+|\z)/, "\\1\n").split("\n").map { "#{pad}#{it}" }.join("\n")
  end.join("\n")
end

# ── Accounting ────────────────────────────────────────────────────────────────

# Running token and time totals for a set of robot results, so each pattern
# can report what it cost. Thread-safe: async delegations add concurrently.
class Tally
  Row = Data.define(:who, :input_tokens, :output_tokens, :seconds)

  def initialize
    @rows = []
    @lock = Mutex.new
  end

  # Record one RobotResult under +who+ (defaults to the robot's name).
  #
  # @param result [RobotLab::RobotResult]
  # @param who [String, nil]
  # @return [RobotLab::RobotResult] the result, for chaining
  def add(result, who: nil)
    row = Row.new(who: who || result.robot_name, input_tokens: result.input_tokens.to_i,
                  output_tokens: result.output_tokens.to_i, seconds: result.duration.to_f)
    @lock.synchronize { @rows << row }
    result
  end

  # Record a Delegate tool's ledger under its workers' names.
  #
  # @param delegate [RobotLab::Delegate]
  def add_delegations(delegate)
    delegate.records.each do |rec|
      row = Row.new(who: rec.worker, input_tokens: rec.input_tokens, output_tokens: rec.output_tokens,
                    seconds: rec.duration.to_f)
      @lock.synchronize { @rows << row }
    end
  end

  # @return [Integer] all tokens recorded
  def total_tokens = rows.sum { it.input_tokens + it.output_tokens }

  # @return [Array<Row>]
  def rows = @lock.synchronize { @rows.dup }

  # Print a per-participant table and the total.
  #
  # @param title [String]
  def report(title = "Cost")
    section title
    by_who = rows.group_by(&:who)
    by_who.each do |who, list|
      inp = list.sum(&:input_tokens)
      out = list.sum(&:output_tokens)
      puts format("  %<who>-22s %<calls>3d call(s)  %<inp>7d in  %<out>6d out  %<secs>7.1fs",
                  who: who, calls: list.size, inp: inp, out: out, secs: list.sum(&:seconds))
    end
    puts "  #{'-' * 62}"
    puts format("  %<label>-22s %<total>16d tokens total", label: "all", total: total_tokens)
    puts
  end
end

# Run +robot+ on +message+, timing it and adding it to +tally+.
#
# @param robot [RobotLab::Robot]
# @param message [String]
# @param tally [Tally, nil]
# @param opts [Hash] passed to Robot#run
# @return [RobotLab::RobotResult]
def timed_run(robot, message, tally: nil, **)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  result  = robot.run(message, **)
  result.duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  tally&.add(result)
  result
end

# ── Parsing model output ──────────────────────────────────────────────────────

# The reply text with reasoning blocks and code fences removed.
#
# @param text [String]
# @return [String]
def clean_reply(text)
  text.to_s.gsub(%r{<think>.*?</think>}m, "").gsub(/```(?:json)?/, "").strip
end

# Parse the first JSON object or array in a model reply. Returns +fallback+
# when none parses, so a chatty model degrades the demo instead of crashing it.
#
# @param text [String]
# @param fallback [Object]
# @return [Object]
def parse_json(text, fallback: nil)
  body = clean_reply(text)
  candidates = [body, body[/\{.*\}/m], body[/\[.*\]/m]].compact
  candidates.each do |candidate|
    return JSON.parse(candidate)
  rescue JSON::ParserError
    next
  end
  fallback
end

# ── Network helpers ───────────────────────────────────────────────────────────

# A network step that answers using EVERY upstream result, not just the last
# one. A plain robot in a network receives only the most recently finished
# step's text as its message; a fan-in step after parallel tasks needs them
# all. FanIn builds its prompt from the original request plus each named
# upstream task's reply.
class FanIn < RobotLab::Robot
  # @param inputs [Array<Symbol>] upstream task names whose replies to include
  def initialize(inputs:, **)
    super(**)
    @inputs = inputs
  end

  def call(result)
    original = result.context.dig(:run_params, :message)
    gathered = @inputs.filter_map do |name|
      upstream = result.context[name]
      "## From #{name}\n#{clean_reply(upstream.reply)}" if upstream
    end
    message = "Original request:\n#{original}\n\n#{gathered.join("\n\n")}"

    started      = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    robot_result = run(message)
    robot_result.duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    result.with_context(@name.to_sym, robot_result).continue(robot_result)
  end
end

# ── Read-only file tools over the fixtures directory ─────────────────────────
#
# Several patterns hand "inspection" work to a cheap worker. These tools give
# a worker read access to examples/36_robot_teams/fixtures and nothing else:
# no writes, no shell, no paths outside the directory.

# Lists files in the fixtures directory.
class ListFixtures < RobotLab::Tool
  description "List the files available to read"

  def execute
    Dir.children(FIXTURES_DIR).sort.join("\n")
  end
end

# Reads one fixture file.
class ReadFixture < RobotLab::Tool
  description "Read a file by name (from list_fixtures)"
  parameter :name, type: "string", description: "File name, e.g. config_loader.rb"

  def execute(name:)
    path = File.expand_path(name, FIXTURES_DIR)
    return "Refused: #{name} is outside the readable directory." unless path.start_with?("#{FIXTURES_DIR}/")
    return "No such file: #{name}" unless File.file?(path)

    File.read(path)
  end
end
