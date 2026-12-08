#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 4: Let workers claim tasks without a central dispatcher
#
# There is no dispatcher. A backlog sits in shared RobotLab::Memory, and three
# workers — each on its own thread — pull from it whenever they are free. A
# claim is atomic, so no two workers ever take the same item. When a worker
# claims something outside its skill, it does not do it badly: it puts the
# item back tagged for the skill it needs, and the first free peer with that
# skill claims it.
#
# Demonstrates:
#   - RobotLab::Memory as a shared backlog (memory.set / memory.get)
#   - an atomic claim (Mutex) instead of a dispatcher
#   - peer handoff by re-tagging, not by routing
#   - robots running on independent threads
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/04_task_claiming.rb

require_relative "team_common"

team_banner "Let workers claim tasks without a central dispatcher",
            paper: "Agensh: Scaling Organizational Intelligence to 1,024 Agents",
            idea:  "Workers claim backlog items and hand off to peers; nobody assigns work."

Item = Data.define(:id, :skill, :text, :wanted)

# A shared backlog stored in Memory. Every read-modify-write goes through one
# Mutex, which is what makes a claim atomic.
class Backlog
  attr_reader :log

  def initialize(memory, items)
    @memory = memory
    @lock   = Mutex.new
    @log    = []
    @memory.set(:backlog, items.freeze)
  end

  # Take the first item this worker may take: one tagged for its skill, or an
  # untagged one. Returns nil when nothing is claimable.
  #
  # @param skill [Symbol]
  # @return [Item, nil]
  def claim(skill)
    @lock.synchronize do
      items = @memory.get(:backlog)
      item  = items.find { it.wanted == skill } || items.find { it.wanted.nil? }
      @memory.set(:backlog, (items - [item]).freeze) if item
      item
    end
  end

  # Put an item back, tagged for the skill that should do it.
  #
  # @param item [Item]
  def hand_off(item)
    @lock.synchronize do
      @memory.set(:backlog, (@memory.get(:backlog) + [item.with(wanted: item.skill)]).freeze)
    end
  end

  # @return [Boolean] true when nothing is left
  def empty? = @lock.synchronize { @memory.get(:backlog).empty? }

  # Append a line to the shared activity log.
  def note(line) = @lock.synchronize { @log << line }
end

# The first meaningful line of a reply (skips a bare code-fence language tag).
def first_line(text)
  clean_reply(text).lines.map(&:strip).find { !it.empty? && !it.match?(/\A(ruby|text)\z/i) }.to_s
end

ITEMS = [
  Item.new(id: 1, skill: :copy, text: "Tagline for a reusable water bottle.", wanted: nil),
  Item.new(id: 2, skill: :code, text: "Ruby one-liner that sums an array of integers.", wanted: nil),
  Item.new(id: 3, skill: :data, text: "Median of 3, 9, 4, 7, 1?", wanted: nil),
  Item.new(id: 4, skill: :code, text: "Ruby one-liner that reverses each word in a string.", wanted: nil),
  Item.new(id: 5, skill: :copy, text: "Subject line for a password-reset email.", wanted: nil)
].freeze

memory  = RobotLab::Memory.new(backend: :hash, enable_cache: false)
backlog = Backlog.new(memory, ITEMS)
tally   = Tally.new

workers = { copy: "copywriter", code: "coder", data: "analyst" }.map do |skill, name|
  robot = RobotLab.build(**llm_opts(:small), name: name,
                                             system_prompt: "You are the team's #{name}. Answer in one line, no preamble.")
  [skill, robot]
end

say "Backlog", ITEMS.map { "##{it.id} #{it.text}" }.join("\n")

threads = workers.map do |skill, robot|
  Thread.new do
    idle = 0
    until backlog.empty? && idle > 2
      item = backlog.claim(skill)
      unless item
        idle += 1
        sleep 0.2
        next
      end
      idle = 0

      if item.skill == skill
        backlog.note("#{robot.name} claims ##{item.id}")
        result = timed_run(robot, item.text, tally: tally)
        robot.clear_messages
        backlog.note("#{robot.name} done ##{item.id}: #{first_line(result.reply)}")
      else
        backlog.note("#{robot.name} claims ##{item.id}, not my skill → hands off to a #{item.skill} peer")
        backlog.hand_off(item)
      end
    end
  end
end
threads.each(&:join)

section "Claim / handoff log (in order)"
backlog.log.each { puts "  #{it}" }
puts

tally.report
puts <<~NOTE
  Nothing above was assigned. Each worker pulled what it could do and
  re-tagged what it could not, so adding a fourth worker is one more thread,
  not a change to a dispatcher.
NOTE
