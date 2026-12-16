# frozen_string_literal: true

require "test_helper"

class RobotLab::Network::RactorTaskKeysTest < Minitest::Test
  RactorTaskKeys = RobotLab::Network::RactorTaskKeys

  ROBOT_NAMES = { "draft" => "writer", "review" => "reviewer" }.freeze

  def task_keyed(robot_names = ROBOT_NAMES)
    RactorTaskKeys.new(robot_names)
  end

  def robot_keyed(robot_names = ROBOT_NAMES)
    RactorTaskKeys::ByRobotName.new(robot_names)
  end

  # --- task_keyed? ----------------------------------------------------------

  def test_task_keyed_detects_a_spec_class_with_a_task_name_member
    assert RactorTaskKeys.task_keyed?(Data.define(:name, :task_name))
    refute RactorTaskKeys.task_keyed?(Data.define(:name))
  end

  # --- for --------------------------------------------------------------------

  def test_for_picks_the_translator_that_matches_the_spec_class
    assert_instance_of RactorTaskKeys, RactorTaskKeys.for(ROBOT_NAMES, Data.define(:name, :task_name))
    assert_instance_of RactorTaskKeys::ByRobotName, RactorTaskKeys.for(ROBOT_NAMES, Data.define(:name))
  end

  # --- key_for ----------------------------------------------------------------

  def test_key_for_is_the_task_name_when_the_scheduler_keys_on_tasks
    assert_equal "draft", task_keyed.key_for("draft")
  end

  def test_key_for_is_the_robot_name_when_the_scheduler_keys_on_robots
    assert_equal "writer", robot_keyed.key_for("draft")
  end

  # --- depends_on -------------------------------------------------------------

  def test_depends_on_is_none_without_dependencies
    assert_equal :none, task_keyed.depends_on([])
    assert_equal :none, robot_keyed.depends_on([])
  end

  def test_depends_on_keeps_task_names_when_the_scheduler_keys_on_tasks
    assert_equal %w[draft review], task_keyed.depends_on(%w[draft review])
  end

  def test_depends_on_translates_to_robot_names_when_the_scheduler_keys_on_robots
    assert_equal %w[writer reviewer], robot_keyed.depends_on(%w[draft review])
  end

  # --- spec_fields ------------------------------------------------------------

  def test_spec_fields_carry_the_task_name_only_when_the_spec_accepts_it
    assert_equal({ task_name: "draft" }, task_keyed.spec_fields("draft"))
    assert_predicate task_keyed.spec_fields("draft")[:task_name], :frozen?
    assert_empty robot_keyed.spec_fields("draft")
  end

  # --- results_by_task --------------------------------------------------------

  def test_results_by_task_passes_task_keyed_results_through
    results = { "draft" => "text", "review" => "ok" }

    assert_equal results, task_keyed.results_by_task(results)
  end

  def test_results_by_task_translates_robot_names_back_to_task_names
    assert_equal({ "draft" => "text", "review" => "ok" },
                 robot_keyed.results_by_task({ "writer" => "text", "reviewer" => "ok" }))
  end

  # --- unknown_dependencies / shared_robot_names (pure) -----------------------

  def test_unknown_dependencies_lists_task_dependency_pairs_that_name_no_task
    assert_equal [%w[review ghost]], task_keyed.unknown_dependencies({ "draft" => [], "review" => %w[draft ghost] })
    assert_empty task_keyed.unknown_dependencies({ "draft" => [], "review" => ["draft"] })
  end

  def test_shared_robot_names_groups_tasks_by_a_robot_name_they_share
    keys = robot_keyed({ "draft" => "writer", "revise" => "writer", "review" => "reviewer" })

    assert_equal({ "writer" => %w[draft revise] }, keys.shared_robot_names)
    assert_empty robot_keyed.shared_robot_names
  end

  # --- validate! --------------------------------------------------------------

  def test_validate_accepts_resolvable_dependencies
    assert_nil task_keyed.validate!({ "draft" => [], "review" => ["draft"] })
    assert_nil robot_keyed.validate!({ "draft" => [], "review" => ["draft"] })
  end

  def test_validate_rejects_a_dependency_that_names_no_task
    [task_keyed, robot_keyed].each do |keys|
      error = assert_raises(RobotLab::ConfigurationError) { keys.validate!({ "draft" => [], "review" => ["ghost"] }) }

      assert_match(/task 'review' depends on 'ghost'/, error.message)
      assert_match(/could never run/, error.message)
    end
  end

  def test_validate_rejects_shared_robot_names_when_the_scheduler_keys_on_robots
    keys  = robot_keyed({ "draft" => "writer", "revise" => "writer" })
    error = assert_raises(RobotLab::DependencyError) { keys.validate!({ "draft" => [], "revise" => ["draft"] }) }

    assert_match(/tasks 'draft', 'revise' share the robot name 'writer'/, error.message)
    assert_match(/robot_lab-ractor/, error.message)
  end

  def test_validate_allows_shared_robot_names_when_the_scheduler_keys_on_tasks
    keys = task_keyed({ "draft" => "writer", "revise" => "writer" })

    assert_nil keys.validate!({ "draft" => [], "revise" => ["draft"] })
  end
end
