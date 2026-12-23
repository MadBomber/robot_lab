# frozen_string_literal: true

module RobotLab
  class Network
    # Translates between a network's task names and the names the Ractor
    # scheduler (RactorNetworkScheduler, from the robot_lab-ractor gem) files
    # results under and matches +depends_on+ against.
    #
    # A network's dependencies name tasks. A scheduler whose RobotSpec has a
    # +task_name+ member keys on task names too: this class sends the task
    # name along in the spec and has nothing else to translate. An older
    # scheduler keys on the robot's name only; ByRobotName handles that one.
    # Build the right translator with RactorTaskKeys.for.
    #
    # Every method works on plain Strings and Hashes, so the translation is
    # the same wherever it is needed and can be tested without a scheduler.
    class RactorTaskKeys
      # @param spec_class [Class] the extension's RobotSpec
      # @return [Boolean] true when the scheduler can key on task names
      def self.task_keyed?(spec_class)
        spec_class.members.include?(:task_name)
      end

      # @param robot_names [Hash{String => String}] task name => its robot's name
      # @param spec_class [Class] the extension's RobotSpec
      # @return [RactorTaskKeys] the translator for the loaded extension
      def self.for(robot_names, spec_class)
        (task_keyed?(spec_class) ? self : ByRobotName).new(robot_names)
      end

      # @param robot_names [Hash{String => String}] task name => its robot's name
      def initialize(robot_names)
        @robot_names = robot_names
      end

      # @param task_name [String]
      # @return [String] the name the scheduler knows this task by
      def key_for(task_name)
        task_name
      end

      # @param task_names [Array<String>] the tasks a task depends on
      # @return [Symbol, Array<String>] the scheduler's +depends_on+ value
      def depends_on(task_names)
        keys = task_names.map { |task_name| key_for(task_name) }
        keys.empty? ? :none : keys
      end

      # @param task_name [String]
      # @return [Hash] the RobotSpec fields that carry the task name (frozen, Ractor-shareable)
      def spec_fields(task_name)
        { task_name: -task_name }
      end

      # @param results [Hash{String => String}] the scheduler's results, by its own keys
      # @return [Hash{String => String}] the same results keyed by task name
      def results_by_task(results)
        results
      end

      # Reject a network the scheduler could never finish, before anything is
      # dispatched.
      #
      # @param dependencies [Hash{String => Array<String>}] task name => the tasks it depends on
      # @param network [String, nil] the network's name, for the message
      # @return [nil]
      # @raise [ConfigurationError] when a dependency names no task
      def validate!(dependencies, network: nil)
        unknown = unknown_dependencies(dependencies)
        return if unknown.empty?

        pairs = unknown.map { |task_name, dependency| "task '#{task_name}' depends on '#{dependency}'" }.join("; ")
        raise ConfigurationError,
              "#{prefix(network)}#{pairs}, which is not a task in this network, so it could never run. " \
              "In Ractor mode depends_on must name a step added with `task`; steps inside a `parallel` block are not dispatched."
      end

      # @param dependencies [Hash{String => Array<String>}]
      # @return [Array<Array(String, String)>] [task, dependency] pairs whose dependency names no task
      def unknown_dependencies(dependencies)
        task_names = @robot_names.keys
        dependencies.flat_map { |task_name, needed| [task_name].product(needed - task_names) }
      end

      private

      attr_reader :robot_names

      def prefix(network)
        network ? "Network '#{network}' (parallel_mode: :ractor): " : "parallel_mode: :ractor: "
      end

      # Translator for robot_lab-ractor releases whose RobotSpec has no
      # +task_name+ (0.6.1 and earlier): the scheduler keys on the robot's
      # name, so dependencies go out as robot names and results come back to
      # be re-keyed by task. That is ambiguous when two tasks' robots share a
      # name, so #validate! rejects such a network instead of letting it run
      # with crossed results.
      class ByRobotName < RactorTaskKeys
        # @return [String] the task's robot's name
        def key_for(task_name)
          robot_names.fetch(task_name)
        end

        # @return [Hash] empty: the spec has no field for the task name
        def spec_fields(_task_name)
          {}
        end

        # @param results [Hash{String => String}] results keyed by robot name
        # @return [Hash{String => String}] the same results keyed by task name
        def results_by_task(results)
          tasks_by_robot = robot_names.invert
          results.transform_keys { |robot_name| tasks_by_robot.fetch(robot_name, robot_name) }
        end

        # @raise [ConfigurationError] when a dependency names no task
        # @raise [DependencyError] when tasks share a robot name, which this scheduler cannot tell apart
        def validate!(dependencies, network: nil)
          super
          shared = shared_robot_names
          return if shared.empty?

          groups = shared.map { |robot_name, task_names| "tasks #{quoted(task_names)} share the robot name '#{robot_name}'" }
          raise DependencyError,
                "#{prefix(network)}#{groups.join('; ')}. The installed robot_lab-ractor keys results by robot name and " \
                "cannot tell them apart. Upgrade robot_lab-ractor to a release whose RobotSpec has task_name, " \
                "give the robots distinct names, or use parallel_mode: :async."
        end

        # @return [Hash{String => Array<String>}] robot name => the tasks using it, for names used more than once
        def shared_robot_names
          robot_names.keys.group_by { |task_name| key_for(task_name) }.select { |_robot_name, task_names| task_names.size > 1 }
        end

        private

        def quoted(names)
          names.map { |name| "'#{name}'" }.join(", ")
        end
      end
    end
  end
end
