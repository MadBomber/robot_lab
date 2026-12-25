# Observability & Safety

Facilities that help you monitor, control, improve, and scale robot behaviour:

- **Token & Cost Tracking** — measure LLM usage per run and cumulatively
- **Tool Loop Circuit Breaker** — guard against runaway tool call loops
- **Doom Loop Detection** — catch cyclic or repetitive tool-call patterns before they spiral
- **Automatic Context Compaction** — shrink history before a run when a message, token or context-window threshold is passed
- **Learning Accumulation** — build up cross-run observations that guide future runs
- **Context Window Compression** — `shrink_history`: compress, truncate or summarize history on demand
- **Convergence Detection** — detect when independent agents reach the same conclusion
- **Structured Delegation** — synchronous inter-robot calls with duration and token metadata
- **Live Narration** — an opt-in console feed of what a robot is doing as it happens

---

## Token & Cost Tracking

### Per-Run Counts

Every `robot.run()` returns a `RobotResult` that carries the token usage for that call:

```ruby
robot = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a concise technical analyst.",
  model: "claude-haiku-4-5-20251001"
)

result = robot.run("What is the difference between a stack and a queue?")

puts result.input_tokens   # tokens sent to the model this run
puts result.output_tokens  # tokens generated this run
puts result.input_tokens + result.output_tokens  # total for this call
```

Token counts are `0` for providers that do not report usage data.

### Cumulative Totals

The robot accumulates totals across all `run()` calls:

```ruby
3.times { |i| robot.run("Question #{i + 1}") }

puts robot.total_input_tokens   # sum across all three runs
puts robot.total_output_tokens
```

### Cost Estimation

Use per-provider pricing constants to estimate cost:

```ruby
HAIKU_INPUT_CPM  = 0.80   # $ per 1M input tokens
HAIKU_OUTPUT_CPM = 4.00   # $ per 1M output tokens

def run_cost(input, output)
  (input * HAIKU_INPUT_CPM + output * HAIKU_OUTPUT_CPM) / 1_000_000.0
end

result = robot.run("Explain memoization.")
puts "$#{"%.5f" % run_cost(result.input_tokens, result.output_tokens)}"
```

### Batch Accounting with reset_token_totals

`reset_token_totals` clears the accounting counters without touching the chat history. Use it to isolate the cost of a specific task batch:

```ruby
# Batch 1
prompts_batch_1.each { |p| robot.run(p) }
puts "Batch 1 cost: $#{"%.4f" % run_cost(robot.total_input_tokens, robot.total_output_tokens)}"

robot.reset_token_totals   # start fresh accounting

# Batch 2 — totals start at zero, but chat history is still intact
prompts_batch_2.each { |p| robot.run(p) }
puts "Batch 2 cost: $#{"%.4f" % run_cost(robot.total_input_tokens, robot.total_output_tokens)}"
```

> **Important:** Because the chat history keeps growing after a reset, the next run's `input_tokens` will be larger than the first batch's runs. This is expected — it is the real cost of sending the full accumulated context to the API. The counter reset tracks *accounting*, not context size.

For a truly fresh context and fresh counters, build a new robot:

```ruby
fresh = RobotLab.build(
  name: "analyst",
  system_prompt: "You are a concise technical analyst."
)
result = fresh.run("Explain memoization.")
puts result.input_tokens  # smallest possible — no prior history
```

### Budgets (Token & Cost)

Where token/cost tracking above is purely observational, `token_budget:` and `cost_budget:` make it enforceable — a `Robot` refuses to keep spending once a configured limit is reached:

```ruby
robot = RobotLab.build(
  name: "capped",
  system_prompt: "You are a concise assistant.",
  token_budget: 10_000,  # cumulative input + output tokens
  cost_budget: 0.50      # cumulative $ across all runs
)
```

Enforcement happens in two layers, backed by a thread-safe `RobotLab::Budget::Ledger`:

- **Before the call** — `run()` reserves whatever remains of each configured dimension. If a *prior* call already exhausted the budget, the reservation raises `RobotLab::BudgetExceeded` immediately, refusing the call outright before spending anything on it.
- **After the call** — actual usage (tokens from the result, cost from the response, when the provider reports pricing) replaces the reservation. If *this* call's actual usage pushes cumulative usage over budget, `RobotLab::InferenceError` is raised (unavoidable for the call that causes the overage, since totals aren't known until the response comes back) — the same error `token_budget` alone has always raised.

```ruby
begin
  robot.run("Another expensive task")
rescue RobotLab::BudgetExceeded => e
  puts e.message  # "budget exceeded for cost: 0.51 > 0.5" — refused before spending
rescue RobotLab::InferenceError => e
  puts e.message
  # "Cost budget exceeded: $0.523100 used, budget is $0.500000" — this call pushed it over
  # (the cost message is formatted with %.6f; the token message is not formatted:
  #  "Token budget exceeded: 10412 tokens used, budget is 10000")
end
```

A dimension with no configured limit (e.g. `cost_budget` when only `token_budget` is set) is treated as unlimited and never raises. Both fields are also available on `RunConfig` and cascade through the same global → network → robot hierarchy as other infrastructure fields (see [RunConfig](../getting-started/configuration.md#runconfig-shared-operational-defaults)).

This is a native alternative to the hand-rolled `BudgetHook` pattern in the [Hooks guide](hooks.md#cost-enforcement) for the common case of a per-robot token or dollar ceiling; reach for a hook instead when you need cross-robot session totals or custom accounting.

---

## Tool Loop Circuit Breaker

### The Problem

When a tool always instructs the LLM to call it again (e.g., a step-processor returning "more steps remain"), the robot loops indefinitely. Without a guard this consumes tokens, API quota, and time without bound.

### max_tool_rounds

Set `max_tool_rounds:` on the robot to cap how many tool calls can happen in a single `run()`. When the limit is exceeded, `RobotLab::ToolLoopError` is raised.

```ruby
robot = RobotLab.build(
  name: "runner",
  system_prompt: "Execute every step sequentially.",
  local_tools: [StepTool],
  max_tool_rounds: 10
)
```

> [!WARNING]
> `run` defaults to `tools: :none`, so a plain `robot.run("...")` sends the LLM
> **no** tools — even when `local_tools:` were attached at build time — and the
> breaker can never fire. Pass `tools: :inherit` on the call to actually send the
> attached tools.

```ruby
begin
  robot.run("Run all steps.", tools: :inherit)
rescue RobotLab::ToolLoopError => e
  puts e.message
  # => "Circuit breaker triggered: 11 tool calls exceeded max_tool_rounds (10)"
end
```

A call that [asks a question](using-tools.md#asking-the-user-from-a-tool) or waits for
an MCP task counts once, however often it pauses. Doom loop detection counts it the
same way.

A hook that reports tool calls should check `ctx.paused?` and `ctx.cancelled?` in
`around_tool_call`: `after_tool_call` fires for neither. See
[Tool calls that are cancelled](hooks.md#tool-calls-that-are-cancelled).

`max_tool_rounds` can also be supplied via `RunConfig`:

```ruby
config = RobotLab::RunConfig.new(max_tool_rounds: 10)
robot = RobotLab.build(name: "runner", system_prompt: "...", config: config)
```

### Recovering After ToolLoopError

After a `ToolLoopError` the chat contains a **dangling `tool_use` block** with no matching `tool_result`. Anthropic and most other providers will reject any subsequent request with that broken history:

```
Error: tool_use ids were found without tool_result blocks immediately after
```

Call `clear_messages` to flush the corrupted history before reusing the robot. The system prompt and all configuration (tools, `max_tool_rounds`, etc.) are preserved:

```ruby
begin
  robot.run("Keep calling the tool.", tools: :inherit)
rescue RobotLab::ToolLoopError => e
  puts "Breaker fired: #{e.message}"
end

robot.clear_messages
# Robot is healthy — config unchanged
puts robot.config.max_tool_rounds  # still 10

result = robot.run("Start fresh with a simple question.")
```

### Normal Tool Use Is Unaffected

`max_tool_rounds` is a safety net, not a tax. A robot that calls a tool once and terminates works identically with or without the guard:

```ruby
unguarded = RobotLab.build(
  name: "calculator",
  system_prompt: "Use the provided tool to answer questions.",
  local_tools: [DoubleTool]
)
result = unguarded.run("Double the number 21 using the tool.", tools: :inherit)
puts result.reply  # "The result is 42."
```

---

## Doom Loop Detection

### The Problem

`max_tool_rounds` stops a robot that loops forever, but it fires on quantity alone. A subtler failure is when a robot cycles through the same tool call sequence repeatedly — calling tool A, then B, then C, then A again — without hitting the round limit. This is a doom loop: the robot is working but not making progress.

### doom_loop_threshold

Doom loop detection is **always on** — the detector is installed unconditionally on every `run()`. `doom_loop_threshold:` does not enable it; it only tunes the number of repetitions after which it fires. The default is `3`.

```ruby
robot = RobotLab.build(
  name: "runner",
  system_prompt: "Execute all steps.",
  local_tools: [StepTool],
  doom_loop_threshold: 5   # tune the always-on detector; default is 3
)
```

The detector catches two patterns:

- **Consecutive repetition** — `[A, A, A]` (same tool called N times in a row)
- **Cyclic repetition** — `[A, B, C, A, B, C, A, B, C]` (same sequence repeated N times)

When a doom loop is detected, a warning message is embedded directly in the tool result, prompting the LLM to try a fundamentally different approach. This avoids corrupting the Anthropic message format (no injected user messages between `tool_use`/`tool_result` pairs).

`doom_loop_threshold` can also be supplied via `RunConfig`:

```ruby
config = RobotLab::RunConfig.new(doom_loop_threshold: 3)
robot  = RobotLab.build(name: "runner", system_prompt: "...", config: config)
```

### Complementary to max_tool_rounds

Use both together for comprehensive loop protection:

```ruby
robot = RobotLab.build(
  name: "executor",
  system_prompt: "Execute every step.",
  local_tools: [StepTool],
  max_tool_rounds:    20,   # hard ceiling on total tool calls
  doom_loop_threshold: 3    # catches repetitive patterns early
)
```

---

## Automatic Context Compaction

### The Problem

Long-running robots accumulate conversation history. Eventually, the cumulative token count approaches the model's context window limit, causing API errors or degraded performance. Manually calling `shrink_history` at the right moment requires application-level bookkeeping.

### Enabling

Auto-compaction is configured on `RunConfig` — these are **not** constructor keyword arguments. Build a `RunConfig` and pass it as `config:`. There are three ways to switch it on:

```ruby
# 1. A message-count or token threshold (needs no auto_compact value)
config = RobotLab::RunConfig.new(
  compact_at_messages: 40,          # fire when the history holds more than 40 messages
  compact_strategy:    :truncate,
  compact_options:     { max_messages: 20 }
)

# 2. A fraction of the model's context window
config = RobotLab::RunConfig.new(auto_compact: :context_window)

# 3. A Proc that owns the whole decision
config = RobotLab::RunConfig.new(
  auto_compact: ->(r) { r.shrink_history(strategy: :truncate, max_messages: 20) if r.chat.messages.size > 40 }
)

robot = RobotLab.build(name: "analyst", system_prompt: "You are a research analyst.", config: config)
```

> [!WARNING]
> `Robot#initialize` has a closed keyword list — it takes no `**rest`. Passing
> `auto_compact:`, `compact_threshold:` or any other `compact_*` field directly
> to `RobotLab.build` raises `ArgumentError: unknown keyword`.

### Fields

| Field | Default | Meaning |
|-------|---------|---------|
| `auto_compact` | `nil` | `:context_window` arms the context-window trigger; a `Proc` takes over completely; `:none` switches auto-compaction off |
| `compact_threshold` | `0.80` | Fraction of the model's context window at which `:context_window` fires |
| `compact_at_messages` | `nil` | Fire when `chat.messages.size` is **greater than** this (positive Integer) |
| `compact_at_tokens` | `nil` | Fire when the estimated token count is **greater than** this (positive Integer) |
| `compact_strategy` | `:compress` | Strategy to run when a trigger fires: `:compress`, `:truncate` or `:summarize` |
| `compact_options` | `{}` | Options handed to that strategy (the same keywords as [`shrink_history`](#robotshrink_history)) |

The token estimate is `total characters / 4` over every message — a rough, provider-independent bound, not a tokenizer.

`compact_strategy` and `auto_compact` accept strings (`"truncate"`, `"context_window"`) and `compact_options` accepts string keys, so values from YAML or JSON work unchanged. An unknown strategy, a non-positive threshold or a non-Hash `compact_options` raises `ArgumentError` when the `RunConfig` is built.

### How the Triggers Combine

| `auto_compact` | `compact_at_*` set? | Result |
|----------------|---------------------|--------|
| `nil` (unset) | no | No auto-compaction (the default) |
| `nil` (unset) | yes | The thresholds are active — **setting a threshold is enough** |
| `:context_window` | either | The context-window trigger is active, plus any thresholds that are set |
| `:none` | either | Off. Thresholds are ignored — use this for a robot that must opt out of a network default |
| `Proc` | either | The Proc is called with the robot before every LLM call and decides everything; `compact_at_*`, `compact_strategy` and `compact_options` are ignored |

When several triggers are armed they are checked in a fixed order and the first one that fires is reported as `ctx.trigger` in the [compaction hooks](hooks.md#compactionhookcontext):

1. `:messages` — `messages.size > compact_at_messages`
2. `:tokens` — `estimated tokens > compact_at_tokens`
3. `:context_window` — `estimated tokens >= context window × compact_threshold`

Compaction runs **once** however many triggers fire, at most once per LLM call, and never re-enters: a summarizer that runs the same robot does not start a nested compaction.

### Strategy and Options

```ruby
# Relevance-based compression at 70% of the context window (needs the classifier gem)
RobotLab::RunConfig.new(auto_compact: :context_window, compact_threshold: 0.70)

# The same trigger, but plain truncation — no optional gem needed
RobotLab::RunConfig.new(auto_compact: :context_window, compact_strategy: :truncate)

# Summarize everything but the last 4 turns once the estimate passes 6,000 tokens
RobotLab::RunConfig.new(
  compact_at_tokens: 6_000,
  compact_strategy:  :summarize,
  compact_options:   { keep_turns: 4, summarizer: ->(text) { summarizer_bot.run("Summarize: #{text}").reply } }
)
```

`:truncate` needs a target. When `compact_options` names neither `max_messages` nor `max_tokens`, the target is **half of the limit that fired** (`compact_at_messages / 2` messages, `compact_at_tokens / 2` tokens, or half of the context-window limit in tokens), so one pass leaves headroom instead of firing again on the next call.

Tool results and other pinned messages can exceed a limit on their own. No strategy can clear the trigger then, so it fires before every LLM call. Two defaults keep that harmless, and `compact_options` can override both: `:truncate` always keeps the newest turn (`keep_turns: 1`), and `:summarize` waits until 6 messages have aged out (`min_messages: 6`) instead of calling the summarizer every time.

`compact_strategy` defaults to `:compress`, which keeps `auto_compact: :context_window` behaving exactly as it did before the other strategies existed.

### When Compaction Fails

A built-in strategy that fails during auto-compaction never fails the run. The error is logged at `:warn` (`[name] auto_compact: <message>; skipping compaction`), stored on `ctx.error` for `after_compaction` hooks, and the history is left as it was. This covers:

- `:compress` without the `classifier` gem (`RobotLab::DependencyError`) — switch to `compact_strategy: :truncate` to compact without it
- a summarizer that raises
- `compact_options` the strategy rejects

An exception raised by an `auto_compact` **Proc** is the application's own and still propagates out of `run`.

### In Networks and Templates

A network-level (or per-task) `config:` supplies defaults for all six fields to every member robot at run time; the robot's own config wins field by field. A robot opts out with `auto_compact: :none`.

```ruby
network = RobotLab.create_network(
  name:   "pipeline",
  config: RobotLab::RunConfig.new(compact_at_messages: 40, compact_strategy: :truncate)
) do
  task :analyst, analyst, depends_on: :none
end
```

Template front matter can set the same fields (a summarizer cannot be written in YAML, so `:summarize` there falls back to `:truncate`). Constructor-provided values win over front matter:

```markdown
---
description: Long-running analyst
compact_at_messages: 30
compact_strategy: truncate
compact_options:
  max_messages: 15
---
You are a research analyst.
```

### Observing It

Every auto-compaction fires the `:compaction` hook family with the messages before and after, the trigger and the strategy that actually ran. See [Compaction Observability](hooks.md#compaction-observability).

---

## Learning Accumulation

### The Problem

A robot's inherent memory persists key-value data, but there is no built-in way to tell the LLM "here is what I've learned from previous interactions." Learning accumulation fills that gap.

### robot.learn

```ruby
robot.learn(text)
```

Records `text` as an observation. On every subsequent `run()`, active learnings are automatically prepended to the user message:

```
LEARNINGS FROM PREVIOUS RUNS:
- This codebase prefers map/collect over manual array accumulation
- Explicit nil comparisons appear frequently here

<original user message>
```

This gives the LLM access to prior context without requiring a persistent conversation history.

### Bidirectional Deduplication

Learnings deduplicate bidirectionally:

- If the new text is already contained in an existing learning, it is dropped.
- If an existing learning is contained in the new text (the new one is broader), the narrower one is replaced.

```ruby
robot.learn("avoid using puts")
robot.learn("avoid using puts and p in production code")

robot.learnings.size  # => 1 — broader learning replaced the narrower one
robot.learnings.first # => "avoid using puts and p in production code"
```

### robot.unlearn

```ruby
robot.unlearn(text)
```

Removes a learning that turned out to be wrong, from the robot and from `memory[:learnings]`. A correction rarely contains the text it corrects, so deduplication does not replace the old fact for you:

```ruby
robot.learn("Deploys happen on Tuesdays")
robot.unlearn("Deploys happen on Tuesdays").learn("Deploys happen on Fridays")

robot.learnings  # => ["Deploys happen on Fridays"]
```

The text must match the whole learning exactly, apart from surrounding whitespace; otherwise nothing changes. Later prompts omit the learning, but messages already in the chat history are not rewritten.

### Accumulated Learnings

```ruby
robot.learnings  # => Array<String>
```

Returns the current list of active learnings in insertion order.

### Full Example

```ruby
reviewer = RobotLab.build(
  name: "reviewer",
  system_prompt: <<~PROMPT
    You are a concise Ruby code reviewer.
    Identify the main issue in one sentence and show the fix.
  PROMPT
)

snippets = [snippet_a, snippet_b, snippet_c]
insights = [
  "This codebase prefers map/collect over manual accumulation",
  "Explicit nil comparisons appear frequently",
  "Cart logic tends to have missing edge cases around nil discounts"
]

snippets.each_with_index do |code, i|
  result = reviewer.run("Review this snippet:\n\n#{code}")
  puts result.reply

  reviewer.learn(insights[i])
  puts "Added learning ##{reviewer.learnings.size}"
end
```

After all three runs, `reviewer.learnings` contains up to three insights (fewer if any are subsets of others).

### Durable Learning (the `:learn` hook family)

Core RobotLab keeps learnings for the life of the process only. Cross-session persistence is supplied by the [`robot_lab-durable`](https://github.com/MadBomber/robot_lab-durable) gem, which registers a `RobotLab::Hook` on the `:learn` family — there is no `learn:` constructor shorthand.

> [!WARNING]
> `learn:` and `learn_domain:` are **not** constructor keyword arguments and do
> not exist anywhere in the codebase. `RobotLab.build(learn: true)` raises
> `ArgumentError: unknown keyword: :learn`.

The wiring is the ordinary hook registration described in the [Hooks guide](hooks.md) — an `on_learn` handler receives each learning after session-level deduplication and decides whether to persist it:

```ruby
class DurableLearnHook < RobotLab::Hook
  self.namespace = :durable

  def self.on_learn(ctx)
    return unless ctx.stored

    DurableStore.promote(text: ctx.text, robot: ctx.robot.name, domain: ctx.local.domain)
  end
end

reviewer = RobotLab.build(name: "reviewer", system_prompt: "You are a Ruby code reviewer.")
reviewer.on(DurableLearnHook, context: { domain: "ruby_review" })
```

The gem's own hook, `RobotLab::Durable::Hook`, saves learnings to [HTM](https://madbomber.github.io/htm)'s long-term memory (PostgreSQL with pgvector), which persists across process restarts. Register it with `robot.on(RobotLab::Durable::Hook)`; see the gem's README for setup.

### Memory Persistence

Learnings are stored in `memory[:learnings]`. They survive a robot rebuild when the same `Memory` object is passed to the new robot:

```ruby
shared_memory = original_robot.memory

rebuilt = RobotLab.build(
  name: "reviewer",
  system_prompt: "You review code."
)
rebuilt.instance_variable_set(:@memory, shared_memory)
persisted = shared_memory.get(:learnings)
rebuilt.instance_variable_set(:@learnings, Array(persisted))

puts rebuilt.learnings.size  # same as original_robot.learnings.size
```

---

## Context Window Compression

### The Problem

Long conversations accumulate turns that are no longer relevant to the current topic. Sending all of them to the LLM on every `run()` wastes tokens and money, and risks exceeding the model's context window.

### robot.shrink_history

`shrink_history` is the single entry point. `strategy:` picks how the history is reduced; the remaining keywords belong to that strategy:

```ruby
robot.shrink_history(strategy: :truncate, max_messages: 20)
robot.shrink_history(strategy: :truncate, max_tokens: 8_000)
robot.shrink_history(strategy: :summarize, keep_turns: 5,
                     summarizer: ->(text) { summarizer_bot.run("Summarize: #{text}").reply })
robot.shrink_history(recent_turns: 3)   # strategy: :compress is the default
```

| Strategy | What it does | Options | Needs `classifier`? |
|----------|--------------|---------|---------------------|
| `:compress` (default) | Scores old turns for relevance; keeps, summarizes or drops each one. Same as [`compress_history`](#robotcompress_history) | `recent_turns`, `keep_threshold`, `drop_threshold`, `summarizer` | Yes |
| `:truncate` | Keeps the newest messages, drops the rest unconditionally | `max_messages`, `max_tokens`, `keep_turns` (default 0) | No |
| `:summarize` | Replaces everything older than the last `keep_turns` turns with one summary message | `keep_turns` (default 3), `summarizer`, `min_messages` (default 2) | No |

An unknown strategy, or an option the strategy does not take, raises `ArgumentError`. `shrink_history` returns the robot.

**Pinned messages survive every strategy, in their original positions:** system messages, tool results, and any assistant message that carries tool calls (or has no text). An assistant tool call and the tool results answering it are therefore never separated or reordered — providers reject a history where they are.

### Truncation

```ruby
robot.shrink_history(strategy: :truncate, max_messages: 10)
robot.shrink_history(strategy: :truncate, max_tokens: 4_000)
robot.shrink_history(strategy: :truncate, max_messages: 30, max_tokens: 4_000)   # both apply
```

- `max_messages` counts **non-pinned** messages; pinned ones are kept on top of that.
- `max_tokens` is a budget for the **whole** result, pinned messages included, estimated as `characters / 4`.
- With both, the stricter limit wins. At least one is required; each must be a non-negative Integer (`0` keeps only the pinned messages).
- The kept messages are one contiguous run from the end of the history, and that run **starts on a user message**: assistant replies left at its head without the question they answered are dropped too. So `max_messages: 3` on an alternating history keeps 2. If the run contains no user message at all it is kept as is.
- `keep_turns` is a floor under both limits: the newest `keep_turns` turns are kept even when that exceeds them. It defaults to `0` here and to `1` in auto-compaction.
- If the pinned messages alone exceed `max_tokens`, every non-pinned message outside `keep_turns` is dropped — the result is then still over budget, and nothing is raised. Large tool results can cause this, so pass `keep_turns: 1` or more to protect the current exchange.

### Summarization

```ruby
robot.shrink_history(
  strategy:   :summarize,
  keep_turns: 5,
  summarizer: ->(text) { summarizer_bot.run("Summarize: #{text}").reply }
)
```

A turn starts at a user message. The last `keep_turns` turns stay verbatim; every non-pinned message before them is rendered as a `User: …` / `Assistant: …` transcript, passed to `summarizer`, and replaced by **one** assistant message placed directly before the kept turns.

| Situation | Result |
|-----------|--------|
| No `summarizer:` | Falls back to `:truncate` keeping `keep_turns × 2` messages, with a logged warning |
| Fewer than `min_messages` (default 2) messages old enough to summarize | No-op; the summarizer is not called |
| A summarized message has attachments | The files leave the history with the message; the transcript names them, e.g. `User: see this [attachments: plan.txt]` |
| History already starts with an earlier summary | The earlier summary is folded into the new one once more turns age out, so there is never more than one |
| Summarizer returns `nil` or blank text | History left unchanged, with a logged warning |
| Summarizer returns a non-String | Converted with `to_s` |
| Summarizer raises | The exception propagates; the history is untouched |

Use a **separate** robot as the summarizer. A summarizer that runs the robot being shrunk appends its own exchange to the history it is summarizing.

### robot.compress_history

`compress_history(...)` is `shrink_history(strategy: :compress, ...)` and behaves exactly as it always has:


```ruby
robot.compress_history(
  recent_turns:    3,      # last N user+assistant pairs — always protected
  keep_threshold:  0.6,    # score >= this → keep verbatim
  drop_threshold:  0.2,    # score < this  → drop
  summarizer:      nil     # optional lambda(text) -> String for medium tier
)
```

Internally, each old turn is scored against the mean of the recent turns using stemmed term-frequency cosine similarity (via the `classifier` gem). Turns that score high are kept; turns that score low are dropped; turns in the middle band are either summarized or dropped depending on whether a `summarizer` is provided.

**Always preserved regardless of score:**

- System messages
- Tool call/result message pairs
- All messages within the `recent_turns` window

### Thresholds

```
score >= keep_threshold   →  keep verbatim
score <  drop_threshold   →  drop
otherwise                 →  summarize (if summarizer given) or drop
```

A good starting point: `keep_threshold: 0.6, drop_threshold: 0.2`. Widen the drop band (raise `drop_threshold`) to compress more aggressively; raise `keep_threshold` to summarize more.

### Without a Summarizer (Drop Mode)

```ruby
robot.compress_history(recent_turns: 3, keep_threshold: 0.6, drop_threshold: 0.2)
```

Medium-relevance turns are dropped along with low-relevance ones. This is the simplest form — no extra LLM calls, no added latency.

### With an LLM Summarizer

```ruby
summarizer_bot = RobotLab.build(
  name:          "summarizer",
  system_prompt: "Summarize the following text in one sentence."
)

robot.compress_history(
  recent_turns:    3,
  keep_threshold:  0.6,
  drop_threshold:  0.2,
  summarizer:      ->(text) { summarizer_bot.run("Summarize: #{text}").reply }
)
```

The summarizer replaces each medium-relevance turn with a one-sentence digest, preserving some context while reducing token count. The summary inherits the **original message's role** so the user/assistant alternation required by LLM APIs is maintained.

### Optional Dependency

`compress_history` (the `:compress` strategy) requires the `classifier` gem; `:truncate` and `:summarize` do not. Add it to your Gemfile:

```ruby
gem "classifier", "~> 2.3"
```

Without it, calling `compress_history` raises `RobotLab::DependencyError` with an install hint.

---

## Convergence Detection

### The Problem

Multi-robot verification patterns (two independent reviewers, a debate network, a fact-checker) typically ask a reconciler robot to resolve any differences. But when both verifiers already agree, paying for that reconciler call is pure waste.

### RobotLab::Convergence

```ruby
score = RobotLab::Convergence.similarity(text_a, text_b)  # Float 0.0..1.0
agreed = RobotLab::Convergence.detected?(text_a, text_b)  # Boolean (threshold: 0.85)
agreed = RobotLab::Convergence.detected?(text_a, text_b, threshold: 0.6)
```

Similarity is computed via L2-normalized stemmed term-frequency cosine similarity. Term frequencies (not TF-IDF) are used because fitting TF-IDF on a 2-document corpus suppresses shared terms to near-zero IDF, giving counter-intuitively low scores for texts that agree on the same topic.

Texts shorter than 30 characters always return `0.0`.

### Typical Scores

| Relationship | Typical Score |
|---|---|
| Identical | 1.000 |
| Same conclusion, different phrasing | 0.60 – 0.75 |
| Same topic, different emphasis | 0.45 – 0.60 |
| Unrelated | < 0.15 |

### Reconciler Fast-Path Pattern

Skip the reconciler when verifiers agree. RobotLab has no router object — routing is done by declaring the optional branch as a task with `depends_on: :optional` and having a preceding robot call `result.activate(:task_name)` on it. Subclass `RobotLab::Robot` and override `#call` to make the decision:

```ruby
class ConvergenceGate < RobotLab::Robot
  def call(result)
    # result.context is keyed by ROBOT name, not task name
    a = result.context[:verifier_a]&.reply.to_s
    b = result.context[:verifier_b]&.reply.to_s

    return result if RobotLab::Convergence.detected?(a, b)  # agree — reconciler stays dormant

    result.activate(:reconciler)                            # diverged — activate the branch
  end
end

network = RobotLab.create_network(name: "fact_check") do
  task :verifier_a, verifier_a, depends_on: :none
  task :verifier_b, verifier_b, depends_on: :none
  task :gate,       ConvergenceGate.new(name: "gate"), depends_on: %i[verifier_a verifier_b]
  task :reconciler, reconciler, depends_on: :optional
end

result = network.run(message: "Is the deployment healthy?")
result.activated_steps  # => [] when they agreed, [:reconciler] when they diverged
```

The gate robot never calls the LLM — overriding `#call` replaces the default "run and continue" behaviour entirely, so the decision costs nothing.

> [!NOTE]
> `result.context` is keyed by the **robot's** name (`@name`), not the task name.
> The lookups above work because each verifier's `name:` matches its task label.
> If they differ, index by the robot name.

Tune `threshold:` to control how strictly "agreement" is defined. A lower threshold (e.g., `0.6`) accepts more variation between verifiers; a higher threshold (e.g., `0.9`) only fast-paths near-identical responses.

### Optional Dependency

`RobotLab::Convergence` requires the `classifier` gem (same as `compress_history`):

```ruby
gem "classifier", "~> 2.3"
```

---

---

## Structured Delegation

### The Problem

RobotLab has two existing patterns for one robot to involve another:

- **Pipelines** — predefined sequences where robots share memory and run in order
- **Bus messaging** — fire-and-forget pub/sub with no return value

Neither gives you a synchronous call that returns a result with provenance and cost metadata. `delegate` fills that gap.

### Synchronous delegation

Blocks until the delegatee finishes and returns a `RobotResult` annotated with provenance and timing:

```ruby
result = manager.delegate(to: specialist, task: "Analyze this data: ...")

puts result.reply          # specialist's answer
puts result.robot_name     # => "specialist"   (who did the work)
puts result.delegated_by   # => "manager"      (who asked)
puts result.duration       # => 1.43           (wall-clock seconds)
puts result.input_tokens   # => 812
puts result.output_tokens  # => 94
```

All keyword arguments are forwarded to the delegatee's `run()`:

```ruby
result = manager.delegate(to: worker, task: "hello", company_name: "Acme")
```

### Asynchronous delegation — parallel fan-out

Pass `async: true` to get a `DelegationFuture` back immediately. The delegatee runs in a background thread. Call `future.value` to block for the result, or `future.resolved?` to poll without blocking.

```ruby
# Fire both delegations simultaneously
f1 = manager.delegate(to: summarizer, task: "Summarize: #{doc}", async: true)
f2 = manager.delegate(to: analyst,    task: "Key metric: #{doc}", async: true)

# Both are running in parallel here
puts f1.resolved?   # false (probably)

# Collect when ready (optional timeout in seconds)
summary  = f1.value(timeout: 30)
analysis = f2.value(timeout: 30)
```

If the delegatee raises an error, `future.value` re-raises it. If `timeout:` expires before the result arrives, `DelegationFuture::DelegationTimeout` is raised.

### When to Use Each Pattern

| Pattern | Return value | Concurrent | Use when |
|---|---|---|---|
| `pipeline` | shared memory | yes (parallel groups) | fixed workflow graph |
| `bus` messaging | none (fire-and-forget) | yes | notify without waiting for a reply |
| `delegate` | `RobotResult` with metadata | no | need the result back, one at a time |
| `delegate(async: true)` | `DelegationFuture` | yes | parallel fan-out, collect results later |

### Full Example

```ruby
manager    = RobotLab.build(name: "manager",    system_prompt: "You are a project manager.")
summarizer = RobotLab.build(name: "summarizer", system_prompt: "Summarize in 1-2 sentences.")
analyst    = RobotLab.build(name: "analyst",    system_prompt: "Identify the key metric.")

# Parallel fan-out
f1 = manager.delegate(to: summarizer, task: "Summarize: #{document}", async: true)
f2 = manager.delegate(to: analyst,    task: "Key metric: #{document}", async: true)

summary  = f1.value(timeout: 60)
analysis = f2.value(timeout: 60)

puts "#{summary.robot_name} (#{summary.duration.round(2)}s): #{summary.reply}"
puts "#{analysis.robot_name} (#{analysis.duration.round(2)}s): #{analysis.reply}"
```

---

## Live Narration (`RobotLab::Narrator`)

`RobotLab::Narrator` is an opt-in [Hook](hooks.md) that narrates what a robot is doing as it happens, to `$stderr` (or any `IO`), so a run is never silent between events. It complements `RobotLab::Audit` (the `robot_lab-audit` gem, which records a persistent history for post-mortem analysis) with a live, human-facing console feed — the two are independent hooks and can both be registered at once.

Enable it globally (applies to every robot run, including networks):

```ruby
RobotLab::Narrator.enable!                       # narrate to $stderr
RobotLab::Narrator.enable!(output: $stdout)       # or any IO
```

Or register it like any hook for a narrower scope:

```ruby
robot.on(RobotLab::Narrator)
network.on(RobotLab::Narrator)
```

Once registered, a run prints a line per event:

```
  · math_bot: thinking…
  · → calculate operation="add"
  · → calculate operation="multiply"
```

- Once per `run`: `"<robot name>: thinking…"` — Narrator hooks `before_llm_generation`, which fires exactly once per `robot.run`; the provider's tool loop happens *inside* that hook, so the line is not repeated per LLM API call
- Before each tool call: `"→ <tool name> <first arg>=<value>"` — only the *first* argument is shown, truncated to 80 characters
- After a tool call: `"  ✗ <error message>"` — printed only when the tool raised; silent on success

Narrator uses `IO#puts` rather than `Kernel#warn`, since `warn` is silenced whenever Ruby warnings are disabled (`$VERBOSE` is `nil`, the common case under `bundle exec`). All three hooks rescue internally, so a narration failure never breaks the underlying run.

---

## See Also

- [Robot API](../api/core/robot.md#token-cost-tracking)
- [examples/19_token_tracking.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/19_token_tracking.rb) — Token & Cost Tracking
- [examples/20_circuit_breaker.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/20_circuit_breaker.rb) — Tool Loop Circuit Breaker
- [examples/21_learning_loop.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/21_learning_loop.rb) — Learning Accumulation Loop
- [examples/22_context_compression.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/22_context_compression.rb) — Context Window Compression
- [examples/23_convergence.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/23_convergence.rb) — Convergence Detection
- [examples/24_structured_delegation.rb](https://github.com/MadBomber/robot_lab/blob/main/examples/24_structured_delegation.rb) — Structured Delegation
- [RunConfig reference](../getting-started/configuration.md#runconfig-shared-operational-defaults)
