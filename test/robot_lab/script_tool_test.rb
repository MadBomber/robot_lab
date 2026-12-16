# frozen_string_literal: true

require 'test_helper'

module RobotLab
  class ScriptToolTest < Minitest::Test
    FIXTURE_SCRIPT = File.expand_path(
      '../fixtures/skills/scripted_skill/scripts/hello.sh', __dir__
    )

    # Stand-in for Process::Status, which cannot be built by hand.
    StubStatus = Struct.new(:exitstatus, :termsig, :stopsig) do
      def success?  = exitstatus&.zero?
      def signaled? = !termsig.nil?
      def stopped?  = !stopsig.nil?
    end

    def teardown
      ScriptTool.executor = nil
    end

    def test_from_path_returns_tool_instance
      tool = ScriptTool.from_path(FIXTURE_SCRIPT)
      refute_nil tool
      assert_respond_to tool, :name
    end

    def test_tool_name_derived_from_filename
      tool = ScriptTool.from_path(FIXTURE_SCRIPT)
      assert_equal 'hello', tool.name
    end

    def test_tool_description_from_first_comment
      tool = ScriptTool.from_path(FIXTURE_SCRIPT)
      assert_equal 'Say hello to the world', tool.description
    end

    def test_tool_execution_returns_script_output
      tool = ScriptTool.from_path(FIXTURE_SCRIPT)
      output = tool.call
      assert_includes output, 'Hello from AgentSkills script!'
    end

    def test_from_path_returns_nil_for_nonexecutable_script
      Tempfile.create(['nonexec', '.sh']) do |f|
        f.write("#!/bin/bash\necho hello")
        f.flush
        FileUtils.chmod(0o644, f.path)
        result = ScriptTool.from_path(f.path)
        assert_nil result
      end
    end

    def test_tool_name_with_hyphens_converted_to_underscores
      Dir.mktmpdir do |tmpdir|
        script_path = File.join(tmpdir, 'check-style.sh')
        File.write(script_path, "#!/bin/bash\necho ok")
        FileUtils.chmod(0o755, script_path)
        tool = ScriptTool.from_path(script_path)
        assert_equal 'check_style', tool.name
      end
    end

    def test_format_result_success_and_failure
      _o, ok   = Open3.capture2e('bash', '-c', 'exit 0')
      _o, fail = Open3.capture2e('bash', '-c', 'exit 3')
      assert_equal 'hi', ScriptTool.format_result('hi', ok)
      assert_includes ScriptTool.format_result('boom', fail), 'exit 3'
      assert_includes ScriptTool.format_result('partial', nil), 'timed out'
    end

    def test_format_result_names_the_signal_that_killed_the_script
      killed = StubStatus.new(nil, Signal.list['KILL'], nil)

      assert_equal "Error (killed by SIGKILL):\npartial", ScriptTool.format_result('partial', killed)
    end

    def test_format_result_for_a_script_really_killed_by_a_signal
      output, status = Open3.capture2e('bash', '-c', 'echo before; kill -TERM $$')

      assert_predicate status, :signaled?
      assert_equal "Error (killed by SIGTERM):\nbefore\n", ScriptTool.format_result(output, status)
    end

    def test_format_result_keeps_the_exit_code_for_a_plain_failure
      assert_equal "Error (exit 3):\nboom", ScriptTool.format_result('boom', StubStatus.new(3, nil, nil))
    end

    def test_failure_reason_reports_exit_signal_stop_and_unknown
      assert_equal 'exit 2',             ScriptTool.failure_reason(StubStatus.new(2, nil, nil))
      assert_equal 'killed by SIGSEGV',  ScriptTool.failure_reason(StubStatus.new(nil, Signal.list['SEGV'], nil))
      assert_equal 'stopped by SIGSTOP', ScriptTool.failure_reason(StubStatus.new(nil, nil, Signal.list['STOP']))
      assert_equal 'no exit status',     ScriptTool.failure_reason(StubStatus.new(nil, nil, nil))
    end

    def test_signal_label_adds_the_sig_prefix
      assert_equal 'SIGKILL', ScriptTool.signal_label(Signal.list['KILL'])
      assert_equal 'SIGXCPU', ScriptTool.signal_label(Signal.list['XCPU'])
    end

    def test_signal_label_falls_back_to_the_number_for_an_unknown_signal
      assert_nil Signal.signame(200)
      assert_equal 'signal 200', ScriptTool.signal_label(200)
    end

    def test_execute_runs_unconfined_when_no_executor_installed
      refute ScriptTool.executor
      out = ScriptTool.execute(['bash', '-c', 'echo plain'],
                               capabilities: RobotLab::Capabilities.new, skill_dir: Dir.pwd)
      assert_includes out, 'plain'
    end

    def test_execute_delegates_to_installed_executor
      calls = []
      ScriptTool.executor = lambda do |cmd, capabilities:, skill_dir:|
        calls << [cmd, capabilities, skill_dir]
        'from executor'
      end

      caps = RobotLab::Capabilities.new
      out  = ScriptTool.execute(['bash', '-c', 'echo plain'], capabilities: caps, skill_dir: '/tmp')

      assert_equal 'from executor', out
      assert_equal [[['bash', '-c', 'echo plain'], caps, '/tmp']], calls
    end
  end
end
