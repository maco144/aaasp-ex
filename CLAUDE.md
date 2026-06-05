# aaasp-ex — Claude Code Guide

## Project

Open-source Elixir agent execution engine. Provides the executor dispatch layer
and tool-calling runtime (Jido + ReqLLM) used to run agents. Library-only — no
web server, database, or deployment lives here.

## Quick Commands

```bash
mix deps.get          # Install dependencies
mix test              # Run tests
mix compile           # Compile
mix format            # Format code
```

## Layout

- `lib/aaasp_ex/executor.ex` — `dispatch/4` and `stream_dispatch/5` entry points
- `lib/aaasp_ex/executor/` — built-in backends (`JidoDirect`, `JidoReAct`)
- `lib/aaasp_ex/tools/` — tool actions and registry
- `lib/aaasp_ex/mcp/` — MCP client + transports (stdio, SSE)
- `test/` — ExUnit tests

## Extending

- **Custom backend:** implement a module with `execute/4` (and optionally
  `stream_execute/5`) and register it via `config :aaasp_ex, :executors`.
- **Custom tool:** register via `config :aaasp_ex, :tools`.

See `README.md` for the public API and usage examples.
