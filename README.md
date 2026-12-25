# RobotLab

> [!TIP]
> **v0.7.0** adds `robot.shrink_history` with `:truncate` and `:summarize` strategies, message-count and token triggers for auto-compaction, and strict parsing of skill permissions. Compaction hooks should read `ctx.trigger` for why compaction fired, and `auto_compact` on a network now takes effect; see the [CHANGELOG](CHANGELOG.md).
>
> **v0.6.4** allows `typed_bus` 0.1.x and makes the development bundle work on the Ruby 4.1 previews; it has no API changes.
>
> **v0.6.3** adds `RobotLab::Delegate`, a built-in tool that lets a lead robot's LLM hand sub-tasks to a fixed set of worker robots and track their token cost. It also adds 18 runnable robot-team pattern examples in [`examples/36_robot_teams/`](examples/36_robot_teams/README.md).

> [!NOTE]
> See the [CHANGELOG](CHANGELOG.md) for the latest changes.  The [examples directory has a good cross section of demo apps](examples/README.md) that show-off the various capabilities of the RobotLab library.

<br>
<table>
<tr>
<td width="50%" align="center" valign="top">
<img src="docs/assets/images/robot_lab.jpg" alt="RobotLab"><br>
<em>"Build robots. Solve problems."</em>
</td>
<td width="50%" valign="top">
<strong>Key Features</strong><br>

- <strong>Multi-Robot Architecture</strong> - Build with specialized AI agents<br>
- <strong>Network Orchestration</strong> - Connect robots with flexible routing<br>
- <strong>Prompt Templates</strong> - Self-contained .md files with YAML front matter<br>
- <strong>Composable Skills</strong> - Mix reusable prompt behaviors into any robot<br>
- <strong>Extensible Tools</strong> - Custom capabilities with graceful error handling<br>
- <strong>Human-in-the-Loop</strong> - AskUser tool for interactive prompting<br>
- <strong>Content Streaming</strong> - Stored callbacks, per-call blocks, or both<br>
- <strong>MCP Integration</strong> - Tools, resources and prompts from MCP servers through ruby_llm's built-in client<br>
- <strong>Local LLM Providers</strong> - LM Studio (via ruby_llm-providers-lms), Ollama, and GPUStack via provider passthrough<br>
- <strong>Shared Memory</strong> - Reactive key-value store with subscriptions<br>
- <strong>Message Bus</strong> - Bidirectional robot communication via TypedBus<br>
- <strong>Dynamic Spawning</strong> - Robots create new robots at runtime<br>
- <strong>Hook System</strong> - Lifecycle hooks across every execution boundary for instrumentation, caching, and extensions<br>
- <strong>Layered Configuration</strong> - Cascading YAML, env vars, and RunConfig<br>
- <strong>Rails Integration</strong> - Generators, background jobs, Turbo Stream broadcasting (via <a href="https://github.com/MadBomber/robot_lab-rails">robot_lab-rails</a>)<br>
- <strong>Token &amp; Cost Tracking</strong> - Per-run and cumulative token counts on every robot<br>
- <strong>Tool Loop Circuit Breaker</strong> - <code>max_tool_rounds:</code> guards against runaway tool call loops<br>
- <strong>Doom Loop Detection</strong> - always-on detection of repeated or cyclic tool call patterns, tunable via <code>doom_loop_threshold:</code><br>
- <strong>Learning Accumulation</strong> - <code>robot.learn()</code> builds up cross-run observations with deduplication; <code>robot.unlearn()</code> removes one<br>
- <strong>Context Window Compression</strong> - <code>robot.shrink_history()</code> compresses (TF cosine scoring), truncates or summarizes old turns; <code>auto_compact</code> / <code>compact_at_*</code> do it automatically<br>
- <strong>Convergence Detection</strong> - <code>RobotLab::Convergence</code> detects when independent agents agree, enabling reconciler fast-path<br>
- <strong>Structured Delegation</strong> - <code>robot.delegate(to:, task:)</code> sync or async inter-robot calls with duration and token metadata; async fan-out via <code>DelegationFuture</code>
</td>
</tr>
</table>

<p>RobotLab enables sophisticated AI applications using multiple specialized robots (LLM agents) that work together to accomplish complex tasks. Each robot has its own instructions, skills, tools, and capabilities.  Review the [full documentation website](https://madbomber.github.io/robot_lab) and explore the [many examples](examples/README.md) available as working demo applications.</p>

## Installation

```bash
bundle add robot_lab
```

Or install it directly:

```bash
gem install robot_lab
```

### Requirements

- Ruby >= 4.0.9
- [One or more API Keys for LLM providers supported by RubyLLM](https://rubyllm.com/configuration/#provider-configuration)

For comprehensive guides and API documentation, visit **[https://madbomber.github.io/robot_lab](https://madbomber.github.io/robot_lab)**

## Getting Started

The simplest way to create a robot is with an inline `system_prompt`. This approach is ideal for development, testing, and quick prototyping:

```ruby
require "robot_lab"

# Create a robot with an inline system prompt
robot = RobotLab.build(
  name: "assistant",
  system_prompt: "You are a helpful assistant. Be concise and friendly."
)

# Run the robot
result = robot.run("What is the capital of France?")

puts result.last_text_content
# => "The capital of France is Paris."
```

### Local LLM Providers

For local LLM providers, use the `provider:` parameter. RubyLLM's provider list is the authority on valid values — `:ollama` and `:gpustack` are built in, and provider gems add more (alongside `:anthropic`, `:azure`, `:bedrock`, `:deepseek`, `:gemini`, `:mistral`, `:openai`, `:openrouter`, `:perplexity`, `:vertexai`, and `:xai`). The examples in this repo use LM Studio through the [ruby_llm-providers-lms](https://github.com/madbomber/ruby_llm-providers-lms) gem, which registers the `:lms` provider (defaults to `http://localhost:1234/v1`, no API key needed):

```ruby
require "ruby_llm/providers/lms"

robot = RobotLab.build(
  name: "local_bot",
  model: "qwen4-35b-a3b-mlx",   # complex work; use "openai/gpt-oss-20b" for simple chat
  provider: :lms,
  system_prompt: "You are a helpful assistant."
)
```

Specifying `provider:` also sets `assume_model_exists`, so the model name is not validated against a known-model list.

### Configuration

RobotLab uses [MywayConfig](https://github.com/MadBomber/myway_config) for layered configuration. Configuration is loaded automatically from multiple sources in priority order:

1. Bundled defaults (`lib/robot_lab/config/defaults.yml`)
2. Environment-specific overrides (development, test, production)
3. XDG user config (`~/.config/robot_lab/robot_lab.yml` — note the filename repeats the app name)
4. Project config (`./config/robot_lab.yml`)
5. Environment variables (`ROBOT_LAB_*` prefix)

```bash
# Set API keys via environment variables (double underscore for nesting)
export ROBOT_LAB_RUBY_LLM__ANTHROPIC_API_KEY=sk-ant-...
export ROBOT_LAB_RUBY_LLM__OPENAI_API_KEY=sk-...
export ROBOT_LAB_RUBY_LLM__MODEL=claude-sonnet-4-6
```

```ruby
# Access configuration values
RobotLab.config.ruby_llm.model            #=> "claude-sonnet-4-6"
RobotLab.config.ruby_llm.request_timeout  #=> 120
```

Or create a project config file at `./config/robot_lab.yml`:

```yaml
ruby_llm:
  model: claude-sonnet-4-6
  anthropic_api_key: sk-ant-...
  request_timeout: 180
```

Runtime-only attributes (such as the logger) can be set with a `configure` block:

```ruby
RobotLab.configure do |c|
  c.logger = Logger.new(File::NULL)   # silence logging
end
```

### Using Templates

For production applications, RobotLab supports a template system built on [PromptManager](https://github.com/MadBomber/prompt_manager). Templates allow you to:

- **Compose prompts** from reusable Markdown files
- **Inject dynamic context** at build-time
- **Version control** your prompts alongside your code
- **Share prompts** across multiple robots

Each template is a `.md` file with YAML front matter for metadata and parameters:

```
prompts/
  assistant.md
  classifier.md
  billing.md
```

Create a template at `prompts/assistant.md`:

```markdown
---
description: A helpful assistant
parameters:
  company_name: null
  tone: friendly
---
You are a helpful assistant for <%= company_name %>.

Your communication style should be <%= tone %>.

Your responsibilities:
- Answer questions accurately and concisely
- Be friendly and professional
- Admit when you don't know something
```

Reference the template by symbol:

```ruby
robot = RobotLab.build(
  name: "assistant",
  template: :assistant,
  context: { company_name: "Acme Corp", tone: "professional" }
)
```

### Self-Contained Templates

Templates can declare tools, MCP servers, name, and description in front matter, making the `.md` file a complete robot definition:

```markdown
---
description: GitHub assistant with MCP tool access
robot_name: github_bot
tools:
  - CodeSearchTool
mcp:
  - name: github
    transport:
      type: stdio
      command: npx
      args: ["-y", "@modelcontextprotocol/server-github"]
model: claude-sonnet-4-6
---
You are a GitHub assistant. Use available tools to help with repository tasks.
```

```ruby
# Template provides everything — minimal constructor call
robot = RobotLab.build(template: :github_assistant)
```

Front matter supports: `description`, `robot_name`, `tools`, `mcp`, `skills`, `parameters`, and LLM config keys. Constructor-provided values always take precedence over front matter.

> [!IMPORTANT]
> Of the LLM config keys, only **`model`** and **`temperature`** currently take effect from front matter. `top_p`, `top_k`, `max_tokens`, `presence_penalty`, `frequency_penalty`, and `stop` are parsed but not applied — set those as constructor kwargs (or via `config:`), where they do work.

### Composable Skills

Skills let you compose robot behaviors from reusable templates. A skill is just a template whose prompt body is prepended before the main template. Use skills to mix in capabilities like "ask clarifying questions", "respond in JSON", or "follow safety guidelines" without creating a dedicated template for every combination.

```ruby
# Compose a support robot from reusable skills
robot = RobotLab.build(
  name: "support",
  template: :support_agent,
  skills: [:clarifier, :sentiment_aware, :json_responder],
  context: { company: "Acme Corp" }
)
```

Skills can also be declared in template front matter:

```markdown
---
description: Support agent with built-in skills
skills:
  - clarifier
  - sentiment_aware
---
You are a support agent for <%= company %>.
```

Skills are expanded depth-first and can reference other skills (with automatic cycle detection). Config cascades through skills in order — later values override earlier ones, and constructor kwargs always win.

### Combining Templates with System Prompts

The `system_prompt` parameter can also be used alongside a template. When both are provided, the template renders first and the `system_prompt` is appended, producing a single combined system message. The appended text also survives template re-rendering, so it persists across `run()` calls that supply runtime context. This is particularly useful during development and testing when you want to add temporary instructions or context to an existing template:

```ruby
robot = RobotLab.build(
  name: "assistant",
  template: :assistant,
  context: { company_name: "Acme Corp", tone: "friendly" },
  system_prompt: "DEBUG MODE: Log all tool calls. Today's date is #{Date.today}."
)
```

### Shared Configuration with RunConfig

`RunConfig` lets you define operational defaults. For a single robot they cascade from least- to most-specific: template front matter -> `config:` -> constructor kwargs. Front matter is the *base*, not an override — constructor kwargs always win.

```ruby
# Create a shared config
shared = RobotLab::RunConfig.new(
  model: "claude-sonnet-4-6",
  temperature: 0.7,
  max_tokens: 2000
)

# Apply to individual robots
robot = RobotLab.build(
  name: "writer",
  system_prompt: "You are a creative writer.",
  config: shared
)

# Apply at the network level (see the note below on what actually propagates)
network = RobotLab.create_network(name: "pipeline", config: shared) do
  task :analyzer, analyzer_robot, depends_on: :none
  task :writer, writer_robot, depends_on: [:analyzer]
end

# Robot-specific kwargs always override the shared config
robot = RobotLab.build(
  name: "fast_bot",
  system_prompt: "Be brief.",
  config: shared,
  temperature: 0.3  # overrides shared config's 0.7
)
```

> [!IMPORTANT]
> A network-level `config:` propagates only `mcp` and `tools` down to its robots, and only when the robot opts in with `mcp: :inherit` / `tools: :inherit` — `:none` at any level resolves to an empty list. The one other exception is the auto-compaction fields (`auto_compact`, `compact_*`), which a network config supplies as run-time defaults to every member robot. LLM fields (`model`, `temperature`, `max_tokens`, …) and callbacks (`on_content`) are read from each robot's own config at construction time, so they are **not** inherited from the network. To share LLM settings, pass the same `RunConfig` to each robot via `config:`.
>
> `max_concurrent_robots` is the one field the network itself consumes.

RunConfig supports keyword construction, block DSL, and merge semantics:

```ruby
# Block DSL
config = RobotLab::RunConfig.new do |c|
  c.model "claude-sonnet-4-6"
  c.temperature 0.7
end

# Merge (more-specific wins)
network_config = RobotLab::RunConfig.new(model: "claude-sonnet-4-6", temperature: 0.5)
robot_config   = RobotLab::RunConfig.new(temperature: 0.9)
effective      = network_config.merge(robot_config)
effective.temperature  #=> 0.9
effective.model        #=> "claude-sonnet-4-6"
```

### Chaining Configuration

Robots support method chaining to adjust configuration after creation. The `with_*` methods are delegated dynamically from the underlying `RubyLLM::Chat`, so the available set is whatever that class defines — currently `with_context`, `with_headers`, `with_instructions`, `with_model`, `with_params`, `with_schema`, `with_temperature`, `with_thinking`, `with_tool`, and `with_tools`. Each returns the robot, so calls chain.

```ruby
robot = RobotLab.build(name: "writer", system_prompt: "You are a creative writer.")

result = robot
  .with_temperature(0.9)
  .with_model("claude-sonnet-4-6")
  .run("Write a haiku about Ruby programming")
```

There is no `with_max_tokens`. Set token limits in the constructor, or pass them through `with_params`:

```ruby
robot = RobotLab.build(name: "writer", system_prompt: "...", max_tokens: 2000)

# or, after creation
robot.with_params(max_tokens: 2000)
```

## Graceful Tool Error Handling

`RobotLab::Tool` automatically catches exceptions in `execute` and returns a plain-text error to the LLM instead of crashing the run. The LLM can then reason about the error and try an alternative approach.

```ruby
tool = RobotLab::Tool.create(name: "fetch_data") do |args|
  raise IOError, "connection refused"
end

result = tool.call
# => "Error (fetch_data): connection refused"
```

This applies to every `RobotLab::Tool` — subclasses and factory tools. (MCP tools are `RubyLLM::MCP::Tool` instances; a server failing one of their calls becomes an `{ error: }` tool result instead, and `:tool_call` hooks see it as `tool_error`.) For critical tools where you want exceptions to propagate, opt out per class:

```ruby
class CriticalTool < RobotLab::Tool
  self.raise_on_error = true
  # ...
end
```

A tool can also ask the user something with `ask`. The robot's `on_input_request:` answers, and `execute` runs again from the top with the answer; without it, the question is declined and `ask` returns `nil`:

```ruby
class BookFlight < RobotLab::Tool
  description "Book a flight"
  parameter :to, type: "string", description: "Destination"

  def execute(to:)
    seat = ask("Window or aisle?", choices: %w[window aisle]) or return "No seat chosen."
    "Booked #{to}, #{seat}"
  end
end

robot = RobotLab.build(
  name: "travel",
  local_tools: [BookFlight],
  on_input_request: ->(question) { puts question.message; { answer: $stdin.gets.chomp } }
)
```

See [Asking the User from a Tool](https://madbomber.github.io/robot_lab/guides/using-tools/#asking-the-user-from-a-tool).

`robot.cancel` stops a run in progress: `run` raises `RubyLLM::CancelledError`, which is never handed to the model as a tool error. See [Cancelled and Timed-Out Calls](https://madbomber.github.io/robot_lab/guides/using-tools/#cancelled-and-timed-out-calls).

## Creating a Robot with Tools

```ruby
# Define tools using RubyLLM::Tool
class Magic8Ball < RubyLLM::Tool
  description "Consult the mystical Magic 8-Ball for guidance on yes/no questions"

  parameter :question, type: "string", description: "A yes/no question to ask the oracle"

  RESPONSES = [
    { answer: "It is certain", certainty: 0.95, vibe: "positive" },
    { answer: "Ask again later", certainty: 0.10, vibe: "evasive" },
    { answer: "Don't count on it", certainty: 0.85, vibe: "negative" },
    { answer: "Signs point to yes", certainty: 0.75, vibe: "positive" },
    { answer: "Reply hazy, try again", certainty: 0.05, vibe: "evasive" },
    { answer: "My sources say no", certainty: 0.80, vibe: "negative" },
    { answer: "Outlook good", certainty: 0.70, vibe: "positive" },
    { answer: "Cannot predict now", certainty: 0.00, vibe: "evasive" }
  ].freeze

  def execute(question:)
    response = RESPONSES.sample
    { question: question, **response }
  end
end

# Create robot with tools via local_tools: parameter
robot = RobotLab.build(
  name: "oracle",
  system_prompt: "You are a mystical oracle. Use the Magic 8-Ball to answer questions about the future.",
  local_tools: [Magic8Ball]
)

# NOTE the `tools: :inherit` — see the warning below
result = robot.run("Should I start learning Rust?", tools: :inherit)
```

> [!WARNING]
> `run()` defaults to `tools: :none` and `mcp: :none`, and `:none` means **send zero tools this turn**. Attaching tools with `local_tools:` (or servers with `mcp:`) is therefore not enough on its own — a plain `robot.run("...")` sends the LLM no tools at all and contacts no MCP servers.
>
> Pass `tools: :inherit` / `mcp: :inherit` on each run to use what the robot has attached:
>
> ```ruby
> robot.run("...", tools: :inherit)              # send attached tools
> robot.run("...", mcp: :inherit, tools: :inherit)  # select MCP servers + send their tools
> ```
>
> `:inherit` means "no filter, use everything attached"; an explicit array acts as a name allowlist. Note that `tools: :inherit` at *build* time behaves differently — it resolves against the parent level, so keep `:inherit` on the `run()` call.

## Orchestrating Multiple Robots

Networks use [SimpleFlow](https://github.com/MadBomber/simple_flow) pipelines with optional task activation for intelligent routing:

```ruby
# Custom classifier that activates the appropriate specialist
class ClassifierRobot < RobotLab::Robot
  def call(result)
    context = extract_run_context(result)
    message = context.delete(:message)

    robot_result = run(message, **context)

    new_result = result
      .with_context(@name.to_sym, robot_result)
      .continue(robot_result)

    # Route based on classification
    category = robot_result.last_text_content.to_s.strip.downcase
    case category
    when /billing/ then new_result.activate(:billing)
    when /technical/ then new_result.activate(:technical)
    else new_result.activate(:general)
    end
  end
end

# Create specialized robots
classifier = ClassifierRobot.new(
  name: "classifier",
  template: :classifier
)

billing_robot = RobotLab.build(name: "billing", template: :billing)
technical_robot = RobotLab.build(name: "technical", template: :technical)
general_robot = RobotLab.build(name: "general", template: :general)

# Create network with optional task routing
network = RobotLab.create_network(name: "support") do
  task :classifier, classifier, depends_on: :none
  task :billing, billing_robot, depends_on: :optional
  task :technical, technical_robot, depends_on: :optional
  task :general, general_robot, depends_on: :optional
end

# Run the network
result = network.run(message: "I was charged twice for my subscription")
puts result.value.last_text_content
```

A robot that raises does not crash the network. Its result says so, and the steps after it still run:

```ruby
billing = result.context[:billing]
if billing&.failed?
  puts "Billing failed: #{billing.error[:class]}: #{billing.error[:message]}"
end
```

## Memory

Two independent mechanisms carry state across runs, and it is worth keeping them straight:

- **Chat history** — each robot owns a persistent `RubyLLM::Chat`, so conversational context carries forward automatically with no work on your part.
- **`RobotLab::Memory`** — an explicit key-value store you read and write yourself, shared across robots when they run inside a network.

```ruby
robot = RobotLab.build(name: "assistant", system_prompt: "You are helpful.")

robot.run("My name is Alice")
robot.run("What's my name?")  # answered from the persistent chat history

# Access robot's memory (the explicit key-value store)
robot.memory[:user_id] = 123
robot.memory.data[:category] = "billing"

# Runtime memory injection
robot.run("Help me", memory: { session_id: "abc123", tier: "premium" })

# Reset the key-value store (does NOT clear chat history)
robot.reset_memory

# Clear chat history instead, keeping the system prompt
robot.clear_messages
```

Networks pass context through SimpleFlow::Result:

```ruby
# Create network with specialized robots
network = RobotLab.create_network(name: "support") do
  task :classifier, classifier, depends_on: :none
  task :billing, billing_robot, depends_on: :optional
end

# Run with context - available to all robots
result = network.run(
  message: "I have a billing question",
  customer_id: 456,
  ticket_id: "TKT-123"
)

# Access results from specific robots
classifier_result = result.context[:classifier]
billing_result = result.context[:billing]

# The final value is the last robot's output
puts result.value.last_text_content
```

Results are keyed in `result.context` by the **robot's** `name`, not by the task name given to `task`. Keep the two identical unless you have a reason not to.

## MCP Integration

RobotLab uses ruby_llm's built-in MCP client (`RubyLLM::MCP`, stdio and Streamable HTTP). A server is a config Hash, a `RubyLLM::MCP` subclass, or an instance:

```ruby
# A config Hash — the same shape works in template front matter and Network#task(mcp:)
filesystem = {
  name: "filesystem",
  transport: {
    type: "stdio",
    command: "npx",
    args: ["-y", "@modelcontextprotocol/server-filesystem", "/path/to/allowed/directory"]
  },
  timeout: 30  # seconds; absent means ruby_llm's request_timeout
}

# Or anything RubyLLM::MCP's class DSL offers
class GitHub < RubyLLM::MCP
  command "github-mcp-server", "stdio"
  env GITHUB_PERSONAL_ACCESS_TOKEN: ENV["GITHUB_PERSONAL_ACCESS_TOKEN"]
  requires_approval if: :destructive?
end

robot = RobotLab.build(
  name: "developer",
  template: :developer,
  mcp: [filesystem, GitHub],
  tool_approval: :approve   # approval-gated tools are denied unless allowed here or via on_tool_approval:
)

# Servers connect on the first run that selects them; connect_mcp! connects now
robot.connect_mcp!
puts "Failed: #{robot.failed_mcp_server_names}" if robot.failed_mcp_server_names.any?

# run() defaults to mcp: :none / tools: :none — ask for the servers and their tools per run
result = robot.run("List the files in the current directory", mcp: :inherit, tools: :inherit)

# The full ruby_llm surface is one lookup away
robot.mcp[:filesystem].resources
robot.run(robot.mcp[:git_hub].prompt("code_review", code: diff), mcp: :inherit)

robot.disconnect   # closes every server (stopping stdio processes); they reconnect on next use
```

Connection failures are logged, recorded in `robot.mcp_failures` and retried on the next run that selects the server; they are not raised, and one failing server does not stop the others. A server failing during a tool call becomes an `{ error: }` tool result rather than aborting the run. See the [MCP Integration guide](docs/guides/mcp-integration.md), including its "Migrating from 0.3" section.

## Message Bus

Robots can communicate bidirectionally via an optional message bus, independent of the Network pipeline. This enables negotiation loops, convergence patterns, and cyclic workflows.

Connect robots to a bus at construction time with `bus:`, or after creation with `with_bus`:

```ruby
require "robot_lab"

bus = TypedBus::MessageBus.new

class Comedian < RobotLab::Robot
  def initialize(bus:)
    super(name: "bob", template: :comedian, bus: bus)
    on_message do |message|
      joke = run(message.content.to_s).last_text_content.strip
      send_reply(to: message.from.to_sym, content: joke, in_reply_to: message.key)
    end
  end
end

class ComedyCritic < RobotLab::Robot
  def initialize(bus:)
    super(name: "alice", template: :comedy_critic, bus: bus)
    @accepted = false
    on_message do |message|
      verdict = run("Evaluate this joke:\n\n#{message.content}").last_text_content.strip
      @accepted = verdict.start_with?("FUNNY")
      send_message(to: :bob, content: "Try again.") unless @accepted
    end
  end
  attr_reader :accepted
end

bob   = Comedian.new(bus: bus)
alice = ComedyCritic.new(bus: bus)
alice.send_message(to: :bob, content: "Tell me a funny robot joke.")
```

Key features:

- **Typed channels** — only `RobotMessage` objects are accepted (type enforcement via `typed_bus`)
- **Auto-ACK** — `on_message { |message| }` auto-acknowledges; use `|delivery, message|` for manual ACK/NACK
- **Reply correlation** — `send_reply(to:, content:, in_reply_to:)` tracks conversation threads
- **Outbox tracking** — sent messages tracked in `robot.outbox` with status and replies
- **Independent of Network** — bus communication works without a Network pipeline

## Dynamic Robot Spawning

Robots can create new robots at runtime using `spawn`. The bus is created lazily — no upfront wiring required:

```ruby
require "robot_lab"

class Dispatcher < RobotLab::Robot
  attr_reader :spawned

  def initialize(bus: nil)
    super(name: "dispatcher", system_prompt: "Decide which specialist to create.", bus: bus)
    @spawned = {}

    on_message do |message|
      puts "Got reply from #{message.from}: #{message.content.to_s.lines.first&.strip}"
    end
  end

  def dispatch(question)
    # Spawn a specialist (reuse if already spawned)
    specialist = @spawned["helper"] ||= spawn(
      name: "helper",
      system_prompt: "You answer questions concisely."
    )

    # Have the specialist work and reply
    answer = specialist.run(question).last_text_content.strip
    specialist.send_message(to: :dispatcher, content: answer)
  end
end

dispatcher = Dispatcher.new
dispatcher.dispatch("What is the capital of France?")
```

Key features:

- **`spawn`** — creates a child robot on the same bus; creates a bus lazily if none exists
- **`with_bus`** — connect a robot to a bus after creation (`bot.with_bus(existing_bus)`)
- **Fan-out** — multiple robots with the same name all receive messages sent to that name
- **No setup required** — bus and channels are created automatically on first use

## Streaming

Stream LLM content in real-time using a stored callback, a per-call block, or both. Each receives a [`RubyLLM::Chunk`](https://rubyllm.com/streaming/#basic-streaming) — use `chunk.content` for the text delta. Chunks also carry `model_id`, `tool_calls`, `thinking`, and token usage on the final chunk.

### Stored Callback (`on_content:`)

Wire streaming at build time. The callback fires on every `run()` call automatically:

```ruby
robot = RobotLab.build(
  name: "assistant",
  system_prompt: "You are helpful.",
  on_content: ->(chunk) { print chunk.content }
)

robot.run("Tell me a story")  # streams automatically
```

### Per-Call Block

Pass a block to `run()` for one-off streaming:

```ruby
robot = RobotLab.build(name: "assistant", system_prompt: "You are helpful.")

robot.run("Tell me a story") { |chunk| print chunk.content }
```

### Both Together

When both a stored callback and a runtime block are provided, both fire (stored first):

```ruby
robot = RobotLab.build(
  name: "assistant",
  system_prompt: "You are helpful.",
  on_content: ->(chunk) { log_chunk(chunk.content) }
)

robot.run("Tell me a story") { |chunk| stream_to_client(chunk.content) }
```

The `on_content:` callback is a `RunConfig` field, so it can also be supplied through a robot's `config:` instead of as a constructor kwarg. It is read from the robot's own config at construction time — a network-level `config:` does not supply it.

## Token & Cost Tracking

Every `robot.run()` returns a `RobotResult` that carries token usage for that call. The robot itself accumulates running totals across all runs.

```ruby
robot = RobotLab.build(name: "analyst", system_prompt: "You are helpful.")

result = robot.run("What is a stack?")
puts result.input_tokens   # tokens sent to the LLM this run
puts result.output_tokens  # tokens generated this run

puts robot.total_input_tokens   # cumulative across all runs
puts robot.total_output_tokens
```

To start a fresh cost batch without rebuilding the robot, call `reset_token_totals`. This resets the **accounting counter only** — the chat history keeps accumulating, so subsequent `input_tokens` will reflect the full context window sent to the API:

```ruby
robot.reset_token_totals
puts robot.total_input_tokens  # => 0
```

Token counts are zero for providers that do not return usage data.

## Tool Loop Circuit Breaker

Set `max_tool_rounds:` to prevent a robot from looping indefinitely through tool calls. When the limit is exceeded, `RobotLab::ToolLoopError` is raised.

```ruby
robot = RobotLab.build(
  name: "runner",
  system_prompt: "Execute every step.",
  local_tools: [StepTool],
  max_tool_rounds: 10
)

begin
  robot.run("Run all steps.")
rescue RobotLab::ToolLoopError => e
  puts e.message
  # "Circuit breaker triggered: 11 tool calls exceeded max_tool_rounds (10)"
end
```

After a `ToolLoopError` the chat contains a dangling `tool_use` block with no matching `tool_result`. Most providers (including Anthropic) will reject any subsequent request with that history. Call `clear_messages` before reusing the robot:

```ruby
robot.clear_messages   # flushes broken history; system prompt is kept
result = robot.run("Something new.")  # robot is healthy again
```

## Doom Loop Detection

Doom loop detection catches the subtler failure mode where a robot repeats the same tool call pattern indefinitely — not hitting `max_tool_rounds`, but cycling through the same sequence over and over.

Unlike the circuit breaker, doom loop detection is **always active** — it is installed on every run. `doom_loop_threshold:` tunes the sensitivity; it does not switch the feature on. The default threshold is `3`.

```ruby
robot = RobotLab.build(
  name: "runner",
  system_prompt: "Execute steps.",
  local_tools: [StepTool],
  doom_loop_threshold: 5   # tolerate more repetition before warning (default: 3)
)
```

When a doom loop is detected, a warning is embedded directly into the tool result, prompting the LLM to try a different approach. Detection covers both consecutive repetition (`A,A,A`) and cyclic patterns (`A,B,C,A,B,C`). Via `RunConfig`:

```ruby
config = RobotLab::RunConfig.new(doom_loop_threshold: 3)
robot  = RobotLab.build(name: "runner", system_prompt: "...", config: config)
```

## Automatic Context Compaction

Auto-compaction shrinks the conversation history automatically before each `run()`, preventing context overflow without manual intervention.

`auto_compact` and the `compact_*` fields are `RunConfig` fields, not constructor keywords — pass them via `config:`:

```ruby
# Built-in trigger: compact when estimated token usage exceeds 80% of context window
robot = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a research analyst.",
  config: RobotLab::RunConfig.new(auto_compact: :context_window)
)

# Tune the threshold (here: compact at 70%)
robot = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a research analyst.",
  config: RobotLab::RunConfig.new(
    auto_compact:      :context_window,
    compact_threshold: 0.70
  )
)

# Message-count or token trigger with a chosen strategy (no auto_compact value needed)
robot = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a research analyst.",
  config: RobotLab::RunConfig.new(
    compact_at_messages: 40,                    # or compact_at_tokens: 6_000
    compact_strategy:    :truncate,             # :compress (default), :truncate, :summarize
    compact_options:     { max_messages: 20 }   # options of that strategy
  )
)

# Application-owned compaction: full control over when and how
robot = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a research analyst.",
  config: RobotLab::RunConfig.new(
    auto_compact: ->(r) { r.compress_history(recent_turns: 5) if r.chat.messages.size > 40 }
  )
)
```

| Value | Behaviour |
|-------|-----------|
| `nil` | No automatic compaction unless `compact_at_messages` / `compact_at_tokens` is set (default) |
| `:none` | Never compact, even when a threshold is set (lets a robot opt out of a network default) |
| `:context_window` | Compact when estimated token usage reaches `compact_threshold` fraction of model's context window |
| `Proc` | Called with the robot before each `run()`; application decides when and how to compact (the `compact_*` fields are ignored) |

| Field | Default | Meaning |
|-------|---------|---------|
| `compact_threshold` | `0.80` | Context-window fraction for `:context_window` |
| `compact_at_messages` | `nil` | Compact when the history holds more than this many messages |
| `compact_at_tokens` | `nil` | Compact when estimated tokens (`characters / 4`) exceed this |
| `compact_strategy` | `:compress` | `:compress`, `:truncate` or `:summarize` |
| `compact_options` | `{}` | Options for the strategy; `:truncate` without a target shrinks to half the limit that fired |

Setting a threshold is enough to enable auto-compaction. When several triggers are set, the first that fires (messages, then tokens, then context window) is reported and compaction runs once. The fields also work as a network-level `config:` default and in template front matter.

The default `:compress` strategy uses the optional `classifier` gem; if it is missing, compaction is skipped with a logged warning rather than raising. `compact_strategy: :truncate` (and `:summarize`) need no optional gem. A built-in strategy that fails is logged and skipped, not raised out of `run`; only a cancellation is. The `:compaction` hooks report the trigger, the strategy that ran, and the messages before and after — see the [hooks guide](docs/guides/hooks.md).

## Learning Accumulation

`robot.learn(text)` records a cross-run observation. On each subsequent `run()`, active learnings are automatically prepended to the user message as a `LEARNINGS FROM PREVIOUS RUNS:` block so the LLM can incorporate prior context without needing a persistent chat:

```ruby
reviewer = RobotLab.build(
  name: "reviewer",
  system_prompt: "You are a Ruby code reviewer."
)

reviewer.run("Review snippet A")
reviewer.learn("This codebase prefers map/collect over manual array accumulation")

reviewer.run("Review snippet B")  # learning is injected automatically
```

Cross-session learning promotion is provided by the [robot_lab-durable](https://github.com/MadBomber/robot_lab-durable) gem, which hooks the `:learn` lifecycle family. See that gem's documentation for setup.

Learnings deduplicate bidirectionally: if a broader learning is added that contains an existing narrower one, the narrower one is dropped. Learnings are persisted to the robot's `Memory` for the lifetime of that robot.

```ruby
reviewer.learnings          # => ["This codebase prefers map/collect..."]
reviewer.learn("new fact")  # deduplicates before storing
```

`robot.unlearn(text)` removes a learning that turned out to be wrong, from both the robot and its memory. The text must match the whole learning exactly (surrounding whitespace is ignored); without a match nothing changes. Like `learn`, it returns the robot, so a correction can be chained:

```ruby
reviewer.unlearn("new fact").learn("corrected fact")
```

## Context Window Compression

`robot.shrink_history(strategy:)` reduces a robot's conversation history on demand. Three strategies are built in; all of them keep system messages and tool call/result pairs in place:

```ruby
# Truncate: keep the newest messages, drop the rest. No optional gem.
robot.shrink_history(strategy: :truncate, max_messages: 20)
robot.shrink_history(strategy: :truncate, max_tokens: 8_000)   # estimated as characters / 4

# Summarize: replace everything older than the last 5 turns with one summary message
robot.shrink_history(
  strategy:   :summarize,
  keep_turns: 5,
  summarizer: ->(text) { summarizer_bot.run("Summarize: #{text}").reply }
)

# Compress (the default strategy): relevance scoring, same as compress_history
robot.shrink_history(recent_turns: 3)
```

Truncation keeps a window that starts on a user message, so no assistant reply is left without its question. `:summarize` without a `summarizer:` falls back to `:truncate` with a logged warning. See the [observability guide](docs/guides/observability.md#context-window-compression) for every rule.

`robot.compress_history` is the `:compress` strategy: it prunes old conversation turns using term-frequency cosine similarity, keeping only turns that are relevant to the most recent context.

Scoring uses raw term frequencies without IDF weighting — on a topic-focused conversation, IDF would suppress exactly the recurring terms that signal relevance.

```ruby
# Basic compression: protect the 3 most recent turns, drop unrelated old turns
robot.compress_history

# Tune the thresholds
robot.compress_history(
  recent_turns:   5,    # protect this many recent user+assistant pairs
  keep_threshold: 0.6,  # turns scoring >= this are kept verbatim
  drop_threshold: 0.2   # turns scoring < this are dropped
)

# Summarize medium-relevance turns instead of dropping them
summarizer_bot = RobotLab.build(name: "summarizer", system_prompt: "Summarize concisely.")
robot.compress_history(
  summarizer: ->(text) { summarizer_bot.run("One sentence: #{text}").reply }
)
```

`compress_history` requires the optional `classifier` gem (`~> 2.3`); `:truncate` and `:summarize` do not. Add it to your Gemfile:

```ruby
gem "classifier", "~> 2.3"
```

## Convergence Detection

`RobotLab::Convergence` detects when two independent agents have reached the same conclusion using term-frequency cosine similarity (no IDF — on a two-document comparison, IDF collapses the shared terms to zero). Use it to skip an expensive reconciler LLM call when verifiers already agree.

```ruby
# Check similarity directly
score = RobotLab::Convergence.similarity(result_a.reply, result_b.reply)
# => 0.92

# Boolean check against a threshold (default: 0.85)
RobotLab::Convergence.detected?(result_a.reply, result_b.reply)
# => true

# Use a custom threshold
RobotLab::Convergence.detected?(text_a, text_b, threshold: 0.75)
```

`similarity` returns `0.0` if either text is blank or shorter than 30 characters (`Convergence::MIN_TEXT_LENGTH`), since term-frequency scoring is not meaningful on very short strings. Short replies like `"yes"` will therefore never register as converged.

A common pattern is a gate robot that decides whether reconciliation is needed. Routing is done by overriding `call` and activating an `depends_on: :optional` task — networks have no separate router parameter:

```ruby
class ConvergenceGate < RobotLab::Robot
  def call(result)
    a = result.context[:verifier_a]&.reply.to_s
    b = result.context[:verifier_b]&.reply.to_s

    # Converged? Pass the result straight through and leave :reconciler dormant.
    RobotLab::Convergence.detected?(a, b) ? result : result.activate(:reconciler)
  end
end

network = RobotLab.create_network(name: "verify") do
  task :verifier_a, verifier_a, depends_on: :none
  task :verifier_b, verifier_b, depends_on: :none
  task :gate,       ConvergenceGate.new(name: "gate"), depends_on: [:verifier_a, :verifier_b]
  task :reconciler, reconciler,  depends_on: :optional
end

result = network.run(message: "Audit this change")
result.context.key?(:reconciler)  # => false when the verifiers agreed
```

Requires the `classifier` gem (`~> 2.3`).

## Structured Delegation

`robot.delegate(to:, task:)` dispatches work to another robot and returns the result, with duration and token metadata attached. Pass `async: true` for non-blocking fan-out.

```ruby
analyst  = RobotLab.build(name: "analyst",  system_prompt: "Analyze data.")
writer   = RobotLab.build(name: "writer",   system_prompt: "Write reports.")
manager  = RobotLab.build(name: "manager",  system_prompt: "Coordinate work.")

# Synchronous delegation — blocks until done
result = manager.delegate(to: analyst, task: "Analyze Q3 sales data")
puts result.reply
puts "%.2fs, %d tokens" % [result.duration, result.output_tokens]

# Asynchronous fan-out — returns immediately
f1 = manager.delegate(to: analyst, task: "Analyze Q3 sales", async: true)
f2 = manager.delegate(to: writer,  task: "Draft Q3 summary", async: true)

# Do other work here while both run in parallel...

analysis = f1.value           # blocks until resolved
summary  = f2.value           # blocks until resolved

# With a timeout
result = f1.value(timeout: 30)  # raises DelegationFuture::DelegationTimeout if too slow
```

`DelegationFuture` attributes:

```ruby
future.resolved?      # => true/false (non-blocking poll)
future.robot_name     # => "analyst"
future.delegated_by   # => "manager"
```

## Hook System

RobotLab's hook system lets you intercept any point in a robot's execution pipeline without modifying framework code. Hooks use handler classes — subclasses of `RobotLab::Hook` that define lifecycle callbacks as class methods.

```ruby
class TimerHook < RobotLab::Hook
  # namespace is auto-derived: TimerHook → :timer_hook
  # override with: self.namespace = :timer

  def self.before_run(ctx)
    ctx.local.start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def self.after_run(ctx)
    elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - ctx.local.start) * 1000).round(1)
    puts "[timer] #{ctx.robot.name} #{elapsed}ms"
  end

  def self.on_error(ctx)
    puts "[timer] #{ctx.robot.name} failed: #{ctx.error.message}"
  end
end
```

Register at the global, network, or robot level — or for a single call:

```ruby
RobotLab.on(TimerHook)              # every robot in this process
network.on(TimerHook)               # robots inside this network only
robot.on(TimerHook)                 # this robot only
robot.run("msg", hooks: TimerHook)  # this call only
robot.run("msg", hooks: [TimerHook, OtherHook])
```

Pass `context:` to set default `DotState` values for the handler's namespace before each callback fires:

```ruby
RobotLab.on(TimerHook, context: { threshold_ms: 500 })
```

Around hooks receive a block and must call it — and return its value — so the actual work executes:

```ruby
class PerfHook < RobotLab::Hook
  self.namespace = :perf

  def self.around_run(ctx, &block)
    t0     = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = block.call   # executes the run
    ms     = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(1)
    $stderr.puts "[perf] #{ctx.robot.name} #{ms}ms"
    result                # must return the result
  end
end
```

Because handler classes are Ruby constants (not Procs), all hook registrations are natively Ractor-serializable.

See the [full Hook System guide](docs/guides/hooks.md) for all hook families, context objects, and extension patterns.

## Extension Gems

RobotLab's optional capabilities are packaged as separate gems:

| Gem | Description |
|-----|-------------|
| [robot_lab-a2a](https://github.com/MadBomber/robot_lab-a2a) | Expose robots and networks as Agent2Agent (A2A) protocol services over HTTP+SSE |
| robot_lab-acp (not yet released) | Run robots and networks in code editors such as Zed over the Agent Client Protocol (ACP) |
| [robot_lab-audit](https://github.com/MadBomber/robot_lab-audit) | SQLite-backed execution audit log wired through the Hook system |
| [robot_lab-cyborg](https://github.com/MadBomber/robot_lab-cyborg) | A person as a peer worker in a network, taking and issuing tasks alongside robots |
| [robot_lab-discovery](https://github.com/MadBomber/robot_lab-discovery) | Zero-configuration mDNS/DNS-SD robot discovery on local networks |
| [robot_lab-document_store](https://github.com/MadBomber/robot_lab-document_store) | Embedding-based semantic document store for search / RAG |
| [robot_lab-durable](https://github.com/MadBomber/robot_lab-durable) | HTM-backed long-term memory and cross-session knowledge persistence |
| [robot_lab-ractor](https://github.com/MadBomber/robot_lab-ractor) | Ractor-based parallel tool execution and DAG-scheduled parallel networks |
| [robot_lab-rails](https://github.com/MadBomber/robot_lab-rails) | Rails Engine, generators, `RobotLab::Job` ActiveJob base with Turbo Stream broadcasting |
| [robot_lab-sandbox](https://github.com/MadBomber/robot_lab-sandbox) | OS-level confinement for skill scripts (macOS Seatbelt); off unless enabled |
| [robot_lab-to](https://github.com/MadBomber/robot_lab-to) | Autonomous overnight agent loop — iterate a robot toward an objective |
| [robot_lab-web](https://github.com/MadBomber/robot_lab-web) | Browser console — stream a robot's run over Server-Sent Events |

## Documentation

Full documentation is available at **[https://madbomber.github.io/robot_lab](https://madbomber.github.io/robot_lab)**

## License

MIT License - Copyright (c) 2025 Dewayne VanHoozer

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/MadBomber/robot_lab.
