# frozen_string_literal: true

require_relative "lib/robot_lab/version"

Gem::Specification.new do |spec|
  spec.name = "robot_lab"
  spec.version = RobotLab::VERSION
  spec.authors = ["Dewayne VanHoozer"]
  spec.email = ["dvanhoozer@gmail.com"]

  spec.summary = "Ruby framework for building and orchestrating multi-robot LLM workflows"
  spec.description = <<~DESC
    RobotLab is a Ruby framework for building and orchestrating multi-robot LLM workflows.
    Built on ruby_llm, it provides robots with template-based prompts, tools, and shared
    memory; networks for coordinating multiple robots with intelligent routing; MCP (Model
    Context Protocol) integration for external tool servers; and a memory system with Redis
    backend and semantic caching. Optional gems add Rails integration (robot_lab-rails),
    durable learning (robot_lab-durable), Ractor concurrency (robot_lab-ractor), document
    storage (robot_lab-document_store), and OS-level skill-script confinement
    (robot_lab-sandbox). Core itself imposes no execution limitations.
  DESC
  spec.homepage = "https://github.com/MadBomber/robot_lab"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 4.0.9"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/MadBomber/robot_lab"
  spec.metadata["changelog_uri"] = "https://github.com/MadBomber/robot_lab/blob/main/CHANGELOG.md"
  spec.metadata["documentation_uri"] = "https://madbomber.github.io/robot_lab"
  spec.metadata["bug_tracker_uri"] = "https://github.com/MadBomber/robot_lab/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  # Ship only what a consumer of the gem needs: the library, RBS signatures,
  # executables, and the top-level README/CHANGELOG/LICENSE. Everything else in
  # the repo (docs site, examples with generated output, tests, tooling config,
  # design notes) lives on GitHub, not in the .gem.
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).select do |f|
      f.start_with?("lib/", "sig/", "exe/") ||
        %w[README.md CHANGELOG.md LICENSE.txt].include?(f)
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  # Core dependencies
  spec.add_dependency "myway_config", "~> 0.1"
  spec.add_dependency "zeitwerk", "~> 2.6"
  # 2.1 ships the built-in RubyLLM::MCP client that RobotLab::MCP builds on.
  spec.add_dependency "ruby_llm", ">= 2.2.0", "< 2.3"
  spec.add_dependency "ruby_llm-providers-apfel", "~> 0.2.1"
  spec.add_dependency "ruby_llm-providers-lms", "~> 0.2.1"
  spec.add_dependency "prompt_manager", "~> 1.0"
  spec.add_dependency "async", "~> 2.0"
  spec.add_dependency "typed_bus", ">= 0.0.1", "< 0.2"
  spec.add_dependency "simple_flow", "~> 0.4"
  # simple_flow requires tsort without declaring it; Ruby 4.1 moves tsort
  # from the default gems to the bundled gems.
  spec.add_dependency "tsort", ">= 0.2"
  # Required by Network's BusPoller (lib/robot_lab/bus_poller.rb requires it).
  spec.add_dependency "ractor_queue", "~> 0.2"

  # Optional text analysis dependencies.
  # Add to your application's Gemfile to enable compress_history and
  # RobotLab::Convergence:
  #   gem "classifier", "~> 2.3"

  # Optional semantic caching for Memory#cache:
  #   gem "ruby_llm-semantic_cache"
  # Its released versions pin ruby_llm 1.x, so it cannot co-resolve with
  # ruby_llm 2.0 yet; Memory runs with caching disabled when it is absent.
end
