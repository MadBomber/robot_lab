# frozen_string_literal: true

# Message doubles for the history-shrinking tests. They quack like
# RubyLLM::Message as far as the shrinking strategies look: role, content and
# tool_calls.
module HistoryFixtures
  FakeMsg = Struct.new(:role, :content, :tool_calls)

  def msg(role, content, tool_calls = nil) = FakeMsg.new(role.to_sym, content, tool_calls)

  def system_msg(content = "You are helpful.") = msg(:system, content)
  def user_msg(content)                        = msg(:user, content)
  def assistant_msg(content)                   = msg(:assistant, content)
  def tool_result_msg(content = '{"ok":true}') = msg(:tool, content)

  # An assistant message that dispatches a tool call (pinned even with text).
  def tool_call_msg(content = nil) = msg(:assistant, content, { "call_1" => :lookup })

  # system + n alternating user/assistant turns: "q1", "a1", "q2", "a2", ...
  def conversation(turns, system: true)
    history = system ? [system_msg] : []
    (1..turns).each { |n| history.push(user_msg("q#{n}"), assistant_msg("a#{n}")) }
    history
  end

  def contents(messages) = messages.map(&:content)

  # Run a block with RobotLab's logger captured; returns the logged text.
  def capture_log
    original = RobotLab.config.logger
    io = StringIO.new
    RobotLab.config.logger = Logger.new(io)
    yield
    io.string
  ensure
    RobotLab.config.logger = original
  end

  # Run a block with the optional 'classifier' gem made unloadable, the way
  # history_compressor_test does. Anything that needs it raises DependencyError.
  def without_classifier
    original = RobotLab::TextAnalysis.method(:load_classifier_gem)
    RobotLab::TextAnalysis.define_singleton_method(:load_classifier_gem) { raise LoadError }
    yield
  ensure
    RobotLab::TextAnalysis.define_singleton_method(:load_classifier_gem, &original)
  end
end
