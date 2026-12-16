# frozen_string_literal: true

require "simple_flow"

module RobotLab
  # Orchestrates multiple robots in a pipeline workflow
  #
  # Network is a thin wrapper around SimpleFlow::Pipeline that provides
  # a clean DSL for defining robot workflows with sequential, parallel,
  # and conditional execution.
  #
  # == Shared Memory
  #
  # Networks provide a shared reactive memory that all robots can read and write.
  # Robots can subscribe to memory keys and be notified when values change,
  # or use blocking reads to wait for values from other robots.
  #
  # == Broadcast Messages
  #
  # Networks support a broadcast channel for network-wide announcements.
  # Use `broadcast` to send messages to all robots, and `on_broadcast` to
  # register handlers for incoming broadcasts.
  #
  # @example Sequential execution
  #   network = RobotLab.create_network(name: "pipeline") do
  #     task :analyst, analyst_robot, depends_on: :none
  #     task :writer, writer_robot, depends_on: [:analyst]
  #   end
  #
  # @example With per-task context
  #   network = RobotLab.create_network(name: "support") do
  #     task :classifier, classifier_robot, depends_on: :none
  #     task :billing, billing_robot,
  #          context: { department: "billing" },
  #          tools: [RefundTool],
  #          depends_on: :optional
  #   end
  #
  # @example Parallel execution with shared memory
  #   network = RobotLab.create_network(name: "analysis") do
  #     task :fetch, fetcher_robot, depends_on: :none
  #     task :sentiment, sentiment_robot, depends_on: [:fetch]
  #     task :entities, entity_robot, depends_on: [:fetch]
  #     task :summarize, summary_robot, depends_on: [:sentiment, :entities]
  #   end
  #
  #   # In sentiment_robot:
  #   memory.set(:sentiment, analyze_sentiment(text))
  #
  #   # In summarize_robot:
  #   results = memory.get(:sentiment, :entities, wait: 60)
  #
  # @example Broadcasting
  #   network.on_broadcast do |message|
  #     puts "Received: #{message[:event]}"
  #   end
  #
  #   network.broadcast(event: :pause, reason: "rate limit")
  #
  class Network
    include Utils
    include Runnable

    # Reserved key for broadcast messages in memory
    BROADCAST_KEY = :_network_broadcast

    # @!attribute [r] name
    #   @return [String] unique identifier for the network
    # @!attribute [r] pipeline
    #   @return [SimpleFlow::Pipeline] the underlying pipeline
    # @!attribute [r] robots
    #   @return [Hash<String, Robot>] robots in this network, keyed by name
    # @!attribute [r] memory
    #   @return [Memory] shared memory for all robots in the network
    attr_reader :name, :pipeline, :robots, :memory, :config, :parallel_mode, :hooks

    # Creates a new Network instance.
    #
    # @param name [String] unique identifier for the network
    # @param concurrency [Symbol] concurrency model (:auto, :threads, :async)
    # @param memory [Memory, nil] optional pre-configured memory instance
    # @yield Block for defining pipeline tasks
    #
    # @example
    #   network = Network.new(name: "support") do
    #     task :classifier, classifier, depends_on: :none
    #     task :billing, billing_robot, context: { dept: "billing" }, depends_on: :optional
    #   end
    #
    # :reek:ControlParameter -- `memory || ...` and `config || ...` are nil-safe defaults, not behavior selection.
    def initialize(name:, concurrency: :auto, memory: nil, config: nil, parallel_mode: :async, &)
      @name = name.to_s
      @robots = {}
      @tasks = {}
      @pipeline = SimpleFlow::Pipeline.new(concurrency: concurrency)
      @memory = memory || Memory.new(network_name: @name)
      @config = config || RunConfig.new
      @parallel_mode = parallel_mode
      @hooks = HookRegistry.new
      @broadcast_handlers = []
      @bus_poller = BusPoller.new.start

      instance_eval(&) if block_given?
    end

    # Add a robot as a pipeline task with optional per-task configuration
    #
    # @param name [Symbol] task name
    # @param robot [Robot] the robot instance
    # @param context [Hash] task-specific context (deep-merged with run params)
    # @param mcp [Symbol, Array] MCP server config (:none, :inherit, or array)
    # @param tools [Symbol, Array] tools config (:none, :inherit, or array)
    # @param memory [Memory, Hash, nil] task-specific memory
    # @param depends_on [Symbol, Array<Symbol>] dependencies (:none, :optional, or task names)
    # @return [self]
    # @raise [ArgumentError] if a task with this name already exists in the network
    #
    # @example Entry point task
    #   task :classifier, classifier_robot, depends_on: :none
    #
    # @example Task with context and tools
    #   task :billing, billing_robot,
    #        context: { department: "billing", escalation: 2 },
    #        tools: [RefundTool, InvoiceTool],
    #        depends_on: :optional
    #
    # @example Task with dependencies
    #   task :writer, writer_robot, depends_on: [:analyst]
    #
    # :reek:LongParameterList -- one keyword per documented per-task option.
    def task(name, robot, context: {}, mcp: :none, tools: :none, memory: nil, config: nil, depends_on: :none,
             poller_group: :default)
      task_key = name.to_s
      raise ArgumentError, "Task '#{name}' already exists in network '#{@name}'" if @tasks.key?(task_key)

      task_wrapper = Task.new(
        name: name,
        robot: robot,
        context: context,
        mcp: mcp,
        tools: tools,
        memory: memory,
        config: config,
        network: self
      )

      attach_bus_poller(robot, poller_group)

      @robots[task_key] = robot
      @tasks[task_key] = task_wrapper
      @pipeline.step(name, task_wrapper, depends_on: depends_on)
      self
    end

    # Define a parallel execution block
    #
    # @param name [Symbol, nil] optional name for the parallel group
    # @param depends_on [Symbol, Array] dependencies for this group
    # @yield Block containing step definitions. The block is evaluated by
    #   SimpleFlow's ParallelBlock, which supports +step+ (not +task+).
    # @return [self]
    #
    # @example Named parallel group
    #   parallel :fetch_data, depends_on: :validate do
    #     step :fetch_orders, orders_robot
    #     step :fetch_products, products_robot
    #   end
    #   task :process, processor, depends_on: :fetch_data
    #
    def parallel(name = nil, depends_on: :none, &)
      @pipeline.parallel(name, depends_on: depends_on, &)
      self
    end

    # Run the network with the given context
    #
    # All robots share the network's memory during execution. The memory
    # is passed to each robot and can be used for inter-robot communication.
    #
    # @param run_context [Hash] context passed to all robots (message:, user_id:, etc.)
    # @return [SimpleFlow::Result] final pipeline result
    #
    # @example
    #   result = network.run(message: "I need help with billing", user_id: 123)
    #   result.value  # => RobotResult from last robot
    #   result.context[:classifier]  # => RobotResult from classifier
    #
    # :reek:TooManyStatements -- linear assembly of run params and hook context before dispatch.
    def run(message = nil, **run_context)
      # Runnable protocol: accept a positional message like Robot#run does, so
      # callers can `run(msg, ...)` uniformly. `run(message: msg)` still works.
      run_context[:message] = message unless message.nil?

      # Include shared memory in run params so robots can access it
      run_context[:network_memory] = @memory
      run_context[:network] = self

      # Pass network's config so robots can inherit it
      run_context[:network_config] = @config unless @config.empty?

      context = NetworkRunHookContext.new(
        network: self,
        context: run_context,
        memory: @memory,
        config: @config
      )

      RobotLab::Hooks.run(:network_run, context, registries: [RobotLab.hooks, @hooks]) do
        run_params = context.context
        if @parallel_mode == :ractor
          run_with_ractor_scheduler(run_params)
        else
          initial_result = SimpleFlow::Result.new(
            run_params,
            context: { run_params: run_params }
          )
          @pipeline.call_parallel(initial_result, max_concurrent: @config.max_concurrent_robots)
        end
      end
    end

    # Runnable protocol: the network's robots as an Array (in pipeline order),
    # and the network? predicate. (`robots` itself stays a name=>robot Hash.)
    #
    # @return [Array<Robot>]
    def crew
      robots.values
    end

    # @return [Boolean] always true for a Network
    def network?
      true
    end

    def on(handler_class, context: nil)
      @hooks.on(handler_class, context: context)
    end

    # Broadcast a message to all robots in the network.
    #
    # This sends a network-wide message that all robots subscribed via
    # `on_broadcast` will receive asynchronously.
    #
    # @param payload [Hash] the message payload
    # @return [self]
    #
    # @example Pause all robots
    #   network.broadcast(event: :pause, reason: "rate limit hit")
    #
    # @example Signal completion
    #   network.broadcast(event: :phase_complete, phase: "analysis")
    #
    def broadcast(payload)
      message = {
        payload: payload,
        network: @name,
        timestamp: Time.now
      }

      # Notify handlers asynchronously
      @broadcast_handlers.each do |handler|
        dispatch_async { handler.call(message) }
      end

      # Also set in memory so robots can subscribe via memory.subscribe
      @memory.set(BROADCAST_KEY, message)

      self
    end

    # Register a handler for broadcast messages.
    #
    # The handler is called asynchronously whenever `broadcast` is called.
    #
    # @yield [Hash] the broadcast message with :payload, :network, :timestamp
    # @return [self]
    #
    # @example
    #   network.on_broadcast do |message|
    #     case message[:payload][:event]
    #     when :pause
    #       pause_current_work
    #     when :resume
    #       resume_work
    #     end
    #   end
    #
    def on_broadcast(&block)
      raise ArgumentError, "Block required for on_broadcast" unless block_given?

      @broadcast_handlers << block
      self
    end

    # Reset the shared memory.
    #
    # Clears all values in the network's shared memory. This is useful
    # between runs if you want to start with a fresh memory state.
    #
    # @return [self]
    #
    def reset_memory
      @memory.reset
      self
    end

    # Get a robot by name
    #
    # @param name [String, Symbol]
    # @return [Robot, nil]
    #
    def robot(name)
      @robots[name.to_s]
    end

    # @!method [](name)
    #   Alias for {#robot}.
    #   @param name [String, Symbol] the robot name
    #   @return [Robot, nil]
    alias [] robot

    # Get all robots in the network
    #
    # @return [Array<Robot>]
    #
    def available_robots
      @robots.values
    end

    # Add a robot to the network without adding it as a task
    #
    # Useful for dynamically adding robots that will be referenced later.
    #
    # @param robot [Robot] the robot instance to add
    # @return [self]
    # @raise [ArgumentError] if a robot with the same name already exists
    #
    def add_robot(robot)
      name = robot.name
      if @robots.key?(name)
        raise ArgumentError, "Robot '#{name}' already exists in network '#{@name}'"
      end

      @robots[name] = robot
      self
    end

    # Remove a dynamically-added robot from the network by name. Returns the
    # removed robot, or nil if no robot by that name was present.
    #
    # Only removes the robot from the crew (`@robots`); it does not rewrite the
    # pipeline, so callers should not remove a robot that is a pipeline task.
    #
    # @param name [String, Symbol] the robot's name
    # @return [Robot, nil]
    #
    def remove_robot(name)
      @robots.delete(name.to_s)
    end

    # Visualize the pipeline as ASCII
    #
    # @return [String, nil]
    #
    def visualize
      @pipeline.visualize_ascii
    end

    # Export pipeline to Mermaid format
    #
    # @return [String, nil]
    #
    def to_mermaid
      @pipeline.visualize_mermaid
    end

    # Export pipeline to DOT format (Graphviz)
    #
    # @return [String, nil]
    #
    def to_dot
      @pipeline.visualize_dot
    end

    # Get the execution plan
    #
    # @return [String, nil]
    #
    def execution_plan
      @pipeline.execution_plan
    end

    # Converts the network to a hash representation
    #
    # @return [Hash]
    #
    def to_h
      {
        name: name,
        robots: @robots.keys,
        tasks: @tasks.keys,
        optional_tasks: @pipeline.optional_steps.to_a,
        config: (@config.empty? ? nil : @config.to_json_hash)
      }.compact
    end

    private

    # Register a poller group and hand the network's shared poller to a robot.
    #
    # @param robot [Robot] the robot joining the network
    # @param poller_group [Symbol] the poller group the robot belongs to
    # @return [void]
    def attach_bus_poller(robot, poller_group)
      @bus_poller.add_group(poller_group)
      robot.assign_bus_poller(@bus_poller, group: poller_group) if robot.respond_to?(:assign_bus_poller, true)
    end

    def run_with_ractor_scheduler(run_context)
      unless RobotLab.extension_loaded?(:ractor)
        raise RobotLab::DependencyError,
              "parallel_mode: :ractor requires the robot_lab-ractor gem. " \
              "Add `gem 'robot_lab-ractor'` to your Gemfile."
      end
      # RactorTaskKeys is the one place task names are translated to and from the scheduler's names:
      # by task name when the loaded robot_lab-ractor's RobotSpec carries one, by robot name for older releases.
      keys      = RactorTaskKeys.for(@tasks.transform_values { |task_wrapper| task_wrapper.robot.name }, RobotSpec)
      entries   = ractor_pipeline_entries(keys)
      scheduler = RactorNetworkScheduler.new(memory: @memory)
      begin
        keys.results_by_task(scheduler.run_pipeline(entries, message: run_context[:message].to_s))
      ensure
        # run_pipeline raises when a robot fails; always release the worker Ractors.
        scheduler.shutdown
      end
    end

    # @return [Hash{String => Array<String>}] task name => names of the tasks it depends on
    def ractor_task_dependencies
      graph = @pipeline.step_dependencies # { task_sym => [dep_sym, ...] }
      @tasks.keys.to_h { |task_name| [task_name, (graph[task_name.to_sym] || []).map(&:to_s)] }
    end

    # Scheduler entries for every task. Raises before building any spec when a
    # dependency could never be satisfied (see RactorTaskKeys#validate!).
    def ractor_pipeline_entries(keys)
      dependencies = ractor_task_dependencies
      keys.validate!(dependencies, network: @name)

      @tasks.map do |task_name, task_wrapper|
        {
          spec:       build_robot_spec(task_wrapper, **keys.spec_fields(task_name)),
          depends_on: keys.depends_on(dependencies.fetch(task_name))
        }
      end
    end

    # RobotSpec#name stays the robot's own name: the worker Ractor builds the
    # robot with it. +extra+ carries the task name when the spec has a field for it.
    # :reek:FeatureEnvy -- snapshotting a robot's identity fields into a Ractor-shareable spec is this method's job.
    def build_robot_spec(task_wrapper, **extra)
      robot = task_wrapper.robot
      RobotSpec.new(
        name:          robot.name.freeze,
        template:      robot.template&.to_s&.freeze,
        system_prompt: robot.system_prompt&.freeze,
        config_hash:   RactorBoundary.freeze_deep(robot.config.to_json_hash),
        hook_classes:  ractor_hook_classes_for(robot),
        **extra
      )
    end

    def ractor_hook_classes_for(robot)
      [RobotLab.hooks, @hooks, robot.hooks]
        .flat_map { |registry| registry.registrations.map(&:handler_class) }
        .uniq
        .freeze
    end
  end
end
