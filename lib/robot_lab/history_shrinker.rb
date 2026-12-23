# frozen_string_literal: true

module RobotLab
  # Strategy dispatcher behind Robot#shrink_history and auto-compaction.
  #
  # Works on a plain message array and never touches a robot or a chat, so
  # every strategy can be exercised in isolation:
  #
  #   :compress  -- HistoryCompressor (TF relevance tiers; needs 'classifier')
  #   :truncate  -- Truncator (keep the newest messages; no dependencies)
  #   :summarize -- HistorySummarizer (one summary message; no dependencies)
  #
  # @example
  #   result = HistoryShrinker.call(messages, strategy: :truncate, max_messages: 20)
  #   result.messages  #=> the shrunk array
  #   result.strategy  #=> :truncate
  module HistoryShrinker
    STRATEGIES = %i[compress truncate summarize].freeze

    # Outcome of one shrink pass. +strategy+ is the strategy that actually
    # ran, which differs from the requested one when :summarize falls back to
    # :truncate for want of a summarizer.
    Result = Data.define(:messages, :strategy)

    module_function

    # @param strategy [Symbol, String]
    # @return [Symbol] the strategy as a Symbol
    # @raise [ArgumentError] if it is not one of STRATEGIES
    def normalize_strategy(strategy)
      name = strategy.respond_to?(:to_sym) ? strategy.to_sym : strategy
      return name if STRATEGIES.include?(name)

      expected = STRATEGIES.map(&:inspect).join(', ')
      raise ArgumentError, "Unknown shrink strategy #{strategy.inspect} (expected one of #{expected})"
    end

    # Shrink +messages+ with the named strategy.
    #
    # @param messages [Array] message array (not mutated)
    # @param strategy [Symbol, String] one of STRATEGIES
    # @param options [Hash] keyword options of the chosen strategy
    # @return [Result]
    # @raise [ArgumentError] on an unknown strategy or option
    def call(messages, strategy: :compress, **)
      public_send(normalize_strategy(strategy), messages, **)
    end

    # @return [Result]
    # @raise [DependencyError] if the 'classifier' gem is not installed
    def compress(messages, recent_turns: 3, keep_threshold: 0.6, drop_threshold: 0.2, summarizer: nil)
      compressed = HistoryCompressor.new(
        messages:       messages,
        recent_turns:   recent_turns,
        keep_threshold: keep_threshold,
        drop_threshold: drop_threshold,
        summarizer:     summarizer
      ).call
      Result.new(messages: compressed, strategy: :compress)
    end

    # @return [Result]
    def truncate(messages, max_messages: nil, max_tokens: nil, keep_turns: 0)
      truncated = Truncator.new(messages: messages, max_messages: max_messages, max_tokens: max_tokens,
                                keep_turns: keep_turns).call
      Result.new(messages: truncated, strategy: :truncate)
    end

    # Without a summarizer this falls back to :truncate, keeping the newest
    # +keep_turns+ * 2 non-pinned messages, and logs a warning.
    #
    # @return [Result]
    def summarize(messages, keep_turns: HistorySummarizer::DEFAULT_KEEP_TURNS, summarizer: nil,
                  min_messages: HistorySummarizer::DEFAULT_MIN_MESSAGES)
      unless summarizer
        RobotLab.config.logger.warn(
          "shrink_history: strategy :summarize needs a summarizer:; falling back to :truncate"
        )
        return truncate(messages, max_messages: HistoryMessages.non_negative_integer!(:keep_turns, keep_turns) * 2)
      end

      summarized = HistorySummarizer.new(messages: messages, summarizer: summarizer, keep_turns: keep_turns,
                                         min_messages: min_messages).call
      Result.new(messages: summarized, strategy: :summarize)
    end
  end
end
