# frozen_string_literal: true

module RobotLab
  class Robot < RubyLLM::Agent
    # What happens between the model asking for a tool and the tool answering.
    #
    # - The hook bridge runs the robot's +:tool_call+ hooks around the chat's
    #   execution of MCP tools and plain RubyLLM::Tool instances
    #   (RobotLab::Tool runs them itself in #call),
    #   and turns an MCP transport failure mid-call into an error result so
    #   the model can recover instead of the run aborting. A cancelled call
    #   is raised again after the hooks, so they see it but cannot stop it.
    # - The settlement loop answers what ruby_llm pauses a run for: the
    #   questions in Chat#pending_questions (tool calls that require
    #   approval, MCP input requests, Tool#ask) and long-running MCP tasks. A run never returns half-finished.
    # - A paused call is run again from the start when it resumes. The robot
    #   remembers which calls paused, so a resumed call is not counted again.
    #
    # Owns:    @paused_tool_calls
    # Reads:   @name, @chat, @tool_approval, @on_tool_approval, @on_input_request
    module ToolCallGating
      # How long a run waits for long-running MCP tasks before giving up.
      MCP_TASK_TIMEOUT = 300

      # How often one tool call may ask the same thing before the run stops.
      # A call that keeps asking never gets its answer.
      MAX_REPEATED_QUESTIONS = 10

      # Whether +result+ is what the chat returns for a tool call that waits
      # for an answer or a task instead of having finished. ruby_llm has no
      # public name for that marker.
      #
      # @param result [Object] what the chat's tool execution returned
      # @return [Boolean]
      def self.paused?(result) = result.equal?(RubyLLM::Chat.const_get(:PAUSED))

      private

      # Wrap the chat's execute_tool so foreign tools get :tool_call hooks.
      # Prepended on the chat's singleton class, the bridge sits ahead of the
      # per-run doom-loop singleton method (install_doom_loop_detection) and
      # calls through to it with +super+.
      def install_tool_hook_bridge
        @paused_tool_calls = Set.new
        robot  = self
        bridge = Module.new do
          define_method(:execute_tool) do |tool_call|
            robot.send(:bridge_tool_call, tool_call) { super(tool_call) }
          end
          private :execute_tool
        end
        @chat.singleton_class.prepend(bridge)
      end

      # Run a tool call through the chat's own execution (the block), with
      # :tool_call hooks when the tool does not run them itself, and remember
      # the call when it paused.
      #
      # @param tool_call [RubyLLM::ToolCall]
      # @return [Object] the tool's result, or the chat's marker for a paused call
      def bridge_tool_call(tool_call, &)
        tool   = @chat.tools[tool_call.name.to_sym]
        result = tool.nil? || tool.is_a?(RobotLab::Tool) ? yield : run_tool_call_hooks(tool, tool_call, &)
        @paused_tool_calls << tool_call.id if ToolCallGating.paused?(result)
        result
      end

      # Whether +tool_call+ paused before and now runs again. Answers true
      # once per pause.
      #
      # @param tool_call [RubyLLM::ToolCall]
      # @return [Boolean]
      def resuming_tool_call?(tool_call)
        return false if @paused_tool_calls.empty?

        !@paused_tool_calls.delete?(tool_call.id).nil?
      end

      # Run :tool_call hooks around a chat-executed tool call. Yields to the
      # chat's own execution. Hooks see a paused call as +paused?+; the chat
      # gets its own marker back untouched. A cancelled call is +cancelled?+ to
      # hooks and its error is raised again once they are done.
      #
      # @raise [RubyLLM::CancelledError] when the call was cancelled
      # :reek:TooManyStatements :reek:FeatureEnvy -- context build, hook wrap and the MCP rescue are one guarded
      #   dispatch that fills the hook context.
      def run_tool_call_hooks(tool, tool_call)
        result  = nil
        signal  = nil
        context = ToolCallHookContext.new(tool: tool, tool_args: tool_call.arguments, robot: self,
                                          mcp_server: mcp_server_for(tool))
        scope = RobotLab.current_hook_scope || {}
        RobotLab::Hooks.run(:tool_call, context,
                            registries: scope[:registries] || hook_registries,
                            per_run_hooks: scope[:per_run_hooks]) do
          result = yield
          context.paused = ToolCallGating.paused?(result)
          next if context.paused?

          context.tool_result = result
          context.tool_error  = mcp_failure_error(result)
        rescue RubyLLM::CancelledError => e
          signal = e
          context.cancelled = true
        rescue RubyLLM::MCP::Error => e
          context.tool_error  = e
          context.tool_result = { error: "#{tool.name}: #{e.message}" }
        end
        raise signal if signal

        context.paused? ? result : context.tool_result
      end

      # ruby_llm (>= 2.2) catches a server failing an MCP call itself and
      # returns the error Hash as the result, so the rescue in
      # #run_tool_call_hooks never sees it. Surface it to :tool_call hooks as an
      # MCPError all the same.
      #
      # @param result [Object] what the chat's tool execution returned
      # @return [RobotLab::MCPError, nil]
      def mcp_failure_error(result)
        return unless result.is_a?(RubyLLM::MCP::Outages::Failure)

        MCPError.new(result[:error].to_s)
      end

      # Keep completing the chat until nothing waits on the outside world:
      # decide approvals, answer input requests, wait on tasks, complete again.
      #
      # @param response [RubyLLM::Message] what ask returned
      # @return [RubyLLM::Message] the final response
      def settle_pending_tool_calls(response, &)
        deadline = nil
        asked    = Hash.new(0)
        while @chat.waiting?
          settle_pending_questions(asked)
          deadline = wait_for_mcp_tasks(deadline)
          response = @chat.complete(&)
        end
        response
      end

      # Answer every question the chat waits on: approvals go through the
      # approval policy; the rest (MCP input requests, Tool#ask) go to
      # on_input_request.
      #
      # @param asked [Hash{Array => Integer}] how often each question came up in this run
      # @raise [ToolLoopError] when a call keeps asking what was already settled
      def settle_pending_questions(asked = Hash.new(0))
        @chat.pending_questions.each do |question|
          next decide_approval(question) if question.approval?

          count_question(question, asked)
          settle_input_request(question)
        end
      end

      # Stop a call that asks the same thing again and again. Its answers do
      # not reach it, for instance because it calls another tool's #call and
      # that tool asks, so it would never finish.
      #
      # @param question [RubyLLM::Question]
      # @param asked [Hash{Array => Integer}] tally to update
      # @raise [ToolLoopError] past MAX_REPEATED_QUESTIONS
      # :reek:FeatureEnvy -- the question identifies the tally entry and names the culprit in the message.
      def count_question(question, asked)
        tool_call = question.tool_call
        count = asked[[tool_call&.id, question.key]] += 1
        return if count <= MAX_REPEATED_QUESTIONS

        raise ToolLoopError,
              "Tool '#{tool_call&.name}' asked the same question more than #{MAX_REPEATED_QUESTIONS} times " \
              "(#{question.message})"
      end

      # @param question [RubyLLM::Question] an approval question
      def decide_approval(question)
        approve_tool_call?(question.tool_call) ? @chat.approve(question) : @chat.decline(question)
      end

      # Approval policy: an on_tool_approval Proc decides; else tool_approval
      # :approve allows; else deny with a warning naming the two settings.
      #
      # @param tool_call [RubyLLM::ToolCall]
      # @return [Boolean]
      def approve_tool_call?(tool_call)
        return @on_tool_approval.call(tool_call) ? true : false if @on_tool_approval
        return true if @tool_approval == :approve

        RobotLab.config.logger.warn(
          "Robot '#{@name}' denied tool call '#{tool_call.name}': it requires approval. " \
          'Pass tool_approval: :approve or on_tool_approval: to allow it.'
        )
        false
      end

      # An on_input_request Proc answers a request with a Hash of field
      # values (or +true+ to accept a URL request); anything else declines.
      #
      # @param request [RubyLLM::Question] a pending question that is not an approval
      def settle_input_request(request)
        answer = @on_input_request&.call(request)
        case answer
        when Hash then @chat.answer(request, **answer.transform_keys(&:to_sym))
        when true then @chat.answer(request)
        else
          RobotLab.config.logger.warn(
            "Robot '#{@name}' declined #{input_request_label(request)} (#{request.message}); " \
            'set on_input_request: to answer it.'
          )
          @chat.decline(request)
        end
      end

      # @param request [RubyLLM::Question]
      # @return [String] who asks, for the log
      def input_request_label(request)
        tool_name = request.tool_call&.name
        tool_name ? "an input request from tool '#{tool_name}'" : 'an input request'
      end

      # Sleep one poll interval when tool calls wait on MCP tasks, tracking a
      # deadline across calls so a stuck task cannot hang the run.
      #
      # @param deadline [Float, nil] monotonic time to give up at, once a task has been seen
      # @return [Float, nil] the deadline to carry forward
      def wait_for_mcp_tasks(deadline)
        tasks = @chat.pending_tasks
        return nil if tasks.empty?

        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        deadline ||= now + MCP_TASK_TIMEOUT
        raise_mcp_task_timeout!(tasks) if now > deadline

        sleep(tasks.filter_map(&:poll_interval).min || 1)
        deadline
      end

      def raise_mcp_task_timeout!(tasks)
        names = tasks.map { |task| task.tool_call&.name }.compact.join(', ')
        raise MCPError.new("MCP task(s) for #{names} did not finish within #{MCP_TASK_TIMEOUT}s", retryable: true)
      end
    end
  end
end
