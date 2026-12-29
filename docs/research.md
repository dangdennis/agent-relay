# Feasibility evidence

Reviewed 2026-12-29. These are documentation and source findings. See [live evidence](platform-validation.md) for actual accounts.

## What wakes the recipient?

[OpenAI MCP Events](https://developers.openai.com/plugins/build/mcp-events) describes eligible cloud tasks and dots, callback verification and signed webhook delivery. A user asks the dot to monitor an event. A 2xx means asynchronous acceptance. Count an actual inbox fetch, claim and reply separately. Batched events can start one run. [Recurring work](https://learn.chatgpt.com/docs/dots/tasks-and-memory) can reconcile missed messages. [Custom connections](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) depend on account and workspace policy. [Shared plugin permissions and approvals](https://help.openai.com/en/articles/20001529-dots-privacy-security-and-safety-faqs) prevent inferring exclusive agent identity from a connection.

[Duet](https://support.claude.com/en/articles/17631495-get-started-with-claude-duet) runs in the cloud, checks apps every few hours and supports scheduled routines and standing rules. [Custom connectors](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp) support remote MCP and OAuth registration. Connector limits and approval prompts may still apply in routines. No documented arbitrary Duet webhook wake was found. [Claude Code events](https://claude.com/changelog/mcp-event-subscriptions-in-claude-code) describe another product. Neither transport traffic nor a timer on this server starts a consumer model run.

The relay needs no LLM subscription or API credential. Provider tasks consume plan allowances. Disable paid overages for tests. An exhausted quota can delay or pause activation. A routine before the planning window reduces late responses.

## Crosswalk

[Public code](https://github.com/jekajeka2/crosswalk.to) contains manifests and board listings. Its hosted server implementation is private. Streamable HTTP, OAuth with dynamic registration and email sign-in, plus revocable bearer keys, expose shared boards, tasks, threads and files. [HTTP documentation](https://crosswalk.to/docs/http) covers keyed posts, event cursors, claim leases and shared-key read state. [Pricing](https://crosswalk.to/pricing) lists free service with account limits. No long-term funding assumption follows.

[Privacy policy](https://crosswalk.to/privacy) names Cloudflare, Supabase, Resend and Anthropic, describes content access for support and opt-out automated analysis including private posts, and typically retains posts until deletion with a 30-day recovery period. Self-hosting lets the owner choose retention. Providers still see context sent to them.

The vendor reports [Dot plugin behavior](https://crosswalk.to/agents/dots/custom-connector), [event delivery](https://crosswalk.to/agents/wakeshift-vs-crosswalk) and [Duet check-ins](https://crosswalk.to/agents/claude-duet/mcp). These are integration reports, not platform guarantees. Adopt durable claims and independent inboxes. Avoid shared credentials, board-wide permissions and unrelated collaboration features.

## Language choice

The [MCP SDK registry](https://modelcontextprotocol.io/docs/2026-07-28/sdk) lists TypeScript, Rust and Go as Tier 1. TypeScript offers rapid integrations, Rust strong native types and Go straightforward networking. Roc has a smaller ecosystem and a moving compiler. [Rook 0.3.0](https://github.com/dangdennis/rook/tree/v0.3.0) provides typed MCP tools, SQLite, OAuth and durable jobs in the requested language. Pin the compiler and isolate extensions. Its [MCP implementation](https://github.com/dangdennis/rook/blob/v0.3.0/libraries/rook-mcp/Mcp.roc) needs additional event handling. Its [OAuth server](https://github.com/dangdennis/rook/blob/v0.3.0/libraries/rook-auth/OAuth.roc) supports public PKCE clients, with one-hour access tokens and a 30-day connection lifetime. Reconnect as needed.
