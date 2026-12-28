# Changelog

## Unreleased

- **Changed:** licensed under the Apache License 2.0 (see `LICENSE`). The package `licenses:` in `mix.exs` is `Apache-2.0`
- **Changed:** `JidoDirect` and `JidoReAct` no longer send a model call again after it timed out, as the provider may still work on the first call and charge for it. The run returns the timeout as its error. A call whose connection closed or was refused is still sent again, up to 3 times. A stream is not sent again after any error, as before

## 0.4.0 (2026-12-27)

- **Changed:** needs Elixir 1.17 or later, as `format_status/1` does
- `read_url`, `http_request`, `ServerPool` and crash reports of the SSE transport log a URL as scheme, host and port only. The path is left out too, as some APIs put keys in it
- `ServerPool` logs a stdio MCP server by its command, without its arguments
- Fixed: `ServerPool` leaves out a spec without its command or URL and logs only the missing key (`{:missing_key, :command}` or `{:missing_key, :url}`). Before, a `KeyError` put the whole spec, headers, env and arguments included, into the log and the crash report
- Fixed: with `JidoReAct`, the `deepseek` and `together` providers without a `model` use the default model of the README (`deepseek-chat`, `meta-llama/Meta-Llama-3.1-8B-Instruct-Turbo`), as `JidoDirect` does. Before, they asked for `gpt-4o-mini`. Both executors build the model through `AaaspEx.Executor.model_spec/1` and `default_model/1`
- The built-in tools no longer declare a default for `to_tool/1`, which never applied: `to_tool/0` is the one of `Jido.Action`
- `ServerPool.connect_and_resolve/2` is specced as always returning `{:ok, tools, cleanup}`, as it does
- **Changed:** when `JidoReAct` reaches `max_iterations` or an LLM call fails, it returns `{:error, reason, usage}` with the token usage of the calls made so far, instead of `{:error, reason}`. `usage` is `nil` when no call returned usage. A caller that matches `{:error, reason}` needs a clause for the three-element tuple too
- **Changed:** an HTTP answer longer than 4 MB is refused with `AaaspEx.Http.BodyTooLargeError`, for `read_url`, `http_request` and remote MCP servers. Set `config :aaasp_ex, :max_body_bytes` for another limit
- Fixed: a stdio MCP server that keeps running after its stdin closes, or a child process of it, is stopped with SIGTERM and then SIGKILL. This needs a `kill` command on the host
- Fixed: when the program of a stdio MCP server cannot start, its arguments and environment variables stay out of the log
- **Changed:** when an MCP server answers a POST with an HTTP error, the SSE transport returns `{:error, {:http_error, status}}`, without the body, and logs only the status. The error page can repeat what was sent, and it was logged by the SSE transport, `ServerPool` and `ToolBridge`

## 0.3.0 (2026-12-27)

- **Changed:** a stdio MCP server starts with only the environment variables its spec lists in `env`. Nothing is inherited from the host process any more, not even `PATH` or `HOME`: list what the server needs, such as `env: [{"PATH", "/usr/bin:/bin"}]`
- Crash reports of the SSE transport leave out header values and the query string of the URL. `read_url`, `http_request` and `ServerPool` log URLs without query string, fragment and user info
- Fixed: the MCP servers of a run are stopped when the process of the run exits without calling the cleanup function, for example when it is killed. `AaaspEx.Mcp.Client.start_link/1` takes `:owner`, a pid whose exit stops the client, and `ServerPool.connect_and_resolve/2` takes `:owner` too (default: the caller)
- Fixed: `JidoReAct` disconnects its MCP servers also when the run raises or exits

## 0.2.6

- Fixed: an MCP server that cannot be reached no longer ends the run. A server that answers with an HTTP error, a command that does not exist, or a server that dies or is too slow while connecting is logged and left out, and the tools of the other servers still work. Before, the process of the run went down with it
- `AaaspEx.Mcp.Client` stops with the reason when its transport cannot start or `initialize` cannot be sent, and a request the transport cannot deliver returns `{:error, reason}` at once instead of waiting for the timeout. A server that is left out is stopped, not left running
- `AaaspEx.Mcp.Client.list_tools/2` and `call_tool/4` wait for the server's answer to `initialize`. When the server refuses `initialize`, they return `{:error, {:initialize_failed, error}}`; before, that was only logged and the calls went out anyway. `ServerPool` no longer sleeps 100 ms per server before listing its tools

## 0.2.5

- Fixed: a `JidoReAct` agent with `search_web`, `read_url`, `http_request` or a tool of an MCP server failed before the first model call, because the tools were not built the way `req_llm` takes them. `AaaspEx.Mcp.ToolBridge.to_tools/3` now returns `ReqLLM.Tool` structs, no longer maps with `:parameters_schema` and `:function`
- Fixed: a tool call that goes wrong no longer ends the run. Arguments that do not fit, an error page that is not UTF-8, and an MCP server that is gone or too slow come back to the model as an error
- An MCP tool whose name `req_llm` refuses, for example with a dot in it, is left out with a warning

## 0.2.4

- Needs `req_llm` 1.33 and `jido` 2.4, which bring `req` 0.7 (closes CVE-2026-49755 and CVE-2026-49756)
- `JidoDirect.stream_execute/5` still returns `{:error, reason}` for a refused or broken stream: `req_llm` now raises there. So does an error that the provider sends inside a stream, which was dropped before
- A 429 or 5xx from the provider still comes back at once. `req_llm` now waits for the provider's `Retry-After`, however long, so its retries on HTTP errors are off
- Answers of remote MCP servers sent as server-sent events are read with `server_sent_events` 1.1, whose `parse/1` is gone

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
