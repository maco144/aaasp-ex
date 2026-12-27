# aaasp-ex

Open-source Elixir agent execution engine. Provides the executor and tool-calling layer that powers [AAASP](https://aaasp.ai) — a multi-tenant Agent-as-a-Service platform.

Built on [Jido](https://github.com/agentjido/jido) and [ReqLLM](https://hex.pm/packages/req_llm). Licensed under the [Rising Sun License v1.0](./LICENSE).

---

## What's included

| Module | Description |
|--------|-------------|
| `AaaspEx.Executor` | Behaviour + dispatcher for execution backends |
| `AaaspEx.Executor.JidoDirect` | Single-turn LLM call via ReqLLM |
| `AaaspEx.Executor.JidoReAct` | ReAct (Reason + Act) tool-calling loop |
| `AaaspEx.Tools.Registry` | Maps tool name strings to `Jido.Action` modules |
| `AaaspEx.Tools.Actions.SearchWeb` | Web search tool (pluggable provider) |
| `AaaspEx.Tools.Actions.ReadUrl` | Fetch and extract text from a URL |
| `AaaspEx.Tools.Actions.HttpRequest` | Generic HTTP GET/POST tool |
| `AaaspEx.RunContext` | Lightweight run descriptor (no Ecto dependency) |
| `AaaspEx.AgentDef` | Agent configuration struct |
| `AaaspEx.Mcp.Client` | MCP client — connects to an external MCP tool server over stdio or SSE |
| `AaaspEx.Mcp.ServerPool` | Connects a list of MCP servers and resolves their tools for an executor loop |
| `AaaspEx.Mcp.ToolBridge` | Converts MCP tool definitions into `ReqLLM.Tool` structs |

---

## Installation

```elixir
# mix.exs
def deps do
  [
    {:aaasp_ex, github: "maco144/aaasp-ex", tag: "v0.3.0"}
  ]
end
```

Configure the Finch pool used by built-in HTTP tools:

```elixir
# config/config.exs
config :aaasp_ex, :finch_pool, MyApp.Finch
```

Make sure a Finch process with that name is started in your supervision tree. If you skip this config, the tools default to `AaaspEx.Finch` and you'll need to start that yourself.

`read_url`, `http_request` and remote MCP servers connect to any address, also a private one. If the people who write your prompts or agents should not reach your own network, send these requests through a module that checks the address (see `AaaspEx.Http`):

```elixir
config :aaasp_ex, :http_client, MyApp.Outbound
```

An answer longer than 4 MB is refused. To change the limit:

```elixir
config :aaasp_ex, :max_body_bytes, 1_000_000
```

---

## Usage

### Single-turn execution

```elixir
ctx = %AaaspEx.RunContext{
  id:        "run-123",
  prompt:    "Summarise the Jido README",
  tenant_id: "tenant-abc"
}

agent_def = %AaaspEx.AgentDef{
  executor:      "jido_direct",
  system_prompt: "You are a helpful assistant.",
  model_config:  %{"provider" => "anthropic", "model" => "claude-haiku-4-5-20251001"},
  tools:         []
}

{:ok, result, usage} = AaaspEx.Executor.dispatch(ctx, agent_def, api_key)
```

### ReAct tool-calling loop

```elixir
agent_def = %AaaspEx.AgentDef{
  executor:     "jido_react",
  model_config: %{"provider" => "anthropic", "max_iterations" => 5},
  tools:        ["search_web", "read_url"]
}

{:ok, result, usage} = AaaspEx.Executor.dispatch(ctx, agent_def, api_key)
```

### Streaming

```elixir
AaaspEx.Executor.stream_dispatch(ctx, agent_def, api_key, fn chunk ->
  IO.write(chunk)
end)
```

### Using external MCP tool servers

Set `agent_def.mcp_servers` and the `"jido_react"` executor connects to each server,
discovers its tools, and merges them with your registry tools automatically —
connection and cleanup are handled per-run, no extra wiring required.

```elixir
agent_def = %AaaspEx.AgentDef{
  executor:     "jido_react",
  model_config: %{"provider" => "anthropic"},
  tools:        ["search_web"],
  mcp_servers: [
    %{command: "npx", args: ["-y", "get-physics-done"], env: [{"PATH", "/usr/local/bin:/usr/bin:/bin"}], prefix: "physics_"},
    %{transport: "sse", url: "https://mcp.example.com/mcp", prefix: "remote_"}
  ]
}

{:ok, result, usage} = AaaspEx.Executor.dispatch(ctx, agent_def, api_key)
```

Each server spec takes an optional `transport` (`"stdio"` — the default — or `"sse"`),
the transport-specific connection info (`command`/`args`/`env` for stdio, `url`/`headers`
for SSE), and an optional `prefix` to namespace tool names when connecting to multiple
servers.

A stdio server starts with only the variables listed in its `env`: nothing is
inherited from the environment of the host process, not even `PATH` or `HOME`.
Pass whatever the server needs, e.g. `env: [{"PATH", "/usr/bin:/bin"}]`.

For custom executors that want the same behavior, call
`AaaspEx.Mcp.ServerPool.connect_and_resolve/2` directly — it returns
`{:ok, tools, cleanup_fn}` for a list of server specs.

---

## Custom backends

Implement the `AaaspEx.Executor` behaviour and register via config:

```elixir
config :aaasp_ex, :executors, %{
  "my_executor" => MyApp.Executors.Custom
}
```

Your module receives `(ctx, agent_def, api_key, opts)` and returns
`{:ok, result, usage} | {:error, reason}`, or `{:error, reason, usage}` when
the run fails after it used tokens.

---

## Custom tools

Implement a `Jido.Action` and register via config:

```elixir
config :aaasp_ex, :tools, %{
  "my_tool" => MyApp.Tools.MyTool
}
```

Tools must expose a `to_tool/1` function returning a `ReqLLM.Tool` struct
with a callback for use in the ReAct loop.

---

## Model providers

ReqLLM supports multiple providers out of the box. Set `provider` in `model_config`:

| Provider | Example model |
|----------|---------------|
| `"anthropic"` | `"claude-haiku-4-5-20251001"` |
| `"openai"` | `"gpt-4o-mini"` |
| `"groq"` | `"llama-3.1-8b-instant"` |
| `"deepseek"` | `"deepseek-chat"` |
| `"together"` | `"meta-llama/Meta-Llama-3.1-8B-Instruct-Turbo"` |

---

## License

[Rising Sun License v1.0](./LICENSE)

Free for personal use. Commercial deployments must integrate with the Nous network. Enterprise licenses available at [aaasp.ai](https://aaasp.ai).
