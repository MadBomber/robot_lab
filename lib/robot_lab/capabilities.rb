# frozen_string_literal: true

module RobotLab
  # Declared execution capabilities for a skill script: which paths it may read
  # and write, whether it may use the network, how long it may run, and how much
  # it is trusted.
  #
  # A skill declares what it *wants* in SKILL.md front matter; the global config
  # declares the *ceiling* of what any skill may have. The effective grant is the
  # intersection of the two (see {#intersect}) — anything the skill asks for that
  # the ceiling does not permit is dropped.
  #
  # Both inputs are untrusted text: front matter is written by the skill's
  # author, and a ceiling set through ROBOT_LAB_SANDBOX__* environment variables
  # arrives as Strings. Every value is therefore parsed by one of the small
  # class-level helpers below, and a value that is not recognised never widens a
  # permission.
  class Capabilities
    DEFAULT_TIMEOUT = 60
    TRUST_LEVELS    = %w[core external].freeze
    # The only Strings (after strip + downcase) that grant a boolean permission.
    TRUE_WORDS      = %w[true yes on 1].freeze
    # Raised by path resolution for a path that must be denied rather than
    # granted: broken symlink, symlink loop, unreadable ancestor, NUL byte,
    # unknown ~user, incompatible encoding.
    UNRESOLVABLE    = [SystemCallError, ArgumentError, EncodingError].freeze

    attr_reader :fs_read, :fs_write, :network, :timeout, :trust

    # :reek:BooleanParameter -- `network` is a declared capability value (part of the data model), not a mode switch.
    def initialize(fs_read: [], fs_write: [], network: false, timeout: DEFAULT_TIMEOUT, trust: "external")
      parser    = self.class
      @fs_read  = parser.parse_paths(fs_read)
      @fs_write = parser.parse_paths(fs_write)
      @network  = parser.granted?(network)
      @timeout  = parser.parse_timeout(timeout)
      @trust    = TRUST_LEVELS.include?(trust.to_s) ? trust.to_s : "external"
    end

    # Build from a SKILL.md front matter hash (string or symbol keys). Anything
    # that is not a Hash yields the all-defaults instance.
    def self.from_front_matter(front_matter)
      fm = front_matter.is_a?(Hash) ? front_matter : {}
      new(
        fs_read:  fm_value(fm, :fs_read, []),
        fs_write: fm_value(fm, :fs_write, []),
        network:  fm_value(fm, :network, false),
        timeout:  fm_value(fm, :timeout, DEFAULT_TIMEOUT),
        trust:    fm_value(fm, :trust, "external")
      )
    end

    # Look up a front-matter key tolerating string or symbol keys.
    def self.fm_value(front_matter, key, default)
      value = front_matter[key.to_s]
      value = front_matter[key] if value.nil?
      value.nil? ? default : value
    end

    # Build the ceiling from the global config's sandbox section.
    def self.ceiling(config = RobotLab.config)
      section = config.respond_to?(:sandbox) ? config.sandbox : nil
      return new(fs_read: ["."]) unless section

      fs_read = section.fs_read
      new(
        fs_read:  fs_read.nil? ? ["."] : fs_read,
        fs_write: section.fs_write,
        network:  section.network,
        timeout:  section.timeout
      )
    end

    # Whether a raw value grants a boolean permission. Only `true` itself and
    # the Strings in TRUE_WORDS (any case, surrounding whitespace ignored) do;
    # everything else -- "false", "no", "0", "", nil, 1, :true, a list -- denies.
    #
    # @param value [Object] raw front-matter or config value
    # @return [Boolean]
    def self.granted?(value)
      return true if true.equal?(value)

      text = clean_text(value)
      text ? TRUE_WORDS.include?(text.downcase) : false
    end

    # A positive whole number of seconds. Integers are taken as they are, finite
    # Floats are truncated, and Strings must be a plain base-10 integer
    # (surrounding whitespace allowed). Anything else -- nil, true, a list,
    # "30s", "abc", zero, a negative, infinity -- becomes DEFAULT_TIMEOUT.
    #
    # @param value [Object] raw front-matter or config value
    # @return [Integer]
    def self.parse_timeout(value)
      seconds = whole_seconds(value)
      seconds&.positive? ? seconds : DEFAULT_TIMEOUT
    end

    # @return [Integer, nil] the value as whole seconds, nil when it is not a number
    def self.whole_seconds(value)
      case value
      when Integer then value
      when Float   then value.finite? ? value.to_i : nil
      when String  then Integer(clean_text(value).to_s, 10, exception: false)
      end
    end

    # A list of path strings. A String is a comma-separated list (the form an
    # environment variable delivers); an Array is taken element by element,
    # with nesting flattened and commas inside an element kept, so a path that
    # really contains a comma can be given as an Array element. Entries are
    # stripped; blank, non-path (nil, numbers, booleans, hashes) and
    # NUL-carrying entries are dropped. A self-referencing Array yields [].
    #
    # @param value [Object] raw front-matter or config value
    # @return [Array<String>]
    def self.parse_paths(value)
      entries =
        case value
        when String then clean_text(value).to_s.split(",")
        when Array  then value.flatten
        else [value]
        end
      entries.filter_map { |entry| path_text(entry) }
    rescue ArgumentError
      [] # an Array that contains itself cannot be flattened: no paths, not an error
    end

    # @return [String, nil] the entry as a usable path string, nil when it is
    #   not a String/Pathname-like value or is blank or carries a NUL byte
    def self.path_text(entry)
      text = clean_text(entry.respond_to?(:to_path) ? entry.to_path : entry)
      text unless text.nil? || text.empty? || text.include?("\0")
    end

    # @return [String, nil] the stripped String, nil for a non-String or one
    #   whose bytes are not valid in its encoding
    def self.clean_text(value)
      value.strip if value.is_a?(String) && value.valid_encoding?
    end

    # The real (symlink-free) absolute form of a path. `~` and relative paths
    # are expanded and `..` segments collapsed first. A path that does not
    # exist yet is resolved through its deepest existing ancestor, so a new
    # file under a symlinked directory still resolves to where it would really
    # be created.
    #
    # @param path [String]
    # @return [String, nil] nil when the path cannot be resolved (blank, broken
    #   symlink, symlink loop, NUL byte, unknown ~user) -- callers must deny it
    def self.resolve_path(path)
      text = path_text(path)
      return nil unless text

      existing, rest = split_existing(File.expand_path(text))
      File.join(File.realpath(existing), *rest)
    rescue *UNRESOLVABLE
      nil
    end

    # Split an absolute path into its deepest existing ancestor (a symlink
    # counts as existing even when broken, so that it is resolved rather than
    # appended as text) and the remaining, not yet existing, segments.
    #
    # @param absolute [String] an expanded absolute path
    # @return [Array(String, Array<String>)]
    def self.split_existing(absolute)
      rest = []
      until File.exist?(absolute) || File.symlink?(absolute)
        parent = File.dirname(absolute)
        break if parent == absolute

        rest.unshift(File.basename(absolute))
        absolute = parent
      end
      [absolute, rest]
    end

    # @param path [String] an already-resolved path
    # @param roots [Array<String>] already-resolved roots
    # @return [Boolean] whether path is one of the roots or lies beneath one
    #   (by whole path segments: "/a/root-evil" is not inside "/a/root")
    def self.inside?(path, roots)
      roots.any? { |root| path == root || path.start_with?(root.end_with?("/") ? root : "#{root}/") }
    end

    # The requested paths that really lie inside one of the roots.
    #
    # @param requested [Array<String>] declared paths
    # @param roots [Array<String>] ceiling roots
    # @return [Array<String>] resolved (real) forms of the surviving paths;
    #   a path or root that cannot be resolved is dropped
    def self.confine(requested, roots)
      real_roots = roots.filter_map { |root| resolve_path(root) }
      requested.filter_map { |path| resolve_path(path) }
               .select { |real| inside?(real, real_roots) }
               .uniq
    end

    def core? = trust == "core"

    # Effective grant = this (declared) ∩ ceiling. Paths survive only when
    # their real location is inside a ceiling root (and come back resolved);
    # network requires both; timeout is the smaller; trust stays as declared.
    def intersect(ceiling)
      klass = self.class
      klass.new(
        fs_read:  klass.confine(@fs_read, ceiling.fs_read),
        fs_write: klass.confine(@fs_write, ceiling.fs_write),
        network:  @network && ceiling.network,
        timeout:  [@timeout, ceiling.timeout].min,
        trust:    @trust
      )
    end
  end
end
