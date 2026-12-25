# frozen_string_literal: true

module RobotLab
  class Robot < RubyLLM::Agent
    # Conversation-history shrinking: the manual entry points
    # (shrink_history, compress_history) and the auto-compaction that runs
    # before each LLM call.
    #
    # Owns:    @compacting
    # Reads:   @chat, @name
    # Writes:  @config (adopt_front_matter_compaction, during template application)
    # Contract: the strategies live in HistoryShrinker and the trigger rules in
    #           CompactionPlan; this module only applies their results to @chat.
    module Compaction
      # Shrink the conversation history with the chosen strategy.
      #
      #   :compress  (default) relevance tiers via HistoryCompressor; same as
      #              compress_history. Options: recent_turns, keep_threshold,
      #              drop_threshold, summarizer. Needs the 'classifier' gem.
      #   :truncate  keep only the newest messages. Options: max_messages
      #              and/or max_tokens (at least one). No dependencies.
      #   :summarize replace everything older than the last keep_turns turns
      #              with one summary message from summarizer.(text). Without
      #              a summarizer it falls back to :truncate with a warning.
      #
      # Every strategy keeps pinned messages (system, tool results, assistant
      # tool calls) in place, so tool call/result pairs are never broken.
      #
      # @param strategy [Symbol, String] :compress, :truncate or :summarize
      # @param options [Hash] keyword options of the chosen strategy
      # @return [self]
      # @raise [ArgumentError] on an unknown strategy or option
      # @raise [DependencyError] for :compress without the 'classifier' gem
      def shrink_history(strategy: :compress, **)
        apply_shrink(strategy, **)
        self
      end

      # Compress conversation history using term-frequency cosine similarity.
      # Equivalent to +shrink_history(strategy: :compress, ...)+.
      #
      # Old turns are tiered against the most recent context:
      # - High relevance (score >= keep_threshold)          → kept verbatim
      # - Medium relevance (drop_threshold..keep_threshold) → summarized or dropped
      # - Low relevance (score < drop_threshold)            → dropped
      #
      # System messages and tool call/result messages are always preserved.
      # The most recent +recent_turns+ pairs are also always kept verbatim.
      #
      # Requires the optional 'classifier' gem (~> 2.3).
      # Raises +DependencyError+ if not installed.
      #
      # @param recent_turns [Integer] turn pairs to protect at the end (default 3)
      # @param keep_threshold [Float] cosine score >= this → keep verbatim (default 0.6)
      # @param drop_threshold [Float] cosine score < this → drop (default 0.2)
      # @param summarizer [#call, nil] callable(text) -> String for medium-tier;
      #                                nil drops medium-tier instead of summarizing
      # @return [self]
      def compress_history(**)
        replace_messages(HistoryShrinker.compress(@chat.messages, **).messages)
      end

      private

      # Keep the auto-compaction fields of the front matter in @config, where
      # Robot::Compaction reads them at run time. +effective+ is front matter
      # merged under @config, so constructor-provided values still win.
      #
      # @param effective [RunConfig] front matter config merged with @config
      def adopt_front_matter_compaction(effective)
        @config = @config.merge(effective.to_h.slice(*CompactionPlan::FIELDS))
      end

      # Run one strategy against @chat and report which one actually ran.
      #
      # @return [Symbol] :compress, :truncate or :summarize
      def apply_shrink(strategy, **)
        strategy = HistoryShrinker.normalize_strategy(strategy)
        if strategy == :compress
          compress_history(**)
          return strategy
        end

        current = @chat.messages
        result  = HistoryShrinker.call(current, strategy: strategy, **)
        shrunk  = result.messages
        replace_messages(shrunk) unless shrunk.equal?(current)
        result.strategy
      end

      # Compact conversation history before an ask() call when auto-compaction
      # is configured and one of its triggers fires (see CompactionPlan for the
      # enabling and precedence rules).
      #
      # Fires the :compaction hook family (before/around/after_compaction).
      # An on_compaction handler can replace the configured strategy entirely
      # by setting ctx.compacted_messages; the strategy is skipped when handled.
      #
      # Runs at most once per LLM call and never re-enters: a summarizer that
      # runs this same robot does not trigger a nested compaction.
      #
      # @param network [Network, nil] supplies network-level hooks
      # @param network_config [RunConfig, nil] network/task defaults; the
      #   robot's own config wins over them
      def maybe_compact(network: nil, network_config: nil)
        return if @compacting

        config = network_config ? network_config.merge(@config) : @config
        plan   = CompactionPlan.for(config: config, messages: @chat.messages,
                                    context_window: method(:context_window_size))
        return unless plan

        @compacting = true
        begin
          run_compaction(plan, config, hook_registries(network))
        ensure
          @compacting = false
        end
      end

      # Wrap one planned compaction in the :compaction hook family.
      def run_compaction(plan, config, registries)
        ctx = compaction_context(plan, config)

        RobotLab::Hooks.run(:compaction, ctx, registries: registries) do
          RobotLab::Hooks.call(:on_compaction, ctx, registries: registries)

          if ctx.handled?
            replace_messages(ctx.compacted_messages)
          else
            plan.custom? ? plan.call_custom(self) : apply_planned_strategy(plan, ctx)
            ctx.compacted_messages = @chat.messages.dup
          end
        end
      end

      # :reek:FeatureEnvy -- copying the plan's fields onto the hook context is this method's job.
      def compaction_context(plan, config)
        CompactionHookContext.new(
          robot: self, messages_before: @chat.messages.dup, config: config,
          strategy: plan.strategy, trigger: plan.trigger
        )
      end

      # Run the planned built-in strategy and record the one that actually ran.
      # A failure here (a missing 'classifier' gem, a raising summarizer, bad
      # compact_options) is logged and skipped: the history stays as it was and
      # the run goes on. An application Proc is not run through here; its
      # errors propagate, as they always have. So does a cancellation that
      # reaches the summarizer: it stops the run, not just the compaction.
      # :reek:FeatureEnvy -- recording the outcome on the hook context is this method's job.
      def apply_planned_strategy(plan, ctx)
        ctx.strategy = apply_shrink(plan.strategy, **plan.options)
      rescue RubyLLM::CancelledError
        raise
      rescue StandardError => e
        ctx.error = e
        RobotLab.config.logger.warn("[#{@name}] auto_compact: #{e.message}; skipping compaction")
      end

      # The model's context window in tokens, for the :context_window trigger.
      #
      # @return [Integer]
      def context_window_size
        RubyLLM.models.find(model)&.context_window || CompactionPlan::DEFAULT_CONTEXT_WINDOW
      rescue StandardError
        CompactionPlan::DEFAULT_CONTEXT_WINDOW
      end
    end
  end
end
