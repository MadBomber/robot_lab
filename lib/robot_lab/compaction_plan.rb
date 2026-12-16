# frozen_string_literal: true

module RobotLab
  # Decides whether auto-compaction fires before an LLM call, and with which
  # strategy and options. Pure: it reads a RunConfig and a message array and
  # never touches a robot or a chat.
  #
  # == Enabling
  #
  # - +auto_compact: :none+ switches auto-compaction off, whatever else is set.
  #   A robot uses it to opt out of a network default.
  # - +auto_compact: <Proc>+ hands decision and strategy to the application,
  #   exactly as before; the +compact_*+ fields are ignored.
  # - +auto_compact: :context_window+ arms the context-window trigger.
  # - +compact_at_messages+ / +compact_at_tokens+ each arm their own trigger
  #   and need no +auto_compact+ value: setting a threshold enables
  #   auto-compaction.
  #
  # == Triggers (checked in this order; the first that fires is reported)
  #
  #   :messages        message count      >  compact_at_messages
  #   :tokens          estimated tokens   >  compact_at_tokens
  #   :context_window  estimated tokens   >= context window * compact_threshold
  #
  # Compaction runs once however many triggers fire.
  #
  # == Strategy
  #
  # +compact_strategy+ (default :compress) with +compact_options+ passed to it.
  # :truncate with neither +max_messages+ nor +max_tokens+ in the options gets
  # a target of half the trigger that fired, so one pass leaves headroom
  # instead of firing again on the next call.
  class CompactionPlan
    # RunConfig fields that configure auto-compaction.
    FIELDS = %i[
      auto_compact compact_threshold compact_at_messages compact_at_tokens
      compact_strategy compact_options
    ].freeze

    DEFAULT_THRESHOLD      = 0.80
    DEFAULT_STRATEGY       = :compress
    DEFAULT_CONTEXT_WINDOW = 200_000

    # Per-field coercion applied by RunConfig when a value is set, so values
    # arriving as strings from YAML front matter or JSON behave like the
    # Ruby ones.
    NORMALIZERS = {
      auto_compact:        ->(value) { value.is_a?(String) ? value.to_sym : value },
      compact_strategy:    ->(value) { HistoryShrinker.normalize_strategy(value) },
      compact_at_messages: ->(value) { positive_integer!(:compact_at_messages, value) },
      compact_at_tokens:   ->(value) { positive_integer!(:compact_at_tokens, value) },
      compact_options:     ->(value) { options_hash!(value) }
    }.freeze

    attr_reader :trigger, :strategy, :options

    # Coerce and validate one compaction field value.
    #
    # @param field [Symbol]
    # @param value [Object] a non-nil value
    # @return [Object] the normalized value (unchanged for other fields)
    # @raise [ArgumentError] if the value is not acceptable for the field
    def self.normalize(field, value)
      normalizer = NORMALIZERS[field]
      normalizer ? normalizer.call(value) : value
    end

    # @raise [ArgumentError] unless value is a positive Integer
    def self.positive_integer!(field, value)
      return value if value.is_a?(Integer) && value.positive?

      raise ArgumentError, "#{field} must be a positive Integer (got #{value.inspect})"
    end

    # @return [Hash{Symbol => Object}] the options with symbol keys
    # @raise [ArgumentError] unless value is Hash-like
    def self.options_hash!(value)
      raise ArgumentError, "compact_options must be a Hash (got #{value.inspect})" unless value.respond_to?(:to_h)

      value.to_h.transform_keys(&:to_sym)
    end

    # Build the plan for the next LLM call.
    #
    # @param config [RunConfig] the effective configuration
    # @param messages [Array] the current history
    # @param context_window [#call] returns the model's context window in
    #   tokens; only called when the :context_window trigger is armed
    # @return [CompactionPlan, nil] nil when compaction should not run
    def self.for(config:, messages:, context_window:)
      mode = config.auto_compact
      return nil if mode == :none || messages.empty?
      return new(trigger: :custom, strategy: :custom, callable: mode) if mode.respond_to?(:call)

      Detector.new(config: config, messages: messages, context_window: context_window).plan
    end

    def initialize(trigger:, strategy:, options: {}, callable: nil)
      @trigger  = trigger
      @strategy = strategy
      @options  = options
      @callable = callable
    end

    # True when an application Proc owns compaction.
    def custom?
      !@callable.nil?
    end

    # Run the application's Proc.
    #
    # @param robot [Robot]
    def call_custom(robot)
      @callable.call(robot)
    end

    # Evaluates the built-in triggers for one history. Split from
    # CompactionPlan so the token estimate and the context-window lookup are
    # each computed at most once per check.
    class Detector
      # Options that give :truncate a target.
      TRUNCATE_TARGETS = %i[max_messages max_tokens].freeze

      def initialize(config:, messages:, context_window:)
        @config         = config
        @messages       = messages
        @context_window = context_window
        @trigger        = nil
      end

      # @return [CompactionPlan, nil]
      def plan
        @trigger = fired_trigger
        return nil unless @trigger

        CompactionPlan.new(trigger: @trigger, strategy: strategy, options: options)
      end

      # @return [Symbol, nil] :messages, :tokens, :context_window or nil
      def fired_trigger
        return :messages if over?(@config.compact_at_messages) { @messages.size }
        return :tokens   if over?(@config.compact_at_tokens) { estimated_tokens }

        :context_window if @config.auto_compact == :context_window && estimated_tokens >= window_limit
      end

      private

      # :reek:ControlParameter -- a nil limit means the trigger is not armed.
      def over?(limit)
        !limit.nil? && yield > limit
      end

      def estimated_tokens
        @estimated_tokens ||= HistoryMessages.estimate_tokens(@messages)
      end

      # Estimated tokens at which the :context_window trigger fires.
      def window_limit
        @window_limit ||= @context_window.call * (@config.compact_threshold || DEFAULT_THRESHOLD).to_f
      end

      def strategy
        @config.compact_strategy || DEFAULT_STRATEGY
      end

      # compact_options, plus a default target when :truncate has none.
      def options
        configured = @config.compact_options || {}
        return configured if strategy != :truncate || configured.values_at(*TRUNCATE_TARGETS).any?

        configured.merge(default_truncate_target)
      end

      # Half of whatever limit fired.
      def default_truncate_target
        case @trigger
        when :messages then { max_messages: @config.compact_at_messages / 2 }
        when :tokens   then { max_tokens: @config.compact_at_tokens / 2 }
        else                { max_tokens: (window_limit / 2).to_i }
        end
      end
    end
  end
end
