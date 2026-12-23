# frozen_string_literal: true

module RobotLab
  # Truncates a conversation history to its most recent messages.
  #
  # No scoring, no summarizing and no optional dependencies: the newest
  # messages are kept and everything older is dropped unconditionally.
  #
  # Rules:
  # - Pinned messages (see HistoryMessages.pinned_message?) always survive, in
  #   their original positions, so an assistant tool call and the tool results
  #   answering it are never separated or reordered.
  # - +max_messages+ limits the number of non-pinned messages kept.
  # - +max_tokens+ limits the estimated size (characters / 4) of the whole
  #   result, pinned messages included. If the pinned messages alone exceed
  #   the budget, every non-pinned message outside +keep_turns+ is dropped and
  #   the result is still over budget.
  # - With both limits given, both apply (the stricter one wins).
  # - +keep_turns+ is a floor under both limits: the last +keep_turns+ turns (a
  #   turn starts at a user message) are kept even when that exceeds them.
  # - The kept messages are always a contiguous run from the end of the
  #   history, and that run starts on a user message: assistant replies left
  #   at its head without the user message they answered are dropped as well.
  #   When the run holds no user message at all it is kept unchanged.
  #
  # @example Keep the last 10 non-pinned messages
  #   Truncator.new(messages: chat.messages, max_messages: 10).call
  #
  # @example Fit an estimated token budget
  #   Truncator.new(messages: chat.messages, max_tokens: 4_000).call
  class Truncator
    include HistoryMessages

    # @param messages [Array] full message array (not mutated)
    # @param max_messages [Integer, nil] non-pinned messages to keep
    # @param max_tokens [Integer, nil] estimated token budget for the result
    # @param keep_turns [Integer] newest turns to keep whatever the limits say
    # @raise [ArgumentError] if neither limit is given, or a limit or
    #   keep_turns is not a non-negative Integer
    def initialize(messages:, max_messages: nil, max_tokens: nil, keep_turns: 0)
      if max_messages.nil? && max_tokens.nil?
        raise ArgumentError, "Truncator requires max_messages: and/or max_tokens:"
      end

      @messages     = messages
      @max_messages = max_messages && non_negative_integer!(:max_messages, max_messages)
      @max_tokens   = max_tokens && non_negative_integer!(:max_tokens, max_tokens)
      @keep_turns   = non_negative_integer!(:keep_turns, keep_turns)
    end

    # Execute truncation and return the new message array.
    #
    # @return [Array] the same array when nothing has to be dropped,
    #   otherwise a new array without the dropped messages
    def call
      candidates = unpinned_indices(@messages)
      window     = within_token_budget(within_message_limit(candidates), candidates)
      window     = [window, protected_turns(candidates)].max_by(&:size)
      return @messages if window.size == candidates.size

      dropped = candidates - starting_on_user_message(window)
      @messages.reject.with_index { |_msg, idx| dropped.include?(idx) }
    end

    private

    # The candidates belonging to the last +keep_turns+ turns; empty when there
    # is no user message to start a turn. Like the window, a run from the end.
    def protected_turns(candidates)
      turn_starts = candidates.select { |idx| @messages[idx].role == :user }
      first       = turn_starts.last(@keep_turns).first
      first ? candidates.drop_while { |idx| idx < first } : []
    end

    # The newest +max_messages+ candidates.
    def within_message_limit(candidates)
      @max_messages ? candidates.last(@max_messages) : candidates
    end

    # The longest run from the end of +window+ that fits what the pinned
    # messages leave of the token budget.
    def within_token_budget(window, candidates)
      return window unless @max_tokens

      remaining = (@max_tokens * CHARS_PER_TOKEN) - pinned_chars(candidates)
      fitting   = window.reverse.take_while do |idx|
        remaining -= message_chars(@messages[idx])
        !remaining.negative?
      end
      fitting.reverse
    end

    # Characters held by the pinned messages, which are never dropped.
    def pinned_chars(candidates)
      total = @messages.sum { |msg| message_chars(msg) }
      total - candidates.sum { |idx| message_chars(@messages[idx]) }
    end

    # Drop leading non-user messages so the kept run opens a turn.
    # :reek:FeatureEnvy -- trimming the index window handed in is a pure filter.
    def starting_on_user_message(window)
      first_user = window.index { |idx| @messages[idx].role == :user }
      first_user ? window.drop(first_user) : window
    end
  end
end
