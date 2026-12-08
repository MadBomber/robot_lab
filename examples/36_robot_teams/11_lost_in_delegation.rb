#!/usr/bin/env ruby
# frozen_string_literal: true

# Team pattern 11: Let the lead do the search when the handoff loses context
#
# Asked when the NOVEL "The Calamity Club" came out, a lead can hand its
# worker "find the release date of The Calamity Club" — and the worker finds
# the FILM. The clue was lost in the rephrasing, before any search ran.
#
# Three arms over the same fake search engine (an in-script corpus holding
# both a novel and a film with that title):
#
#   A — delegate, forward_request: false  (the worker sees only the paraphrase)
#   B — delegate, forward_request: true   (Delegate appends the original request)
#   C — no delegation; the lead searches directly
#
# The search tool returns only its single best hit, which is what makes a
# vague query dangerous. Results vary from run to run with a local model.
#
# Demonstrates:
#   - RobotLab::Delegate's forward_request option
#   - when direct search beats delegation
#
# Usage:
#   bundle exec ruby examples/36_robot_teams/11_lost_in_delegation.rb

require_relative "team_common"

team_banner "Let the lead search when the handoff loses context",
            paper: "Lost in Delegation: Studying the Effectiveness of Task Orchestration in Generative Search",
            idea:  "Rephrasing a request for a worker can drop the clue the search needed."

QUESTION   = "When did the novel The Calamity Club come out? Reply with the year."
NOVEL_YEAR = "2017"

# Invented corpus. The film entry is written to win a vague "release date" query.
CORPUS = [
  { title: "The Calamity Club (film)",
    text:  "The Calamity Club release date: the film was released in cinemas in 2022. Box office, cast, trailer." },
  { title: "The Calamity Club (novel)",
    text:  "The Calamity Club is a novel by Ada Pell, first published in 2017 by Harrow Books." },
  { title: "Calamity Jane (film)",
    text:  "Calamity Jane is a 1953 musical western film." }
].freeze

# A deliberately blunt search engine: word-overlap scoring, top hit only.
class FakeSearch < RobotLab::Tool
  description "Search the web. Returns the single most relevant result."
  parameter :query, type: "string", description: "Search query"

  def execute(query:)
    words = query.downcase.scan(/[a-z0-9]+/)
    best  = CORPUS.max_by { |doc| words.count { "#{doc[:title]} #{doc[:text]}".downcase.include?(it) } }
    "#{best[:title]}: #{best[:text]}"
  end
end

LEAD_PROMPT = <<~PROMPT
  You answer questions by delegating web searches to the searcher. Give the
  searcher a short keyword-style task, not the whole question. Reply with the
  year only.
PROMPT

# @param forward [Boolean] whether Delegate forwards the original request
# @return [Hash] { answer:, task: }
def delegated_arm(forward, tally)
  searcher = RobotLab.build(**llm_opts(:small), name: "searcher",
                                                description: "Searches the web and reports what the top result says.",
                                                system_prompt: "Use fake_search once, then report the result in one line.",
                                                local_tools: [FakeSearch])
  delegate = RobotLab::Delegate.new(workers: [searcher], max_calls: 2, forward_request: forward)
  lead     = RobotLab.build(**llm_opts(:large), name: "lead", system_prompt: LEAD_PROMPT, local_tools: [delegate])
  result   = timed_run(lead, QUESTION, tally: tally, tools: :inherit)
  tally.add_delegations(delegate)
  first = delegate.records.first
  { answer: clean_reply(result.reply), task: first&.task.to_s, worker: clean_reply(first&.reply.to_s) }
end

tally = Tally.new
arms  = {}
arms["A  delegate, no forwarding"] = delegated_arm(false, tally)
arms["B  delegate, forward_request"] = delegated_arm(true, tally)

direct = RobotLab.build(**llm_opts(:large), name: "lead_direct",
                                            system_prompt: "Use fake_search to answer. Reply with the year only.",
                                            local_tools: [FakeSearch])
arms["C  lead searches directly"] = { answer: clean_reply(timed_run(direct, QUESTION, tally: tally, tools: :inherit).reply),
                                      task: "(none)", worker: "(none)" }

say "Question", QUESTION

section "Results (novel published #{NOVEL_YEAR})"
arms.each do |arm, r|
  verdict = r[:answer].include?(NOVEL_YEAR) ? "right" : "WRONG"
  puts "  #{arm}"
  puts "     handoff: #{r[:task].lines.first.to_s.strip[0, 58]}"
  puts "     worker:  #{r[:worker].tr("\n", ' ')[0, 58]}"
  puts "     answer:  #{r[:answer].lines.first.to_s.strip[0, 40]}  (#{verdict})"
end
puts

tally.report
puts <<~NOTE
  A single run is anecdote, not measurement: a model may keep the word
  "novel" in its paraphrase one time and drop it the next. Arm B makes the
  outcome independent of the paraphrase, because the worker always sees the
  original question alongside its task.
NOTE
