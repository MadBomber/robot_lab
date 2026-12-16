# frozen_string_literal: true

require "test_helper"
require "timeout"

# Network#run with parallel_mode: :ractor, against a stand-in for the
# robot_lab-ractor extension (core's suite does not load the real one, and a
# real worker Ractor cannot build a Robot). The stand-in scheduler reproduces
# the extension's keying, readiness and message rules without Ractors, in two
# shapes: the released one, whose RobotSpec has no task name and which keys on
# the robot's name, and the one that keys on RobotSpec#task_name.
class RobotLab::NetworkRactorTest < Minitest::Test
  LegacySpec = Data.define(:name, :template, :system_prompt, :config_hash, :hook_classes) do
    def key = name
  end

  TaskSpec = Data.define(:name, :template, :system_prompt, :config_hash, :hook_classes, :task_name) do
    def initialize(task_name: nil, **) = super

    def key = task_name || name
  end

  FAKE_CONSTANTS = %i[RactorNetworkScheduler RobotSpec RactorBoundary].freeze

  module FakeBoundary
    def self.freeze_deep(obj) = Ractor.make_shareable(obj)
  end

  # Same algorithm as RobotLab::RactorNetworkScheduler#run_pipeline, run inline.
  class FakeScheduler
    attr_reader :received, :specs

    def initialize(**)
      @received = {}
      @specs    = []
    end

    def run_pipeline(entries, message:)
      completed = {}
      remaining = entries.dup
      until remaining.empty?
        ready, remaining = remaining.partition { |entry| names(entry).all? { |dep| completed.key?(dep) } }
        raise RobotLab::Error, "Circular dependency or unresolvable deps in RactorNetworkScheduler" if ready.empty?

        ready.each { |entry| completed[entry[:spec].key] = execute(entry, completed, message) }
      end
      completed
    end

    def shutdown; end

    private

    def names(entry) = entry[:depends_on] == :none ? [] : entry[:depends_on]

    def execute(entry, completed, message)
      spec  = entry[:spec]
      input = names(entry).empty? ? message : names(entry).map { |dep| completed.fetch(dep) }.join("+")
      @specs << spec
      @received[spec.key] = input
      "#{spec.name}(#{input})"
    end
  end

  def setup
    @writer   = build_robot(name: "writer")
    @reviewer = build_robot(name: "reviewer")
    @editor   = build_robot(name: "editor")
  end

  # --- the reported bug -------------------------------------------------------

  # Regression for #117: `depends_on` named the task (:draft) while the
  # scheduler filed the result under the robot's name ("writer"), so :review
  # never became ready.
  def test_dependent_runs_when_task_names_differ_from_robot_names
    each_extension_shape do |spec_class|
      results = run_network(spec_class, two_step_network)

      assert_equal({ "draft" => "writer(go)", "review" => "reviewer(writer(go))" }, results, spec_class.name)
    end
  end

  def test_fan_in_over_differently_named_tasks
    network = ractor_network
              .task(:draft, @writer)
              .task(:check, @reviewer)
              .task(:final, @editor, depends_on: %i[draft check])

    each_extension_shape do |spec_class|
      results = run_network(spec_class, network)

      assert_equal "editor(writer(go)+reviewer(go))", results["final"], spec_class.name
      assert_equal %w[draft check final], results.keys
    end
  end

  def test_results_are_unchanged_when_task_and_robot_names_match
    network = ractor_network.task(:writer, @writer).task(:reviewer, @reviewer, depends_on: :writer)

    each_extension_shape do |spec_class|
      assert_equal({ "writer" => "writer(go)", "reviewer" => "reviewer(writer(go))" }, run_network(spec_class, network))
    end
  end

  # --- what reaches the scheduler ---------------------------------------------

  def test_spec_keeps_the_robot_name_and_adds_the_task_name_when_supported
    scheduler = FakeScheduler.new
    run_network(TaskSpec, two_step_network, scheduler: scheduler)

    assert_equal %w[writer reviewer], scheduler.specs.map(&:name)
    assert_equal %w[draft review],    scheduler.specs.map(&:task_name)
    assert(scheduler.specs.all? { |spec| Ractor.shareable?(spec) })
  end

  def test_released_extension_gets_dependencies_translated_to_robot_names
    scheduler = FakeScheduler.new
    run_network(LegacySpec, two_step_network, scheduler: scheduler)

    assert_equal({ "writer" => "go", "reviewer" => "writer(go)" }, scheduler.received)
  end

  # --- one robot, several tasks -----------------------------------------------

  def test_one_robot_serving_two_tasks_runs_when_the_scheduler_keys_on_tasks
    assert_equal({ "draft" => "writer(go)", "revise" => "writer(writer(go))" }, run_network(TaskSpec, shared_robot_network))
  end

  def test_one_robot_serving_two_tasks_is_rejected_on_the_released_extension
    scheduler = FakeScheduler.new
    error = assert_raises(RobotLab::DependencyError) { run_network(LegacySpec, shared_robot_network, scheduler: scheduler) }

    assert_match(/tasks 'draft', 'revise' share the robot name 'writer'/, error.message)
    assert_empty scheduler.received, "nothing may be dispatched once the network is known to be unrunnable"
  end

  # --- dependencies that can never be satisfied -------------------------------

  def test_dependency_on_an_unknown_task_raises_instead_of_waiting
    network = ractor_network("pipeline").task(:draft, @writer, depends_on: :ghost)

    each_extension_shape do |spec_class|
      scheduler = FakeScheduler.new
      error = assert_raises(RobotLab::ConfigurationError) { run_network(spec_class, network, scheduler: scheduler) }

      assert_match(/Network 'pipeline'.*task 'draft' depends on 'ghost'/, error.message)
      assert_empty scheduler.received
    end
  end

  # A `parallel` block's steps are not tasks, so nothing in Ractor mode would
  # ever complete them.
  def test_dependency_on_a_parallel_group_raises_instead_of_waiting
    network = ractor_network("pipeline")
              .parallel(:fetch) { step :orders, ->(result) { result } }
              .task(:draft, @writer, depends_on: :fetch)

    error = assert_raises(RobotLab::ConfigurationError) { run_network(TaskSpec, network) }

    assert_match(/task 'draft' depends on 'orders'/, error.message)
  end

  def test_circular_dependency_raises_instead_of_waiting
    network = ractor_network.task(:draft, @writer, depends_on: :review).task(:review, @reviewer, depends_on: :draft)

    each_extension_shape do |spec_class|
      error = assert_raises(RobotLab::Error) { run_network(spec_class, network) }

      assert_match(/Circular dependency/, error.message)
    end
  end

  private

  def ractor_network(name = "n")
    RobotLab::Network.new(name: name, parallel_mode: :ractor)
  end

  def two_step_network
    ractor_network.task(:draft, @writer).task(:review, @reviewer, depends_on: :draft)
  end

  def shared_robot_network
    ractor_network.task(:draft, @writer).task(:revise, @writer, depends_on: :draft)
  end

  def each_extension_shape(&) = [LegacySpec, TaskSpec].each(&)

  # A regression here used to mean "never dispatched": fail fast, never hang.
  def run_network(spec_class, network, scheduler: FakeScheduler.new)
    with_fake_ractor_extension(spec_class, scheduler) do
      Timeout.timeout(10) { network.run(message: "go") }
    end
  end

  # Pretends robot_lab-ractor is loaded: RobotSpec is +spec_class+ and
  # RactorNetworkScheduler.new returns +scheduler+. Restores both afterwards.
  def with_fake_ractor_extension(spec_class, scheduler)
    scheduler_class = Class.new { define_singleton_method(:new) { |**| scheduler } }
    fakes = [scheduler_class, spec_class, FakeBoundary]
    FAKE_CONSTANTS.zip(fakes) { |name, fake| RobotLab.const_set(name, fake) }
    RobotLab.register_extension(:ractor, scheduler_class)
    yield
  ensure
    RobotLab.instance_variable_get(:@extensions).delete(:ractor)
    FAKE_CONSTANTS.each { |name| RobotLab.send(:remove_const, name) if RobotLab.const_defined?(name, false) }
  end
end
