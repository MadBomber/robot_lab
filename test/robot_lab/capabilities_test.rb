# frozen_string_literal: true

require "test_helper"

module RobotLab
  class CapabilitiesTest < Minitest::Test
    def test_defaults
      cap = Capabilities.new
      assert_empty cap.fs_read
      assert_empty cap.fs_write
      refute cap.network
      assert_equal Capabilities::DEFAULT_TIMEOUT, cap.timeout
      assert_equal "external", cap.trust
    end

    def test_from_front_matter_string_keys
      cap = Capabilities.from_front_matter(
        "fs_read" => ["a"], "fs_write" => ["b"], "network" => true, "timeout" => 5, "trust" => "core"
      )
      assert_equal ["a"], cap.fs_read
      assert cap.network
      assert_equal 5, cap.timeout
      assert cap.core?
    end

    def test_from_front_matter_nil_and_unknown_trust
      cap = Capabilities.from_front_matter(nil)
      assert_equal "external", cap.trust
      assert_equal "external", Capabilities.new(trust: "bogus").trust
    end

    def test_invalid_timeout_falls_back_to_default
      assert_equal Capabilities::DEFAULT_TIMEOUT, Capabilities.new(timeout: 0).timeout
      assert_equal Capabilities::DEFAULT_TIMEOUT, Capabilities.new(timeout: -3).timeout
    end

    def test_intersect_network_requires_both
      ceiling_off = Capabilities.new(network: false)
      ceiling_on  = Capabilities.new(network: true)
      assert Capabilities.new(network: true).intersect(ceiling_on).network
      refute Capabilities.new(network: true).intersect(ceiling_off).network
      refute Capabilities.new(network: false).intersect(ceiling_on).network
    end

    def test_intersect_timeout_is_minimum
      grant = Capabilities.new(timeout: 120).intersect(Capabilities.new(timeout: 30))
      assert_equal 30, grant.timeout
    end

    def test_intersect_clamps_paths_to_ceiling
      Dir.mktmpdir do |dir|
        inside  = File.join(dir, "inside")
        outside = "/etc"
        declared = Capabilities.new(fs_read: [inside, outside])
        ceiling  = Capabilities.new(fs_read: [dir])
        grant    = declared.intersect(ceiling)
        # The grant carries real paths: on macOS the temp dir sits behind /var -> /private/var.
        assert_equal [File.join(File.realpath(dir), "inside")], grant.fs_read
        refute_includes grant.fs_read, File.expand_path(outside)
      end
    end

    def test_intersect_preserves_trust
      grant = Capabilities.new(trust: "core").intersect(Capabilities.new)
      assert grant.core?
    end

    def test_ceiling_from_config_double
      sandbox = Struct.new(:fs_read, :fs_write, :network, :timeout)
                      .new(["/work"], ["/work/out"], true, 42)
      config  = Struct.new(:sandbox).new(sandbox)
      ceiling = Capabilities.ceiling(config)
      assert_equal [File.expand_path("/work")], ceiling.fs_read
      assert ceiling.network
      assert_equal 42, ceiling.timeout
    end

    def test_ceiling_without_sandbox_section
      config = Object.new
      ceiling = Capabilities.ceiling(config)
      assert_equal ["."], ceiling.fs_read
    end

    # --- #118: network is a permission; only recognised "on" values grant it ---

    def test_granted_grants_only_true_and_true_words
      [true, "true", "TRUE", " True ", "yes", "Yes", "on", "ON", "1", " 1\n"].each do |value|
        assert Capabilities.granted?(value), "expected #{value.inspect} to grant"
      end
    end

    def test_granted_denies_everything_else
      true_symbol = :true # rubocop:disable Lint/BooleanSymbol -- the Symbol itself is the input under test
      denied = [false, nil, "false", "False", "no", "off", "0", "", "  ", "maybe", "truee", "y", "t", "2",
                1, 0, 1.0, true_symbol, :yes, ["true"], { "a" => true }, Object.new, "true\xFF".b.force_encoding("UTF-8")]
      denied.each do |value|
        assert_same false, Capabilities.granted?(value), "expected #{value.inspect} to deny"
      end
    end

    def test_string_false_does_not_grant_network
      %w[false no 0 off].each do |word|
        refute Capabilities.new(network: word).network, "network: #{word.inspect} must deny"
        refute Capabilities.from_front_matter("network" => word).network
      end
      assert Capabilities.from_front_matter("network" => "true").network
    end

    def test_ceiling_network_string_false_from_env_denies
      ceiling = Capabilities.ceiling(config_double(network: "false"))
      refute ceiling.network
      refute Capabilities.new(network: true).intersect(ceiling).network
      assert Capabilities.ceiling(config_double(network: "true")).network
    end

    # --- #118: timeout never raises; non-numeric falls back to the default ---

    def test_parse_timeout_accepts_positive_whole_seconds
      assert_equal 30,        Capabilities.parse_timeout(30)
      assert_equal 30,        Capabilities.parse_timeout("30")
      assert_equal 45,        Capabilities.parse_timeout(" 45 ")
      assert_equal 30,        Capabilities.parse_timeout(30.9)
      assert_equal 10**12,    Capabilities.parse_timeout(10**12)
      assert_equal 99_999,    Capabilities.parse_timeout("99999")
    end

    def test_parse_timeout_falls_back_to_default_for_anything_else
      bad = [true, false, nil, [], [30], { "s" => 30 }, :thirty, "30s", "abc", "", "  ", "3.5", "0x1F", "1e3",
             0, -3, "0", "-5", 0.4, -2.5, Float::INFINITY, -Float::INFINITY, Float::NAN, Object.new,
             "30\xFF".b.force_encoding("UTF-8")]
      bad.each do |value|
        assert_equal Capabilities::DEFAULT_TIMEOUT, Capabilities.parse_timeout(value), "for #{value.inspect}"
      end
    end

    def test_timeout_true_does_not_raise
      assert_equal Capabilities::DEFAULT_TIMEOUT, Capabilities.new(timeout: true).timeout
      assert_equal Capabilities::DEFAULT_TIMEOUT, Capabilities.from_front_matter("timeout" => true).timeout
      assert_equal 30, Capabilities.from_front_matter("timeout" => "30").timeout
    end

    def test_huge_declared_timeout_is_still_bounded_by_the_ceiling
      grant = Capabilities.new(timeout: 10**12).intersect(Capabilities.ceiling(config_double(timeout: "30")))
      assert_equal 30, grant.timeout
    end

    # --- #118: path lists ---

    def test_parse_paths_splits_a_comma_separated_string
      assert_equal %w[lib docs], Capabilities.parse_paths("lib,docs")
      assert_equal %w[lib docs], Capabilities.parse_paths(" lib , docs ,, ,")
      assert_equal ["lib"],      Capabilities.parse_paths("lib")
    end

    def test_parse_paths_keeps_array_elements_whole
      assert_equal ["a,b", "c"],  Capabilities.parse_paths(["a,b", " c "])
      assert_equal %w[a b c],     Capabilities.parse_paths(["a", ["b", ["c"]]])
      assert_equal ["/x/y"],      Capabilities.parse_paths(Pathname.new("/x/y"))
      assert_equal ["/x/y", "z"], Capabilities.parse_paths([Pathname.new("/x/y"), "z"])
    end

    def test_parse_paths_drops_blank_and_non_path_values
      assert_empty Capabilities.parse_paths(nil)
      assert_empty Capabilities.parse_paths("")
      assert_empty Capabilities.parse_paths(" , ,")
      assert_empty Capabilities.parse_paths(true)
      assert_empty Capabilities.parse_paths(42)
      assert_empty Capabilities.parse_paths({ "lib" => "docs" })
      recursive = ["lib"]
      recursive << recursive
      assert_empty Capabilities.parse_paths(recursive)
      assert_empty Capabilities.parse_paths("lib\xFF,docs".b.force_encoding("UTF-8"))
      assert_equal ["ok"], Capabilities.parse_paths([nil, "", "  ", 7, :sym, false, { "a" => 1 }, "bad\0path", "ok"])
    end

    def test_comma_lists_apply_to_both_fields_on_both_sides
      cap = Capabilities.from_front_matter("fs_read" => "lib,docs", "fs_write" => "out, tmp")
      assert_equal %w[lib docs], cap.fs_read
      assert_equal %w[out tmp],  cap.fs_write

      ceiling = Capabilities.ceiling(config_double(fs_read: "lib, docs", fs_write: "out,tmp"))
      assert_equal %w[lib docs], ceiling.fs_read
      assert_equal %w[out tmp],  ceiling.fs_write
    end

    def test_empty_ceiling_string_grants_nothing_rather_than_the_working_directory
      ceiling = Capabilities.ceiling(config_double(fs_read: "", fs_write: ""))
      assert_empty ceiling.fs_read
      assert_empty ceiling.fs_write
      assert_empty Capabilities.new(fs_write: ["."]).intersect(ceiling).fs_write
    end

    def test_ceiling_fs_read_defaults_to_cwd_only_when_unset
      assert_equal ["."], Capabilities.ceiling(config_double(fs_read: nil)).fs_read
      assert_empty Capabilities.ceiling(config_double(fs_write: nil)).fs_write
    end

    def test_comma_list_intersects_per_path
      in_tmp_root do |root|
        %w[lib docs].each { |name| Dir.mkdir(File.join(root, name)) }
        declared = Capabilities.new(fs_read: "#{root}/lib, #{root}/docs, /etc")
        grant    = declared.intersect(Capabilities.new(fs_read: root))
        assert_equal [File.join(root, "lib"), File.join(root, "docs")], grant.fs_read
      end
    end

    def test_from_front_matter_ignores_a_non_hash
      ["fs_read: /etc", ["network"], 42, true].each do |front_matter|
        cap = Capabilities.from_front_matter(front_matter)
        assert_empty cap.fs_read
        refute cap.network
      end
    end

    def test_malformed_skill_md_loads_with_safe_capabilities
      Dir.mktmpdir("skill") do |dir|
        skill_md = File.join(dir, "SKILL.md")
        File.write(skill_md, <<~MD)
          ---
          name: sloppy
          description: Quoted and mistyped capability values.
          fs_read: "lib,docs"
          network: "false"
          timeout: true
          ---
          Body.
        MD
        cap = AgentSkill.new(skill_md).capabilities
        assert_equal %w[lib docs], cap.fs_read
        refute cap.network
        assert_equal Capabilities::DEFAULT_TIMEOUT, cap.timeout
      end
    end

    # --- #118: paths are compared by real location ---

    def test_symlink_inside_root_pointing_outside_is_denied
      in_tmp_root do |root, outside|
        File.symlink(outside, File.join(root, "escape"))
        declared = Capabilities.new(fs_read:  [File.join(root, "escape"), File.join(root, "escape", "secret.txt")],
                                    fs_write: [File.join(root, "escape", "new.txt")])
        grant = declared.intersect(Capabilities.new(fs_read: [root], fs_write: [root]))
        assert_empty grant.fs_read
        assert_empty grant.fs_write
      end
    end

    def test_symlink_inside_root_pointing_inside_is_granted_as_its_target
      in_tmp_root do |root|
        Dir.mkdir(File.join(root, "real"))
        File.symlink(File.join(root, "real"), File.join(root, "alias"))
        grant = Capabilities.new(fs_read: [File.join(root, "alias")]).intersect(Capabilities.new(fs_read: [root]))
        assert_equal [File.join(root, "real")], grant.fs_read
      end
    end

    def test_symlinked_root_matches_real_paths_beneath_it
      in_tmp_root do |root, outside|
        link = File.join(outside, "root_link")
        File.symlink(root, link)
        Dir.mkdir(File.join(root, "data"))
        ceiling = Capabilities.new(fs_read: [link])
        assert_equal [File.join(root, "data")], Capabilities.new(fs_read: [File.join(root, "data")]).intersect(ceiling).fs_read
        assert_equal [File.join(root, "data")], Capabilities.new(fs_read: [File.join(link, "data")]).intersect(ceiling).fs_read
      end
    end

    def test_missing_leaf_under_symlinked_parent_is_resolved_through_the_parent
      in_tmp_root do |root, outside|
        File.symlink(outside, File.join(root, "escape"))
        assert_equal File.join(outside, "a", "new.txt"), Capabilities.resolve_path(File.join(root, "escape", "a", "new.txt"))
        assert_equal File.join(root, "sub", "new.txt"),  Capabilities.resolve_path(File.join(root, "sub", "new.txt"))

        grant = Capabilities.new(fs_write: [File.join(root, "sub", "new.txt")]).intersect(Capabilities.new(fs_write: [root]))
        assert_equal [File.join(root, "sub", "new.txt")], grant.fs_write
      end
    end

    def test_sibling_with_root_as_name_prefix_is_denied
      in_tmp_root do |root|
        evil = "#{root}-evil"
        Dir.mkdir(evil)
        grant = Capabilities.new(fs_read: [evil, "#{root}-missing"]).intersect(Capabilities.new(fs_read: [root]))
        assert_empty grant.fs_read
      ensure
        FileUtils.remove_entry(evil) if evil
      end
    end

    def test_dot_dot_segments_cannot_climb_out_of_the_root
      in_tmp_root do |root, outside|
        Dir.mkdir(File.join(root, "sub"))
        declared = Capabilities.new(fs_read: [File.join(root, "sub", "..", "..", File.basename(outside)),
                                              File.join(root, "sub", "..", "sub")])
        grant = declared.intersect(Capabilities.new(fs_read: [root]))
        assert_equal [File.join(root, "sub")], grant.fs_read
      end
    end

    def test_broken_symlinks_and_loops_deny_without_raising
      in_tmp_root do |root|
        broken = File.join(root, "broken")
        File.symlink(File.join(root, "nowhere"), broken)
        File.symlink(File.join(root, "loop_b"), File.join(root, "loop_a"))
        File.symlink(File.join(root, "loop_a"), File.join(root, "loop_b"))
        requested = [broken, File.join(broken, "x"), File.join(root, "loop_a"), File.join(root, "loop_a", "x")]

        requested.each { |path| assert_nil Capabilities.resolve_path(path), "expected #{path} to be unresolvable" }
        assert_empty Capabilities.new(fs_read: requested).intersect(Capabilities.new(fs_read: [root])).fs_read
      end
    end

    def test_unresolvable_ceiling_root_grants_nothing
      in_tmp_root do |root|
        broken = File.join(root, "broken")
        File.symlink(File.join(root, "nowhere"), broken)
        declared = Capabilities.new(fs_read: [broken, File.join(broken, "x")])
        assert_empty declared.intersect(Capabilities.new(fs_read: [broken])).fs_read
      end
    end

    def test_resolve_path_denies_unusable_input
      [nil, "", "  ", 42, "bad\0path", "~no_such_user_robot_lab_118/x"].each do |path|
        assert_nil Capabilities.resolve_path(path), "expected #{path.inspect} to be unresolvable"
      end
    end

    def test_resolve_path_expands_relative_and_home_paths
      assert_equal File.realpath(Dir.pwd), Capabilities.resolve_path(".")
      assert_equal File.realpath(Dir.home), Capabilities.resolve_path("~")
      assert_equal "/", Capabilities.resolve_path("/")
    end

    def test_split_existing_returns_deepest_existing_ancestor
      in_tmp_root do |root|
        assert_equal [root, []],          Capabilities.split_existing(root)
        assert_equal [root, %w[a b]],     Capabilities.split_existing(File.join(root, "a", "b"))
        assert_equal ["/", []],           Capabilities.split_existing("/")
      end
    end

    def test_inside_compares_whole_segments
      assert Capabilities.inside?("/a/root", ["/a/root"])
      assert Capabilities.inside?("/a/root/x", ["/b", "/a/root"])
      assert Capabilities.inside?("/anything", ["/"])
      refute Capabilities.inside?("/a/root-evil", ["/a/root"])
      refute Capabilities.inside?("/a", ["/a/root"])
      refute Capabilities.inside?("/a/root", [])
    end

    def test_confine_returns_unique_resolved_paths
      in_tmp_root do |root|
        File.symlink(root, File.join(root, "self"))
        assert_equal [root], Capabilities.confine([root, File.join(root, "self"), "/etc"], [root])
        assert_empty Capabilities.confine([root], [])
      end
    end

    private

    # A config double shaped like RobotLab.config with a sandbox section.
    def config_double(fs_read: ["."], fs_write: [], network: false, timeout: 60)
      section = Struct.new(:fs_read, :fs_write, :network, :timeout).new(fs_read, fs_write, network, timeout)
      Struct.new(:sandbox).new(section)
    end

    # Yields two real (symlink-free) sibling temp directories: an allowed root
    # and a directory outside it. Both are removed afterwards.
    def in_tmp_root
      Dir.mktmpdir("caps") do |base|
        base = File.realpath(base)
        root    = File.join(base, "root")
        outside = File.join(base, "outside")
        Dir.mkdir(root)
        Dir.mkdir(outside)
        File.write(File.join(outside, "secret.txt"), "secret")
        yield root, outside
      end
    end
  end
end
