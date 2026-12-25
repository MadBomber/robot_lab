# frozen_string_literal: true

require 'test_helper'

# Cancelled and timed-out tool calls, end to end through Robot#run with a
# scripted model: a cancellation stops the run instead of reaching the model
# as an error, hooks see it but cannot swallow it, and the robot stays usable.
class RobotLab::Robot::ToolCancellationTest < Minitest::Test
  # Tool timeouts arrived in ruby_llm 2.3.
  TOOL_TIMEOUTS = RubyLLM::Tool.respond_to?(:timeout)

  # Cancels its robot's chat, then waits as a tool that notices would.
  class Cancels < RobotLab::Tool
    description 'Is cancelled while it runs'
    def name = 'slow'

    def execute
      robot.cancel
      RubyLLM::Support::Cancellation.check
      'finished'
    end
  end

  class PlainCancels < RubyLLM::Tool
    description 'Raises the cancellation itself'
    def name = 'slow'
    def execute = raise(RubyLLM::CancelledError)
  end

  class Swallower < RobotLab::Hook
    self.namespace = :global
    class << self
      attr_accessor :events

      def around_tool_call(ctx)
        yield
        events << [ctx.cancelled?, ctx.paused?, ctx.tool_result, ctx.tool_error]
        ctx.tool_result = 'replaced'
      rescue StandardError => e
        events << [:swallowed, e.class]
      end

      def after_tool_call(_ctx) = events << :after
      def on_error(ctx) = events << [:on_error, ctx.error.class]
    end
  end

  def setup
    RobotLab.clear_hooks!
    Swallower.events = []
    @log = StringIO.new
    @original_logger = RobotLab.config.logger
    RobotLab.config.logger = Logger.new(@log)
  end

  def teardown
    RobotLab.config.logger = @original_logger
    RobotLab.clear_hooks!
  end

  def text_message(text) = RubyLLM::Message.new(role: :assistant, content: text)

  def tool_call_message(name = 'slow', **arguments)
    RubyLLM::Message.new(role: :assistant, content: "calling #{name}",
                         tool_calls: { 'c1' => RubyLLM::ToolCall.new(id: 'c1', name: name, arguments: arguments) })
  end

  # A robot whose model says +messages+, one per request.
  def scripted_robot(tool, *messages, name: 'bot', **)
    build_robot(name: name, local_tools: [tool], **).tap do |robot|
      robot.chat.define_singleton_method(:generate) do |&_block|
        add_message(messages.shift || raise('no scripted response left'))
      end
    end
  end

  def tool_results(robot) = robot.chat.messages.select { |m| m.role == :tool }.map { |m| m.content.to_s }

  def test_cancelling_stops_the_run_and_the_robot_can_run_again
    robot = scripted_robot(Cancels.new, tool_call_message, text_message('next answer'))

    assert_raises(RubyLLM::CancelledError) { robot.run('hi', tools: :inherit) }
    refute robot.cancelled?
    refute_match(/Error \(slow\)/, tool_results(robot).join)
    assert_empty @log.string
    assert_equal 'next answer', robot.run('again', tools: :inherit).reply
  end

  def test_a_cancelled_call_among_concurrent_calls_stops_the_run
    robot = scripted_robot(Cancels.new, tool_call_message, text_message('unreached'))
    robot.chat.with_tool_options(concurrency: :threads)

    assert_raises(RubyLLM::CancelledError) { robot.run('hi', tools: :inherit) }
  end

  def test_cancelling_from_on_input_request_stops_the_run
    asker = build_tool(name: 'asker') { 'unused' }
    asker.define_singleton_method(:execute) { |**| ask('Which?') }
    robot = nil
    robot = scripted_robot(asker, tool_call_message('asker'), text_message('unreached'),
                           on_input_request: ->(_question) { robot.cancel && nil })

    assert_raises(RubyLLM::CancelledError) { robot.run('hi', tools: :inherit) }
  end

  def test_hooks_see_a_cancelled_call_but_cannot_swallow_it
    [Cancels, PlainCancels].each do |tool_class|
      Swallower.events = []
      robot = scripted_robot(tool_class.new, tool_call_message, text_message('unreached'))

      assert_raises(RubyLLM::CancelledError, tool_class.name) do
        robot.run('hi', tools: :inherit, hooks: Swallower)
      end
      assert_equal [[true, false, nil, nil], [:on_error, RubyLLM::CancelledError]], Swallower.events, tool_class.name
    end
  end

  def test_a_cancelled_run_releases_its_budget_reservation
    robot = scripted_robot(Cancels.new, tool_call_message, token_budget: 1_000)

    assert_raises(RubyLLM::CancelledError) { robot.run('hi', tools: :inherit) }
    assert_equal 1_000, robot.budget_ledger.remaining(:tokens)
  end

  def test_a_cancelled_robot_is_a_failed_result_in_a_network_and_the_network_goes_on
    first  = scripted_robot(Cancels.new, tool_call_message, name: 'first')
    second = scripted_robot(Cancels.new, text_message('still ran'), name: 'second')
    network = build_network(name: 'net') do
      task :first, first, depends_on: :none, tools: :inherit
      task :second, second, depends_on: [:first]
    end

    result = network.run(message: 'go')

    assert result.context[:first].failed?
    assert_equal 'RubyLLM::CancelledError', result.context[:first].error[:class]
    assert_equal 'still ran', result.value.reply
  end

  def test_a_worker_that_is_cancelled_stops_the_lead
    worker = scripted_robot(Cancels.new, tool_call_message, name: 'worker')
    lead   = scripted_robot(RobotLab::Delegate.new(workers: [worker]),
                            tool_call_message('delegate', worker: 'worker', task: 'look'), name: 'lead')

    assert_raises(RubyLLM::CancelledError) { lead.run('hi', tools: :inherit) }
  end

  def test_a_tool_timeout_is_reported_as_ruby_llm_reports_it
    skip 'tool timeouts need ruby_llm 2.3' unless TOOL_TIMEOUTS

    robot_lab, plain = [RobotLab::Tool, RubyLLM::Tool].map do |base|
      tool  = sleepy_tool(base)
      robot = scripted_robot(tool, tool_call_message, text_message('moved on'))
      assert_equal 'moved on', robot.run('hi', tools: :inherit).reply
      tool_results(robot)
    end

    assert_equal plain, robot_lab
    assert_match(/ran past its 0\.1-second timeout/, robot_lab.first)
    assert_empty @log.string
  end

  def test_hooks_see_a_timed_out_robot_lab_tool_as_cancelled
    skip 'tool timeouts need ruby_llm 2.3' unless TOOL_TIMEOUTS

    robot = scripted_robot(sleepy_tool(RobotLab::Tool), tool_call_message, text_message('moved on'))
    robot.run('hi', tools: :inherit, hooks: Swallower)

    assert_equal [[true, false, nil, nil]], Swallower.events
    assert_match(/ran past its 0\.1-second timeout/, tool_results(robot).first)
  end

  def sleepy_tool(base)
    Class.new(base) do
      description 'Sleeps past its timeout'
      timeout 0.1
      def name = 'slow'
      def execute = sleep(5)
    end.new
  end
end
