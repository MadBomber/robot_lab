# frozen_string_literal: true

require 'test_helper'

# Questions a tool asks with Tool#ask, end to end through Robot#run with a
# scripted model: the call pauses, on_input_request answers or the robot
# declines, and the call runs again. A paused call is one call for the
# callbacks, the circuit breaker and the doom loop detector.
class RobotLab::Robot::ToolQuestionsTest < Minitest::Test
  class BookFlight < RobotLab::Tool
    description 'Books a flight'
    parameter :to, type: 'string', description: 'Destination'

    def name = 'book_flight'

    def execute(to:)
      seat = ask('Window or aisle?', choices: %w[window aisle]) or return 'No seat chosen.'
      meal = ask('Which meal?')
      "#{to}: #{seat}, #{meal}"
    end
  end

  class PlainAsker < RubyLLM::Tool
    description 'Asks'
    def name = 'plain_asker'
    def execute = "got #{ask('Which city?')}"
  end

  class Broken < RobotLab::Tool
    description 'Fails'
    def name = 'broken'
    def execute = raise('no route')
  end

  # Calls another tool's #call, so the answer never reaches the inner tool.
  class Outer < RobotLab::Tool
    description 'Delegates'
    def name = 'outer'
    def execute = Inner.new.call
  end

  class Inner < RobotLab::Tool
    description 'Asks'
    def execute = ask('Are you there?')
  end

  class Recorder < RobotLab::Hook
    self.namespace = :global
    class << self
      attr_accessor :events

      def before_tool_call(_ctx) = events << :before

      def around_tool_call(ctx)
        yield
        events << (ctx.paused? ? :paused : :finished)
      end

      def after_tool_call(ctx) = events << [:after, ctx.tool_result, ctx.tool_error]
    end
  end

  ANSWERS = { 'Window or aisle?' => { answer: 'aisle' }, 'Which meal?' => { answer: 'soup' } }.freeze

  def setup
    RobotLab.clear_hooks!
    Recorder.events = []
    @log = StringIO.new
    @original_logger = RobotLab.config.logger
    RobotLab.config.logger = Logger.new(@log)
  end

  def teardown
    RobotLab.config.logger = @original_logger
    RobotLab.clear_hooks!
  end

  def text_message(text) = RubyLLM::Message.new(role: :assistant, content: text)

  def tool_call_message(name, id: 'call_1', **arguments)
    RubyLLM::Message.new(role: :assistant, content: "calling #{name}",
                         tool_calls: { id => RubyLLM::ToolCall.new(id: id, name: name, arguments: arguments) })
  end

  # Run a robot whose model says +messages+, and return [robot, result].
  def run_script(tool, *messages, **)
    robot = build_robot(name: 'bot', local_tools: [tool], **)
    robot.chat.define_singleton_method(:generate) do |&_block|
      add_message(messages.shift || raise('no scripted response left'))
    end
    [robot, robot.run('hi', tools: :inherit)]
  end

  def book_flight_call(id: 'call_1') = tool_call_message('book_flight', id: id, to: 'Lisbon')

  def tool_results(robot) = robot.chat.messages.select { |m| m.role == :tool }.map { |m| m.content.to_s }

  def test_on_input_request_answers_a_robot_lab_tool
    asked = []
    robot, result = run_script(BookFlight.new, book_flight_call, text_message('done'),
                               on_input_request: lambda { |question|
                                 asked << [question.message, question.fields.first.choices, question.tool_call.name]
                                 ANSWERS.fetch(question.message)
                               })

    assert_equal [['Window or aisle?', %w[window aisle], 'book_flight'], ['Which meal?', nil, 'book_flight']], asked
    assert_equal ['Lisbon: aisle, soup'], tool_results(robot)
    assert_equal 'done', result.output.last.content
    assert_empty @log.string
    refute robot.chat.waiting?
  end

  def test_a_question_is_declined_without_a_handler
    robot, result = run_script(BookFlight.new, book_flight_call, text_message('done'))

    assert_equal ['No seat chosen.'], tool_results(robot)
    assert_equal 'done', result.output.last.content
    assert_match(/declined an input request from tool 'book_flight' \(Window or aisle\?\)/, @log.string)
    refute_match(/MCP|error/i, @log.string)
  end

  def test_an_ordinary_error_is_still_returned_as_text
    robot, = run_script(Broken.new, tool_call_message('broken'), text_message('done'))

    assert_equal ['Error (broken): no route'], tool_results(robot)
    assert_match(/Tool 'broken' error/, @log.string)
  end

  def test_after_tool_call_fires_once_when_the_call_finishes
    RobotLab.on(Recorder)
    run_script(BookFlight.new, book_flight_call, text_message('done'), on_input_request: ->(q) { ANSWERS[q.message] })

    assert_equal [:before, :paused, :before, :paused, :before, :finished, [:after, 'Lisbon: aisle, soup', nil]],
                 Recorder.events
  end

  def test_hooks_see_the_same_for_a_plain_ruby_llm_tool
    RobotLab.on(Recorder)
    robot, = run_script(PlainAsker.new, tool_call_message('plain_asker'), text_message('done'),
                        on_input_request: ->(_question) { { answer: 'Lisbon' } })

    assert_equal ['got Lisbon'], tool_results(robot)
    assert_equal [:before, :paused, :before, :finished, [:after, 'got Lisbon', nil]], Recorder.events
  end

  def test_callbacks_and_the_circuit_breaker_count_a_paused_call_once
    calls   = []
    results = []
    robot, = run_script(BookFlight.new, book_flight_call, text_message('done'),
                        max_tool_rounds: 1, on_input_request: ->(q) { ANSWERS[q.message] },
                        on_tool_call: ->(call) { calls << call.name }, on_tool_result: ->(result) { results << result })

    assert_equal ['book_flight'], calls
    assert_equal ['Lisbon: aisle, soup'], results
    assert_equal ['Lisbon: aisle, soup'], tool_results(robot)
  end

  def test_the_circuit_breaker_still_counts_separate_calls
    assert_raises(RobotLab::ToolLoopError) do
      run_script(BookFlight.new, book_flight_call(id: 'c1'), book_flight_call(id: 'c2'), text_message('done'),
                 max_tool_rounds: 1, on_input_request: ->(q) { ANSWERS[q.message] })
    end
  end

  def test_pauses_are_not_a_doom_loop
    robot, = run_script(BookFlight.new, book_flight_call(id: 'c1'), book_flight_call(id: 'c2'), text_message('done'),
                        doom_loop_threshold: 2, on_input_request: ->(q) { ANSWERS[q.message] })

    first, second = tool_results(robot)
    assert_equal 'Lisbon: aisle, soup', first
    assert_match(/called 2\+ times consecutively/, second)
  end

  def test_a_call_whose_answers_never_arrive_stops_the_run
    error = assert_raises(RobotLab::ToolLoopError) do
      run_script(Outer.new, tool_call_message('outer'), text_message('done'))
    end

    assert_match(/Tool 'outer' asked the same question more than 10 times \(Are you there\?\)/, error.message)
  end

  def test_count_question_tallies_each_question_of_each_call
    robot = build_robot(name: 'bot')
    asked = Hash.new(0)
    question = RubyLLM::MCP::InputRequest.new('env', { 'mode' => 'form', 'message' => 'Which?' })

    2.times { robot.send(:count_question, question, asked) }
    assert_equal({ [nil, 'env'] => 2 }, asked)
  end

  def test_resuming_tool_call_is_true_once_per_pause
    robot = build_robot(name: 'bot')
    call  = RubyLLM::ToolCall.new(id: 'c1', name: 'x', arguments: {})
    robot.send(:bridge_tool_call, call) { RubyLLM::Chat.const_get(:PAUSED) }

    assert robot.send(:resuming_tool_call?, call)
    refute robot.send(:resuming_tool_call?, call)
  end

  def test_input_request_label_without_a_tool_call
    robot = build_robot(name: 'bot')
    request = RubyLLM::MCP::InputRequest.new('k', { 'mode' => 'url', 'url' => 'https://example.com' })

    assert_equal 'an input request', robot.send(:input_request_label, request)
  end
end
