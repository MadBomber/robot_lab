# 36 — Robot Teams: 18 Organizing Patterns

Adding robots doesn't make a system smarter by default. A second robot helps
when it has a specific job: bringing new evidence, taking routine work off an
expensive model, or checking the finished result. It costs a handoff, and
handoffs lose context.

Each script here shows one way to organize a robot team, taken from the
Turing Post survey *18 ways to organize an agent team*. Each one names the
research it comes from, builds the pattern from robot_lab pieces, and prints
who did what and what it cost.

| # | Script | Pattern | Source | robot_lab pieces |
|---|---|---|---|---|
| 1 | `01_dynamic_org_chart.rb` | Change the org chart halfway through the task | Agent Management Science | async `Robot#delegate` fan-out, external judge, retry loop |
| 2 | `02_dependency_hierarchy.rb` | Build the hierarchy around the dependencies | ORCH | `Network` with parallel `depends_on: :none` scouts, `FanIn` planner |
| 3 | `03_partial_autonomy.rb` | Give workers some autonomy, not all of it | Degrees of Freedom | per-assignment autonomy as data, `Robot#delegate` |
| 4 | `04_task_claiming.rb` | Let workers claim tasks without a dispatcher | Agensh | shared `Memory` backlog, atomic claims, handoffs |
| 5 | `05_specialist_team.rb` | Keep a small specialist team | The Mythical Man-Month | architect → engineer → tester, need-to-know context |
| 6 | `06_small_model_routine.rb` | Give routine work to a smaller model | Delegent | **`RobotLab::Delegate`**, read-only worker tools, split bills |
| 7 | `07_partial_routing.rb` | Decide what to hand off from past runs | Partial Routing | trace table, cheap classifier, per-category routing |
| 8 | `08_adaptive_plan.rb` | Let the plan change as results come in | HTN-Orchestrate | replanning loop, concurrent `delegate(async: true)`, kept evidence |
| 9 | `09_credit_useful_reports.rb` | Train the lead and workers together | LEAD-RL | per-worker usefulness credit vs shared credit (no training) |
| 10 | `10_read_only_delegates.rb` | Test delegation without retraining first | Training-Free Delegation | A/B: lead alone vs lead + read-only `Delegate` helpers |
| 11 | `11_lost_in_delegation.rb` | Let the lead search when the handoff loses context | Lost in Delegation | `Delegate` with `forward_request:` off/on vs direct search |
| 12 | `12_split_information.rb` | Pass around facts no one agent has | Recursive Collective Intelligence | split clues, independent vote vs shared facts |
| 13 | `13_adaptive_messaging.rb` | Choose who gets each message as the work changes | ACTS | per-round routing, an independent check robot |
| 14 | `14_topology_menu.rb` | Pick a communication pattern from a small menu | Codebook Agent | four topologies, accuracy − λ·cost scoring |
| 15 | `15_difficulty_gate.rb` | Save the full team for hard problems | DATS | difficulty classifier, single robot vs network |
| 16 | `16_integration_checker.rb` | Make one robot check the whole result | Aligning AI Teams | parallel builders, `FanIn` lead with written requirements |
| 17 | `17_team_reuse.rb` | Reuse teams that have worked well together | EvoTeam | team spec as JSON, rebuilt on a new topic |
| 18 | `18_coevolving_research.rb` | Improve the plan and the researchers together | MELD | coordinator + scientist with evolving notes, fixed executor |

Pattern 9 involves no training. It computes the credit signal that LEAD-RL
trains on, so you can see how it differs from shared team credit. Pattern 7's
"past runs" table is illustrative data written into the script, not measured
results.

## Running

LM Studio must be running with the models named in `../common.rb`
(`qwen4-35b-a3b-mlx` for leads, `openai/gpt-oss-20b` for workers).

```bash
bundle exec ruby examples/36_robot_teams/06_small_model_routine.rb
LLM_PROFILE=small bundle exec ruby examples/36_robot_teams/15_difficulty_gate.rb
bundle exec ruby examples/36_robot_teams/run_all.rb     # all eighteen, in order
```

`LLM_PROFILE=small` moves robots built with a bare `llm_opts` onto the small
model. Robots pinned with `llm_opts(:large)` (most leads and judges) stay on
the large model, because the patterns depend on the size difference. Expect
a few minutes per script on local hardware. Pattern 16's lead is the slowest.

## Files

- `team_common.rb`: shared helpers. `team_banner`, `say`, `Tally` (per-robot
  token and time table), `timed_run`, `parse_json` (tolerates `<think>` blocks
  and code fences), `FanIn` (a network step that sees *every* upstream reply,
  not just the last one), and the read-only `ListFixtures` / `ReadFixture`
  tools.
- `fixtures/`: a small Ruby config loader with a precedence bug, its failing
  test and the CI log. The inspection patterns (6, 8, 10) investigate it.
- `output/`: files written by the scripts (pattern 17's saved team spec).
  Ignored by git.

## How to tell whether a team is helping

Run the same task three ways: one robot, several independent robots on a
comparable budget, and the proposed team. Compare the quality of the finished
work, the total tokens and the elapsed time. If the team wins only by
spending more, you've measured what the extra budget buys, not what
collaboration buys. Patterns 10, 12 and 15 make that comparison on a small
scale. The `Tally` table at the end of each script is there so you can do the
same with your own team.

## The Delegate tool

Patterns 6, 10 and 11 use `RobotLab::Delegate`, the built-in tool that lets a
lead robot's LLM decide when to hand a sub-task to a worker:

```ruby
delegate = RobotLab::Delegate.new(workers: [scout], max_calls: 4)
lead     = RobotLab.build(name: "lead", local_tools: [delegate], ...)
lead.run("Why does the test fail?", tools: :inherit)

delegate.records               # who was asked what, tokens, duration, errors
delegate.worker_input_tokens   # the workers' bill, separate from the lead's
```

By default it forwards the lead's original request to the worker word for
word, which guards against the context loss that pattern 11 demonstrates.
See [Using Tools → Delegate](../../docs/guides/using-tools.md#delegate).
