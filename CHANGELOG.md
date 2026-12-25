# Changelog

## 0.2.3

- Added: `config :aaasp_ex, :http_client, MyApp.Outbound` sends the requests of `read_url`, `http_request` and remote MCP servers through your own module (`AaaspEx.Http`), for example to refuse private addresses. A check inside the Finch pool's `:tcp_module` is not enough: from 1.12 mint connects to a typed-in IP address without calling it

## 0.2.2 (2026-12-24)

- Fixed: `JidoDirect.stream_execute/5` returns `{:error, reason}` when the provider refuses the stream or it breaks off midway. It returned `{:ok, text, usage}` with empty or partial text

## 0.2.0 (2026-07-12)

- `AaaspEx.Mcp.Client` — MCP (Model Context Protocol) client: JSON-RPC 2.0, init handshake, tool discovery/invocation
- `AaaspEx.Mcp.Transport.Stdio` / `AaaspEx.Mcp.Transport.Sse` — pluggable transports for local-process and remote MCP servers
- `AaaspEx.Mcp.ServerPool` — connects a list of MCP server specs and resolves their tools for use in an executor loop
- `AaaspEx.Mcp.ToolBridge` — converts MCP tool definitions into the `ReqLLM`/`Jido.Action` tool map shape
- Relicensed from FSL to the **Rising Sun License v1.0** (see `LICENSE`) — free for personal/research use, commercial deployments integrate with the Nous network
- Fixed: `mix.exs` package `licenses:` now uses the SPDX-compliant `LicenseRef-Rising-Sun-1.0` identifier instead of the unrecognized bare string
- Removed leftover `mix new` scaffold test (`AaaspEx.hello/0`)

## 0.1.0 (2026-03-11)

Initial release.

- `AaaspEx.Executor` behaviour + dispatcher with configurable backends
- `AaaspEx.Executor.JidoDirect` — single-turn LLM execution via ReqLLM
- `AaaspEx.Executor.JidoReAct` — ReAct (Reason + Act) tool-calling loop
- `AaaspEx.Tools.Registry` — extensible tool name → `Jido.Action` mapping
- `AaaspEx.Tools.Actions.{SearchWeb,ReadUrl,HttpRequest}` — built-in tools
- `AaaspEx.RunContext` + `AaaspEx.AgentDef` — lightweight, Ecto-free structs
