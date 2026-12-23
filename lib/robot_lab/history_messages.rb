# frozen_string_literal: true

module RobotLab
  # Shared message classification and sizing for the history-shrinking
  # strategies (HistoryCompressor, Truncator, HistorySummarizer) and the
  # auto-compaction trigger.
  #
  # Every method is a +module_function+: call it on the module
  # (+HistoryMessages.pinned_message?(msg)+) or +include+ the module to get
  # the same methods as private instance helpers.
  #
  # Messages are duck-typed: anything answering +role+ and +content+ (and
  # optionally +tool_calls+) works, which covers RubyLLM::Message.
  module HistoryMessages
    # Characters per estimated token. A deliberately rough heuristic: it only
    # has to be a stable, provider-independent bound.
    CHARS_PER_TOKEN = 4

    module_function

    # True if a message must never be scored, summarized or removed.
    #
    # System messages and tool-related messages are always pinned. An
    # assistant message that carries tool calls is pinned together with the
    # tool results answering it, so no strategy can separate the pair.
    # Assistant messages with no text (tool call dispatchers) are pinned too.
    #
    # @param msg [#role, #content]
    # @return [Boolean]
    # :reek:FeatureEnvy -- classifying by a message's own role and text; Message stays a plain value object.
    def pinned_message?(msg)
      role = msg.role

      return true if role == :system
      return true if %i[tool tool_result].include?(role)

      # Any assistant message that dispatches tool calls, even with text:
      # dropping it would orphan the tool results that answer it.
      return true if msg.respond_to?(:tool_calls) && msg.tool_calls && !msg.tool_calls.empty?

      # Assistant tool-call dispatcher: content is nil or blank
      if role == :assistant
        text = extract_text(msg)
        return true if text.nil? || text.strip.empty?
      end

      false
    end

    # Extract plain text from a message's content field.
    #
    # @param msg [#content]
    # @return [String, nil] nil when the content is neither a String nor an
    #   Array of text parts
    def extract_text(msg)
      content = msg.content
      case content
      when String then content
      when Array  then content.filter_map { |part| part[:text] || part["text"] }.join(" ")
      end
    end

    # Names a message's attachments, which the summary cannot carry over, so
    # the summarizer at least knows they were there.
    #
    # @param msg [Object]
    # @return [String, nil] e.g. "[attachments: plan.txt]"; nil when there are none
    def attachment_note(msg)
      attachments = msg.respond_to?(:attachments) ? Array(msg.attachments) : []
      "[attachments: #{attachments.map(&:filename).join(', ')}]" if attachments.any?
    end

    # Size of one message in characters, as the token estimate counts it.
    #
    # @param msg [#content]
    # @return [Integer]
    def message_chars(msg)
      msg.content.to_s.length
    end

    # Estimated token count of a message list: total characters / 4.
    #
    # @param messages [Array<#content>]
    # @return [Integer]
    def estimate_tokens(messages)
      messages.sum { |msg| message_chars(msg) } / CHARS_PER_TOKEN
    end

    # Indices of the messages a strategy may remove or summarize.
    #
    # @param messages [Array]
    # @return [Array<Integer>] ascending indices of non-pinned messages
    def unpinned_indices(messages)
      messages.each_index.reject { |idx| pinned_message?(messages[idx]) }
    end

    # Validate a count-style option (a limit or a number of turns).
    #
    # @param name [Symbol] option name, for the error message
    # @param value [Object]
    # @return [Integer] the value, unchanged
    # @raise [ArgumentError] unless value is a non-negative Integer
    def non_negative_integer!(name, value)
      return value if value.is_a?(Integer) && !value.negative?

      raise ArgumentError, "#{name} must be a non-negative Integer (got #{value.inspect})"
    end
  end
end
