# frozen_string_literal: true

module RobotLab
  # Replaces the older part of a conversation history with ONE summary message.
  #
  # The last +keep_turns+ turns stay verbatim. A turn starts at a user message
  # and runs up to the next one, so the protected window always opens on a
  # user message. Everything non-pinned before that window is rendered to a
  # plain-text transcript, handed to +summarizer+, and replaced by a single
  # assistant message holding the summary. That message takes the position of
  # the last summarized message, i.e. directly before the protected window.
  #
  # Pinned messages (see HistoryMessages.pinned_message?) are never summarized
  # or moved, so tool call / tool result pairs stay intact.
  #
  # The history is returned unchanged, and the summarizer is NOT called, when
  # fewer than +min_messages+ (default two) messages are old enough to
  # summarize. A lone old message
  # is usually the summary of an earlier pass; later passes fold it into the
  # new summary once more turns have aged out, so a history never accumulates
  # more than one summary message.
  #
  # A summarizer that returns nil or blank text leaves the history unchanged
  # (with a logged warning). An exception raised by the summarizer propagates;
  # the history is not touched.
  #
  # Needs no optional dependency.
  #
  # @example
  #   HistorySummarizer.new(
  #     messages:   chat.messages,
  #     keep_turns: 5,
  #     summarizer: ->(text) { summarizer_robot.run("Summarize: #{text}").reply }
  #   ).call
  class HistorySummarizer
    include HistoryMessages

    # Turns protected by default, matching HistoryCompressor's recent_turns.
    DEFAULT_KEEP_TURNS = 3

    # Fewest old messages worth a summarizer call.
    DEFAULT_MIN_MESSAGES = 2

    # @param messages [Array] full message array (not mutated)
    # @param summarizer [#call] callable(text) -> String
    # @param keep_turns [Integer] most recent turns to keep verbatim
    # @param min_messages [Integer] do nothing until this many messages are old
    #   enough to summarize; raise it to call the summarizer less often
    # @raise [ArgumentError] if summarizer is not callable, or keep_turns or
    #   min_messages is not a non-negative Integer
    def initialize(messages:, summarizer:, keep_turns: DEFAULT_KEEP_TURNS, min_messages: DEFAULT_MIN_MESSAGES)
      raise ArgumentError, "summarizer must respond to #call" unless summarizer.respond_to?(:call)

      @messages     = messages
      @summarizer   = summarizer
      @keep_turns   = non_negative_integer!(:keep_turns, keep_turns)
      @min_messages = [non_negative_integer!(:min_messages, min_messages), 1].max
    end

    # Execute summarization and return the new message array.
    #
    # @return [Array] the same array when there is nothing to summarize,
    #   otherwise a new array with one summary message
    def call
      old = summarizable_indices
      return @messages if old.size < @min_messages

      summary = @summarizer.call(transcript(old)).to_s.strip
      return unchanged_after_blank_summary if summary.empty?

      rebuild(old, summary)
    end

    private

    # Non-pinned indices older than the protected window.
    def summarizable_indices
      candidates = unpinned_indices(@messages)
      return candidates if @keep_turns.zero?

      turn_starts = candidates.select { |idx| @messages[idx].role == :user }
      return [] if turn_starts.size < @keep_turns

      window_start = turn_starts[-@keep_turns]
      candidates.take_while { |idx| idx < window_start }
    end

    # Plain-text rendering of the messages to summarize, one line per message.
    def transcript(indices)
      lines = indices.filter_map do |idx|
        msg  = @messages[idx]
        text = [extract_text(msg), attachment_note(msg)].compact.reject(&:empty?).join(" ")
        "#{msg.role.to_s.capitalize}: #{text}" unless text.empty?
      end
      lines.join("\n")
    end

    def unchanged_after_blank_summary
      RobotLab.config.logger.warn("HistorySummarizer: summarizer returned no text; history left unchanged")
      @messages
    end

    # Drop the summarized messages and put the summary where the last one was.
    def rebuild(old, summary)
      *dropped, summary_at = old

      @messages.each_with_index.filter_map do |msg, idx|
        next summary_message(summary) if idx == summary_at

        msg unless dropped.include?(idx)
      end
    end

    def summary_message(text)
      HistoryCompressor::SUMMARY_STRUCT.new(:assistant, text, nil, :stop)
    end
  end
end
