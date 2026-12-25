# frozen_string_literal: true

module RobotLab
  # Tool that lets a lead robot's LLM decide, mid-run, to hand a sub-task to
  # one of a fixed set of worker robots and get the worker's answer back.
  #
  # Robot#delegate is the code-driven form: Ruby decides who does what.
  # Delegate is the model-driven form: the lead's LLM sees the workers and
  # their descriptions, and calls this tool when a sub-task is worth handing
  # off — typically routine inspection work sent to a smaller, cheaper model.
  #
  # == Guarding against lost context
  #
  # When the lead rephrases a request for a worker, clues can be lost (a
  # novel becomes a film). With +forward_request: true+ (the default) every
  # delegated task carries the lead's most recent user request verbatim, so
  # the worker sees what the sub-task is for, not just the lead's paraphrase.
  #
  # == Accounting
  #
  # Each delegation is kept as a Delegate::Record (worker, task, reply,
  # tokens, duration, error). The lead's RobotResult counts only the lead's
  # own tokens; #worker_input_tokens / #worker_output_tokens give the
  # workers' share, so the two bills can be compared separately.
  #
  # == Cancellation
  #
  # A worker that fails is reported to the lead as text. A worker that is
  # cancelled is not a failure: RubyLLM::CancelledError passes through, the
  # lead's run stops too, and the delegation is not recorded.
  #
  # == Concurrency
  #
  # A provider may return several delegate calls in one turn and RubyLLM may
  # run them concurrently. Calls to different workers run in parallel; calls
  # to the same worker are serialized, since a worker's chat is not safe to
  # share across threads.
  #
  # @example A lead with a cheap read-only helper
  #   scout = RobotLab.build(
  #     name: "scout", description: "Reads files and reports what they contain",
  #     model: "openai/gpt-oss-20b", provider: "lms",
  #     system_prompt: "Report facts only. Never propose changes.",
  #     local_tools: [ReadFile]
  #   )
  #
  #   lead = RobotLab.build(
  #     name: "lead", model: "qwen4-35b-a3b-mlx", provider: "lms",
  #     system_prompt: "Delegate file inspection to a worker; decide yourself.",
  #     local_tools: [RobotLab::Delegate.new(workers: [scout], max_calls: 6)]
  #   )
  #
  #   result = lead.run("Why does the config loader ignore ENV?", tools: :inherit)
  #
  # :reek:TooManyInstanceVariables -- workers, limits, per-worker locks and the ledger are one cohesive unit.
  class Delegate < Tool
    # One delegation, as recorded in the ledger.
    Record = Data.define(:worker, :task, :reply, :input_tokens, :output_tokens, :duration, :error) do
      # @return [Boolean] true when the worker raised instead of answering
      def failed? = !error.nil?
    end

    # Separator between the lead's task and the forwarded original request.
    FORWARD_HEADER = "Context — the original request this sub-task serves, verbatim:"

    # Run options passed to Worker#run unless overridden. Robot#run defaults
    # to tools: :none, which would hide a worker's own tools from its model.
    DEFAULT_RUN_OPTIONS = { tools: :inherit }.freeze

    # @!attribute [r] workers
    #   @return [Hash{String=>Robot}] the workers, keyed by name
    # @!attribute [r] max_calls
    #   @return [Integer, nil] most delegations allowed, nil for unlimited
    attr_reader :workers, :max_calls

    # Creates a Delegate tool.
    #
    # @param workers [Array<Robot>, Hash{#to_s=>Robot}] the robots the lead may
    #   hand work to; an Array is keyed by each robot's name
    # @param robot [Robot, nil] the lead; bound automatically when the tool is
    #   passed in the lead's +local_tools:+
    # @param max_calls [Integer, nil] stop delegating after this many calls
    # @param forward_request [Boolean] append the lead's original request to
    #   every delegated task
    # @param fresh [Boolean] clear a worker's conversation (keeping its system
    #   prompt) before each delegated task, so earlier tasks don't leak in
    # @param run_options [Hash] keyword arguments for each Worker#run
    # @raise [ArgumentError] when no workers are given
    # :reek:BooleanParameter :reek:ControlParameter -- documented switches of the tool's behavior.
    # :reek:LongParameterList -- one keyword per documented option.
    def initialize(workers:, robot: nil, max_calls: nil, forward_request: true, fresh: false,
                   run_options: DEFAULT_RUN_OPTIONS)
      super(robot: robot)
      @workers         = self.class.index_workers(workers)
      raise ArgumentError, "Delegate needs at least one worker" if @workers.empty?

      @max_calls       = max_calls
      @forward_request = forward_request
      @fresh           = fresh
      @run_options     = run_options
      @records         = []
      @calls           = 0
      @lock            = Mutex.new
      @worker_locks    = @workers.transform_values { Mutex.new }
    end

    # Index workers by name.
    #
    # @param workers [Array<Robot>, Hash]
    # @return [Hash{String=>Robot}]
    def self.index_workers(workers)
      return workers.to_h { |name, worker| [name.to_s, worker] } if workers.is_a?(Hash)

      Array(workers).to_h { [it.name.to_s, it] }
    end

    # @return [String] the tool name the LLM sees
    def name = "delegate"

    # The description lists every worker with its own description, so the
    # model can choose without a separate lookup.
    #
    # @return [String]
    def description
      roster = @workers.map { |name, worker| "- #{name}: #{worker_summary(worker)}" }.join("\n")
      <<~TEXT.strip
        Hand a self-contained sub-task to a worker robot and get its answer back.
        Write the task so the worker can act on it without seeing your conversation.
        Delegate routine work (inspection, lookups, checks); keep the decisions yourself.
        Workers:
        #{roster}
      TEXT
    end

    # JSON Schema for the arguments; +worker+ is constrained to known names.
    #
    # @return [Hash]
    def parameters_schema
      {
        "type" => "object",
        "properties" => {
          "worker" => { "type" => "string", "enum" => @workers.keys, "description" => "Which worker gets the task" },
          "task" => { "type" => "string", "description" => "The complete, self-contained instruction for the worker" }
        },
        "required" => %w[worker task],
        "additionalProperties" => false,
        "strict" => true
      }
    end

    # Hand +task+ to +worker+ and return its reply. Unknown workers and an
    # exhausted call limit come back as text so the lead can recover.
    #
    # @param worker [String] a worker name
    # @param task [String] the instruction for the worker
    # @return [String] the worker's reply, or a message the lead can act on
    # @raise [RubyLLM::CancelledError] when the worker's run is cancelled
    def execute(worker:, task:)
      target = @workers[worker.to_s]
      return unknown_worker_message(worker) unless target
      return limit_message unless claim_call

      run_worker(worker.to_s, target, task)
    end

    # @return [Array<Record>] every delegation so far, in completion order
    def records
      @lock.synchronize { @records.dup }
    end

    # @return [Integer] delegations attempted (including failed ones)
    def call_count
      @lock.synchronize { @calls }
    end

    # @return [Integer] input tokens spent by workers
    def worker_input_tokens = records.sum(&:input_tokens)

    # @return [Integer] output tokens spent by workers
    def worker_output_tokens = records.sum(&:output_tokens)

    # Forget past delegations and restart the call count.
    #
    # @return [self]
    def reset!
      @lock.synchronize do
        @records.clear
        @calls = 0
      end
      self
    end

    # The message a worker receives: the task, plus the lead's original
    # request when forwarding is on and it adds something.
    #
    # @param task [String]
    # @param original [String, nil] the lead's original request
    # @return [String]
    # :reek:FeatureEnvy -- inspecting the forwarded request decides whether to append it.
    def compose_task(task, original)
      return task if !@forward_request || original.nil? || original.strip.empty? || task.include?(original)

      "#{task}\n\n#{FORWARD_HEADER}\n#{original}"
    end

    # The lead's most recent user message, or nil when there is no lead or
    # no user message yet.
    #
    # @return [String, nil]
    def original_request
      return nil unless robot.respond_to?(:messages)

      message = robot.messages.rfind { it.role.to_s == "user" }
      message && self.class.text_of(message.content)
    end

    # Plain text of a message's content (String or RubyLLM::Content).
    #
    # @param content [Object]
    # @return [String]
    def self.text_of(content)
      content.respond_to?(:text) ? content.text.to_s : content.to_s
    end

    private

    def worker_summary(worker)
      text = worker.respond_to?(:description) ? worker.description : nil
      text.to_s.strip.empty? ? "(no description)" : text.to_s.strip
    end

    # Reserve one call against max_calls. Atomic, so concurrent calls in one
    # turn cannot overrun the limit.
    def claim_call
      @lock.synchronize do
        return false if @max_calls && @calls >= @max_calls

        @calls += 1
        true
      end
    end

    def run_worker(name, target, task)
      message = compose_task(task, original_request)

      @worker_locks.fetch(name).synchronize do
        target.clear_messages if @fresh && target.respond_to?(:clear_messages)
        started_at = monotonic_now
        begin
          delegated_reply(name, task, target.run(message, **@run_options), started_at)
        rescue RubyLLM::CancelledError
          raise
        rescue StandardError => e
          failed_reply(name, task, e, started_at)
        end
      end
    end

    # Stamp and record a worker's result; return its reply for the lead.
    # :reek:FeatureEnvy -- annotating the worker's result is the point of delegating.
    def delegated_reply(name, task, result, started_at)
      result.duration     = monotonic_now - started_at
      result.delegated_by = robot&.name
      reply = result.reply.to_s
      record(Record.new(worker: name, task: task, reply: reply, input_tokens: result.input_tokens.to_i,
                        output_tokens: result.output_tokens.to_i, duration: result.duration, error: nil))
      reply
    end

    # Record a worker failure; return text the lead can act on.
    def failed_reply(name, task, error, started_at)
      detail = "#{error.class}: #{error.message}"
      record(Record.new(worker: name, task: task, reply: nil, input_tokens: 0, output_tokens: 0,
                        duration: monotonic_now - started_at, error: detail))
      "Delegation to #{name} failed (#{detail}). Do this part yourself or try another worker."
    end

    def monotonic_now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def record(entry)
      @lock.synchronize { @records << entry }
    end

    def unknown_worker_message(worker)
      "No worker named #{worker.to_s.inspect}. Available workers: #{@workers.keys.join(', ')}."
    end

    def limit_message
      "Delegation limit of #{@max_calls} reached. Finish the task with what you have."
    end
  end
end
