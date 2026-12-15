# OMP Mistral provider: how it is implemented, and how to port it

Baseline: **OMP 19.1.1** (`@oh-my-pi/pi-ai@19.1.1`,
`@oh-my-pi/pi-catalog@19.1.1`). Live checks were run on 2026-11-26 against
`https://api.mistral.ai` and `https://console.mistral.ai`.

This is about OMP's built-in `mistral` provider. It is not a plugin and not a
sub2api feature. The implementation has two independent layers:

1. **Credential layer** — `MISTRAL_API_KEY`, or the Mistral Vibe browser
   sign-in hook that mints an API key.
2. **Wire layer** — a normal OpenAI-compatible Chat Completions provider at
   `https://api.mistral.ai/v1`.

Vibe is only a way to obtain the key. After the key exists, Mistral is an
ordinary `openai-completions` provider.

---

## 0. The five facts to copy

| Item | Value |
|---|---|
| Provider id | `mistral` |
| API kind | `openai-completions` |
| Base URL | `https://api.mistral.ai/v1` |
| Environment variable | `MISTRAL_API_KEY` |
| Default catalog model | `devstral-medium-latest` |

The provider registration lives in `pi-catalog`, the OAuth hook in `pi-ai`,
and the request/response normalization in `pi-ai`'s OpenAI-completions
provider.

---

## 1. Using it on a friend's OMP install

### 1.1 Version

```bash
omp --version        # must be >= 19.1.1 for this exact behavior
```

If older, upgrade first. Older OMP may not have the Mistral catalog entry or
the Vibe login hook.

### 1.2 Credential path A: a normal API key

```bash
export MISTRAL_API_KEY="..."
```

Put it in the shell profile, or use OMP's credential store. OMP's provider
entry declares `MISTRAL_API_KEY` as its environment variable, so no
`models.yml` entry is needed.

Verify:

```bash
omp models mistral
omp token mistral          # prints the key; do not paste it into chat
```

### 1.3 Credential path B: Mistral Vibe browser sign-in

```bash
omp login mistral
```

Observed behavior on 19.1.1:

```text
Open this URL in your browser:
https://console.mistral.ai/codestral/cli/authenticate?process_id=...&complete_token=...
Sign in with your Mistral account and approve Mistral Vibe access, then return here.

Waiting for Mistral sign-in to complete...
```

Approve in the browser. OMP polls every 3 seconds, exchanges the result for an
API key, and stores it as a plain API-key credential. The status line reports
subscription billing because the auth rule sets `login-subscription #true`.

The minted key is a regular Mistral API key billed against the plan's Vibe
Code quota. It is the same credential type as a manually pasted key.

### 1.4 End-to-end check

```bash
omp --model mistral/deepseek-v4-1-flash-1017:max --no-tools -p "Reply with exactly: ok"
```

Expected output: `ok`.

The `:max` suffix is OMP's reasoning-effort selector. It is valid because the
model's thinking ladder contains `max`.

### 1.5 Set OMP's model roles

`~/.omp/agent/config.yml`:

```yaml
modelRoles:
  default: mistral/deepseek-v4-1-flash-1017:max
  plan: mistral/deepseek-v4-1-flash-1017:max
  smol: mistral/deepseek-v4-1-flash-1017:max
  slow: mistral/deepseek-v4-1-flash-1017:max
  vision: mistral/deepseek-v4-1-flash-1017:max
  task: mistral/deepseek-v4-1-flash-1017:max
```

Only `default` and `task` are required for a minimal setup. `plan`, `slow`,
`vision`, and `smol` are useful if you want every auxiliary call to stay on the
same provider.

### 1.6 Refresh the model catalog

OMP caches discovered models in `~/.omp/agent/models.db`. After changing keys
or adding a gateway:

```bash
omp models refresh
omp models mistral
```

On this install, `omp models mistral` returns 57 chat models. That number is
not contractual; it changes as Mistral adds aliases and SKUs.

### 1.7 Move credentials to another machine

```bash
# source machine
omp auth export > /tmp/omp-creds.json

# target machine
omp auth import /tmp/omp-creds.json
```

`omp auth export` includes every stored credential, not just Mistral. Prefer
`MISTRAL_API_KEY` or `omp login mistral` on the target if you do not want to
copy the whole vault.

### 1.8 Optional `models.yml` override, and why you usually should not

OMP already ships the provider and its compat flags. A normal install needs no
`models.yml` entry for `mistral`. Do **not** add a second `mistral` provider
entry just to set the base URL; it can shadow the built-in auth behavior.

Use `models.yml` only when:

- your fork/older OMP lacks the provider, or
- you are pointing at a **different** OpenAI-compatible gateway and need a new
  provider id.

Example for a gateway under a distinct id:

```yaml
providers:
  mistral-gw:
    baseUrl: https://api.mistral.ai/v1
    api: openai-completions
    apiKey: MISTRAL_API_KEY
    discovery:
      type: openai-models-list
```

Some Mistral compat flags are catalog-only and cannot be expressed in
`models.yml` (notably `mistralReasoningContentParts` and
`supportsPromptCacheKey`). If you need those, use the built-in `mistral`
provider or patch the catalog rule; do not expect a `modelOverrides.compat`
block to reproduce them.

---

## 2. How OMP implements it

### 2.1 Provider registration

`pi-catalog/src/compat/rules/providers/mistral.kdl`:

```kdl
provider "mistral" {
    default-model "devstral-medium-latest"
    env "MISTRAL_API_KEY"

    seed api="openai-completions" base-url="https://api.mistral.ai/v1" bundle="always" {
        model "mistral-large-4" name="Mistral Large 4" { ... }
        model "mistral-large-4-0" name="Mistral Large 4" { ... }
    }

    supports-prompt-cache-key #true
    requires-reasoning-content-for-tool-calls #false
    requires-reasoning-content-for-all-assistant-turns #false
    mistral-reasoning-content-parts #true

    models "mistral-large-4" "mistral-large-4-*" {
        thinking-efforts "low" "medium" "high"
    }
    class "unknown" {
        thinking-efforts "minimal" "low" "medium" "high" "xhigh"
    }
}
```

Meaning:

- `api="openai-completions"` — OMP's Chat Completions adapter, not the
  Responses or Anthropic adapter.
- `base-url` — every request goes to `https://api.mistral.ai/v1`.
- `bundle="always"` — the two seed rows are always available, even before
  discovery.
- `supports-prompt-cache-key` — OMP may send a top-level `prompt_cache_key` for
  cache affinity.
- `mistral-reasoning-content-parts` — assistant thinking is replayed as typed
  `content` parts, not a top-level `reasoning_content` string.
- `requires-reasoning-content-* #false` — Mistral accepts tool calls without
  replaying a reasoning field.

### 2.2 Auth registration

`pi-catalog/src/compat/rules/auth/mistral.kdl`:

```kdl
auth "mistral" {
    name "Mistral"
    env "MISTRAL_API_KEY"
    login "custom" hook="mistral-vibe-sign-in"
    login-subscription #true
}
```

`pi-ai/src/registry/hooks/custom.ts` maps the hook name to
`loginMistralVibeSignIn`. The hook returns a string, so `/login` stores it as a
plain API-key credential, not an OAuth token with a refresh token.

`login-subscription #true` tells OMP's billing/status display to treat the
credential as subscription-backed rather than pay-as-you-go API pricing.

### 2.3 Discovery

`pi-catalog/src/provider-models/openai-compat.ts` has a dedicated
`mistralModelManagerOptions` and `mapMistralModel`.

Behavior:

- Fetch `GET {baseUrl}/models`.
- Drop rows where `capabilities.completion_chat !== true`. This is important:
  Mistral's `/v1/models` also lists embedding, OCR, moderation,
  transcription, TTS, and FIM-only SKUs.
- `max_context_length` becomes the context window.
- `capabilities.vision === true` adds image input; it never removes image
  input from a bundled reference.
- `capabilities.reasoning` may add reasoning; it never removes it from a
  bundled reference.
- Mistral lists each alias as its own row. The canonical id is in `name`, and
  the other ids are in `aliases`. An alias row reuses the bundled row of the
  model it points at, preserving reasoning, vision, limits, and pricing.
  `mistral-vibe-cli-latest` is a row named `mistral-medium-latest`;
  `mistral-vibe-cli-fast` is a row named `mistral-small-latest`.
- A row with no `capabilities` object (a custom compatible gateway) is kept.
- The provider is also registered in the models.dev descriptor table as
  `openAiCompletionsDescriptor("mistral", "mistral", "https://api.mistral.ai/v1")`.

The two bundled seed rows are only `mistral-large-4` and `mistral-large-4-0`.
Everything else comes from discovery plus the models.dev catalog.

### 2.4 The `deepseek-v4-1-flash-1017` model entry

OMP's `~/.omp/agent/models.db` entry for this model is the exact compat
contract used by the provider:

```json
{
  "id": "deepseek-v4-1-flash-1017",
  "name": "DeepSeek V4.1 Flash 1017",
  "api": "openai-completions",
  "provider": "mistral",
  "baseUrl": "https://api.mistral.ai/v1",
  "contextWindow": 1048576,
  "maxTokens": 128000,
  "input": ["text", "image"],
  "reasoning": true,
  "thinking": { "mode": "effort", "efforts": ["low", "high", "max"] },
  "tokenizer": "deepseek-v3",
  "identity": { "class": "deepseek", "family": "flash", "revision": "4.1.0" },
  "cost": { "input": 0.3, "output": 1.2, "cacheRead": 0.007, "cacheWrite": 0 }
}
```

The flags that matter:

| Compat flag | Value | What OMP does |
|---|---|---|
| `supportsStore` | `false` | never sends `store` |
| `supportsDeveloperRole` | `false` | uses `system`, not `developer` |
| `supportsMultipleSystemMessages` | `true` | may keep multiple system messages |
| `supportsReasoningEffort` | `true` | sends `reasoning_effort` |
| `supportsReasoningParams` | `true` | enables the reasoning policy |
| `supportsSamplingParams` | `true` | sends temperature/top_p when configured |
| `supportsPenaltyAndStopParams` | `true` | sends penalty/stop fields |
| `supportsUsageInStreaming` | `true` | expects usage in the final SSE chunk |
| `maxTokensField` | `max_tokens` | sends `max_tokens` |
| `requiresToolResultName` | `true` | adds `name` to `role:"tool"` messages |
| `requiresAssistantAfterToolResult` | `true` | inserts an assistant bridge before a user message directly after a tool result |
| `requiresThinkingAsText` | `true` | fallback: demotes thinking to text if typed parts are not used |
| `requiresMistralToolIds` | `true` | normalizes tool-call IDs to exactly 9 alphanumerics |
| `thinkingFormat` | `openai` | uses `reasoning_effort` wire format |
| `reasoningContentField` | `reasoning_content` | fallback field name |
| `mistralReasoningContentParts` | `true` | replays/reads thinking as typed content parts |
| `requiresReasoningContentForToolCalls` | `false` | no reasoning replay required for tool calls |
| `requiresReasoningContentForAllAssistantTurns` | `false` | no reasoning replay required every turn |
| `allowsSyntheticReasoningContentForToolCalls` | `false` | does not synthesize a fake reasoning field |
| `replayReasoningContent` | `false` | does not mirror `reasoning_content` |
| `includeEncryptedReasoning` | `true` | keeps encrypted reasoning metadata |
| `supportsPromptCacheKey` | `true` | may send top-level `prompt_cache_key` |
| `disableReasoningOnToolChoice` | `true` | disables reasoning on forced tool choice |
| `supportsToolChoice` | `true` | sends `tool_choice` |
| `supportsForcedToolChoice` | `true` | allows forced tool choice |
| `supportsNamedToolChoice` | `true` | allows named tool choice |
| `supportsStrictMode` | `false` | never sends `strict` function schemas |
| `toolStrictMode` | `mixed` | mixed tool strictness policy |
| `wireModelIdMode` | `raw` | sends the model id unchanged |
| `streamMarkupHealingPattern` | `dsml` | heals DeepSeek DSML markup leaks in streams |
| `reasoningDeltasMayBeCumulative` | `false` | treats reasoning deltas as incremental |
| `emptyLengthFinishIsContextError` | `false` | does not classify empty-length finish as context overflow |
| `usesOpenAIToolCallIdLimit` | `false` | does not apply the 40-char OpenAI ID limit |
| `dropThinkingWhenReasoningEffort` | `false` | keeps thinking alongside effort |
| `clampOutputToModelMax` | `false` | does not clamp output to a lower model max |
| `stripImageInput` | `false` | keeps image input |
| `retryWithoutStrictOnGrammarError` | `false` | no strict-schema retry path |

### 2.5 Request construction

For this model, OMP sends a Chat Completions body shaped like:

```json
{
  "model": "deepseek-v4-1-flash-1017",
  "messages": [...],
  "tools": [...],
  "tool_choice": "auto",
  "reasoning_effort": "high",
  "max_tokens": 8192,
  "stream": true,
  "prompt_cache_key": "..."
}
```

Details:

- `reasoning_effort` comes from the model's thinking ladder. For this model,
  OMP's catalog lists `low`, `high`, `max`; the live API also accepts `none`
  and `xhigh`. `medium` and `minimal` return HTTP 400.
- Thinking is replayed as ordered content parts:

  ```json
  {
    "role": "assistant",
    "content": [
      { "type": "thinking", "thinking": [{ "type": "text", "text": "..." }] },
      { "type": "text", "text": "visible answer" }
    ]
  }
  ```

- Tool-call IDs are normalized with
  `id.replace(/[^a-zA-Z0-9]/g, "")`, padded with `ABCDEFGHI` or truncated to
  9 characters. The same normalization is applied to the assistant
  `tool_calls[].id` and the matching `role:"tool"` `tool_call_id`.
- A `role:"tool"` message gets a `name` field.
- If a user message directly follows a tool result, OMP inserts:

  ```json
  { "role": "assistant", "content": "I have processed the tool results." }
  ```

- If a duplicate tool ID appears, OMP appends a short `dup...` suffix before
  the 9-character normalization.
- `prompt_cache_key` is sent when the session has a stable cache key.

### 2.6 Response normalization

Non-streaming:

- `message.content` is `string | Part[] | null`.
- For this reasoning model, it is usually a parts array:

  ```json
  [
    { "type": "thinking", "thinking": [{ "type": "text", "text": "..." }], "closed": true },
    { "type": "text", "text": "visible answer" }
  ]
  ```

- `type:"text"` becomes visible text.
- `type:"thinking"` becomes reasoning; concatenate `thinking[*].text`.
- `content:null` is valid for pure tool-call turns.

Streaming:

- Text chunks carry `delta.content` as a **string**.
- Thinking chunks carry `delta.content` as an **array** of the same typed
  parts.
- The parser must handle `string | Part[] | null` on every chunk.
- Tool calls stream as standard OpenAI deltas: first chunk has `id`,
  `type`, `function.name`; later chunks append `function.arguments` by
  `index`.
- `data: [DONE]` terminates the stream.
- Usage is in the final chunk when present.
- Some final chunks include a `response_error` object with
  `content_validation` / `tool_calls_validation`. It is diagnostic, not a
  transport failure.

### 2.7 Error normalization

Mistral does not use one error envelope:

```json
{"object":"error","message":"...","type":"invalid_request_invalid_args","param":null,"code":"3051","raw_status_code":400}
```

```json
{"detail":"Invalid API Key"}
```

OMP maps `401` to invalid credentials, `429` to rate limit, `5xx` to
retryable upstream failure, and other `4xx` to request errors. For a port,
preserve `message` for the user and treat `code` as diagnostic.

---

## 3. The Vibe sign-in implementation

Source: `pi-ai/src/registry/oauth/mistral-vibe.ts`. It mirrors the Mistral Vibe
Code CLI (`mistralai/mistral-vibe`, `vibe/setup/auth/`).

### 3.1 Flow

```mermaid
sequenceDiagram
    participant OMP
    participant Console as console.mistral.ai
    participant Browser as User browser
    participant API as api.mistral.ai

    OMP->>OMP: verifier = 96 random bytes<br/>base64url; challenge = SHA256(verifier)
    OMP->>Console: POST /api/vibe/sign-in<br/>{code_challenge, code_challenge_method:S256}
    Console-->>OMP: {process_id, sign_in_url, poll_url, expires_at}
    OMP->>Browser: show sign_in_url
    Browser->>Console: user signs in + approves Vibe
    loop every 3 s until terminal
        OMP->>Console: GET poll_url
        Console-->>OMP: {status: pending}
    end
    Console-->>OMP: {status: completed, exchange_token}
    OMP->>Console: POST /api/vibe/sign-in/{process_id}/exchange<br/>{exchange_token, code_verifier}
    Console-->>OMP: {api_key}
    OMP->>API: Authorization: Bearer api_key
```

### 3.2 PKCE

OMP's `generatePKCE()` uses 96 random bytes:

```ts
const verifierBytes = new Uint8Array(96);
crypto.getRandomValues(verifierBytes);
const verifier = Buffer.from(verifierBytes).toString("base64url");
const challenge = base64url(SHA256(verifier));
```

That yields a 128-character verifier and a 43-character challenge. PKCE allows
43–128 characters, so a 32-byte verifier also works; use 96 bytes if you want
byte-for-byte parity with OMP.

### 3.3 Start

```http
POST https://console.mistral.ai/api/vibe/sign-in
Content-Type: application/json

{
  "code_challenge": "<base64url(SHA256(verifier))>",
  "code_challenge_method": "S256"
}
```

`200`:

```json
{
  "process_id": "935276e2-5845-405f-a5e4-2534712f6454",
  "sign_in_url": "https://console.mistral.ai/codestral/cli/authenticate?process_id=...&complete_token=...",
  "poll_url": "https://console.mistral.ai/api/vibe/sign-in/poll/<opaque>",
  "expires_at": "2026-11-26T08:39:51.436660+00:00"
}
```

OMP validates the returned URLs with `consoleUrl()`:

- origin must be exactly `https://console.mistral.ai`
- `sign_in_url` has no path restriction
- `poll_url` must be at `/api` or below, segment-aware (`/api-x` is rejected)

Keep the verifier in memory; never put it in the browser URL.

### 3.4 Poll

```http
GET <poll_url>
```

`200`:

```json
{"status":"pending"}
```

```json
{"status":"completed","exchange_token":"..."}
```

```json
{"status":"error","message":"..."}
```

OMP's poll loop:

- `3 s` interval.
- `410` → expired: `Mistral sign-in expired; run /login again`.
- `429` → `slow_down`. Honor `Retry-After`/`Retry-After-Ms`, capped at 30 s.
  If no retry hint, increase the interval by 5 s.
- Network errors, non-2xx, and malformed bodies count as `pending` until
  **3 consecutive failures**, then fail with
  `Mistral sign-in status unavailable: ...`.
- `completed` without `exchange_token` is a validation error.
- `expired` → timeout error.
- `denied` → device-auth error.
- `error` → polling error using the upstream `message`.
- Unknown status → validation error.

### 3.5 Exchange

```http
POST https://console.mistral.ai/api/vibe/sign-in/<process_id>/exchange
Content-Type: application/json

{
  "exchange_token": "...",
  "code_verifier": "<original verifier>"
}
```

`200`:

```json
{"api_key":"..."}
```

`403` with `{"error_code":9004}` means the selected workspace may not mint
API keys for Vibe. OMP reports an entitlement error and tells the user to sign
in again and pick another workspace.

The exchange result is returned as a string to `/login`, which stores it as a
plain API-key credential. There is no refresh token.

### 3.6 Portable login script

This is a standalone stdlib Python implementation of the same flow. It prints
the URL, polls, and prints the key. Tested through start + poll on 2026-11-26.

```python
#!/usr/bin/env python3
"""Mint a Mistral API key through Mistral Vibe browser sign-in (PKCE)."""

import base64
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ORIGIN = "https://console.mistral.ai"
API = ORIGIN + "/api"
POLL_INTERVAL = 3
MAX_POLL_FAILURES = 3
MAX_RETRY_AFTER = 30


def request_json(url, payload=None, timeout=30):
    data = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/json"}
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            return resp.status, dict(resp.headers), (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as exc:
        raw = exc.read()
        try:
            body = json.loads(raw) if raw else {}
        except ValueError:
            body = {"raw": raw.decode("utf-8", "replace")}
        return exc.code, dict(exc.headers), body


def same_origin(url):
    parsed = urllib.parse.urlparse(url)
    return (
        parsed.scheme == "https"
        and parsed.netloc == "console.mistral.ai"
        and parsed.username is None
    )


def main():
    verifier = base64.urlsafe_b64encode(os.urandom(96)).rstrip(b"=").decode()
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .rstrip(b"=")
        .decode()
    )

    status, _, started = request_json(
        API + "/vibe/sign-in",
        {"code_challenge": challenge, "code_challenge_method": "S256"},
    )
    if status != 200:
        sys.exit(f"start failed: HTTP {status} {started}")

    process_id = started["process_id"]
    sign_in_url = started["sign_in_url"]
    poll_url = started["poll_url"]
    if not same_origin(sign_in_url) or not same_origin(poll_url):
        sys.exit("refusing unexpected sign-in or poll URL")

    print("Open this URL and approve Mistral Vibe access:\n" + sign_in_url, flush=True)

    failures = 0
    deadline = time.time() + 15 * 60
    while time.time() < deadline:
        status, headers, body = request_json(poll_url)
        if status == 410:
            sys.exit("sign-in expired; run again")
        if status == 429:
            failures = 0
            try:
                delay = float(headers.get("Retry-After", "3"))
            except ValueError:
                delay = 3.0
            time.sleep(min(max(POLL_INTERVAL, delay), MAX_RETRY_AFTER))
            continue

        if status != 200 or not isinstance(body, dict):
            failures += 1
            if failures < MAX_POLL_FAILURES:
                time.sleep(POLL_INTERVAL)
                continue
            sys.exit(f"poll failed: HTTP {status} {body}")

        failures = 0
        state = body.get("status")
        if state == "pending":
            time.sleep(POLL_INTERVAL)
            continue
        if state == "completed":
            exchange_token = body.get("exchange_token")
            if not exchange_token:
                sys.exit("completed without exchange_token")
            status, _, exchanged = request_json(
                API
                + "/vibe/sign-in/"
                + urllib.parse.quote(process_id, safe="")
                + "/exchange",
                {"exchange_token": exchange_token, "code_verifier": verifier},
            )
            if status != 200 or not exchanged.get("api_key"):
                sys.exit(f"exchange failed: HTTP {status} {exchanged}")
            print(exchanged["api_key"])
            return
        if state in ("expired", "denied", "error"):
            sys.exit(f"sign-in {state}: {body.get('message', '')}")
        sys.exit(f"unknown sign-in state: {state!r}")

    sys.exit("timed out")


if __name__ == "__main__":
    main()
```

---

## 4. Porting the provider to another harness

### 4.1 Minimal provider manifest

```yaml
provider:
  id: mistral
  name: Mistral AI
  base_url: https://api.mistral.ai/v1
  auth: bearer
  protocol: openai-chat-completions
  discovery: openai-models-list

credential:
  env: MISTRAL_API_KEY
  login: mistral-vibe-pkce
  login_subscription: true

models:
  deepseek-v4-1-flash-1017:
    context_window: 1048576
    max_output_tokens: 128000
    input: [text, image]
    reasoning:
      mode: effort
      efforts: [none, low, high, xhigh, max]
      default: high
    compat:
      max_tokens_field: max_tokens
      tool_result_name: true
      assistant_after_tool_result: true
      tool_call_id: mistral-9-alnum
      content_parts: thinking_text
      streaming_content: string_or_parts
      reasoning_field: reasoning_effort
      prompt_cache_key: true
      strict_tools: false
```

### 4.2 OpenAI Python SDK

```python
import os
from openai import OpenAI

client = OpenAI(
    api_key=os.environ["MISTRAL_API_KEY"],
    base_url="https://api.mistral.ai/v1",
)

response = client.chat.completions.create(
    model="deepseek-v4-1-flash-1017",
    messages=[{"role": "user", "content": "Say ok"}],
    max_tokens=64,
    extra_body={"reasoning_effort": "low"},
)

message = response.choices[0].message
content = message.content
if isinstance(content, list):
    text = "".join(
        part.get("text", "")
        for part in content
        if part.get("type") == "text"
    )
    thinking = "".join(
        inner.get("text", "")
        for part in content
        if part.get("type") == "thinking"
        for inner in part.get("thinking", [])
    )
else:
    text, thinking = content or "", ""

print(text)
```

### 4.3 LiteLLM

```yaml
model_list:
  - model_name: deepseek-v4.1-flash
    litellm_params:
      model: openai/deepseek-v4-1-flash-1017
      api_base: https://api.mistral.ai/v1
      api_key: os.environ/MISTRAL_API_KEY
```

Use `openai/` to force the generic OpenAI-compatible adapter. Do not use
`mistral/deepseek-v4-1-flash-1017` unless your LiteLLM version knows this
third-party model and its pricing.

### 4.4 Required normalization rules

1. **Content**: handle `string | Part[] | null`.
2. **Thinking**: `{type:"thinking", thinking:[{type:"text",text}]}`.
3. **Streaming**: `delta.content` is a string for text, an array for thinking.
4. **Tools**: normalize IDs to 9 alphanumerics; include `name` on tool
   results; insert the assistant bridge after tool results.
5. **Reasoning**: send `reasoning_effort`; do not send
   `thinking:{type:"enabled"}`.
6. **Errors**: handle both `{"object":"error",...}` and
   `{"detail":"..."}`.
7. **Retries**: retry `429`/`5xx`; do not retry `400`/`401`/`403`/`404`.
8. **Images**: only send `image_url` parts to models with
   `capabilities.vision:true`.
9. **Cache**: send a stable top-level `prompt_cache_key` if you want cache
   affinity.

---

## 5. Acceptance tests

```bash
export MISTRAL_API_KEY="..."

# 1. Discovery
curl -sS https://api.mistral.ai/v1/models \
  -H "Authorization: Bearer $MISTRAL_API_KEY" | jq '.data[].id' | grep deepseek

# 2. OMP end-to-end
omp --model mistral/deepseek-v4-1-flash-1017:max --no-tools -p "Reply with exactly: ok"

# 3. Reasoning level validation
curl -sS -o /dev/null -w '%{http_code}\n' \
  https://api.mistral.ai/v1/chat/completions \
  -H "Authorization: Bearer $MISTRAL_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"deepseek-v4-1-flash-1017","messages":[{"role":"user","content":"hi"}],"max_tokens":8,"reasoning_effort":"medium"}'

# 4. Stream shape
curl -sS -N https://api.mistral.ai/v1/chat/completions \
  -H "Authorization: Bearer $MISTRAL_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"deepseek-v4-1-flash-1017","messages":[{"role":"user","content":"Say ok"}],"max_tokens":32,"reasoning_effort":"low","stream":true}'
```

Expected:

| Test | Expected |
|---|---|
| `/v1/models` | `200`; includes `deepseek-v4-1-flash-1017` |
| OMP end-to-end | `ok` |
| `reasoning_effort=medium` | `400`; supported list includes `none, low, high, xhigh, max` |
| stream | `200`; SSE; final `data: [DONE]`; usage in last chunk |
| `omp login mistral` | prints a `console.mistral.ai` URL and waits |
| `omp models mistral` | lists the Mistral chat roster |
| `omp token mistral` | prints the stored key |

---

## 6. Gotchas

1. **OMP catalog versions matter.** The `mistral` provider and Vibe hook were
   added in the 19.x line. On older OMP, upgrade before debugging config.
2. **Do not define a second `mistral` provider in `models.yml` on a normal
   install.** The built-in provider already has the base URL, discovery, and
   auth hook. Use `MISTRAL_API_KEY` or `omp login mistral`.
3. **Not all catalog compat flags are expressible in `models.yml`.**
   `mistralReasoningContentParts`, `supportsPromptCacheKey`, and
   `includeEncryptedReasoning` are catalog-owned. Patching `models.yml` cannot
   reproduce them.
4. **Non-stream content is an array for reasoning models.** A generic parser
   that only reads a string will drop the answer.
5. **Stream thinking is an array inside `delta.content`.** Text is a string.
6. **`reasoning_effort` is model-specific.** `medium` is valid for
   `mistral-large-latest` but invalid for `deepseek-v4-1-flash-1017`.
7. **Tool IDs are 9 alphanumerics by policy.** The live deepseek endpoint
   accepted longer IDs, but OMP still normalizes both sides; keep that.
8. **Tool result `name` and the assistant bridge are Mistral-wide policies.**
   The live deepseek endpoint accepted their absence, but OMP keeps them for
   older Mistral/Devstral models.
9. **`/v1/messages` is not Mistral.** It returns 404. Mistral is Chat
   Completions only in OMP.
10. **`/v1/responses` exists.** It worked for `mistral-small-latest` and
    `deepseek-v4-1-flash-1017` on 2026-11-26, but OMP's provider is
    `openai-completions`; do not assume the Responses endpoint is wired.
11. **Vibe URLs are capabilities.** `sign_in_url` contains `complete_token`;
    `poll_url` is opaque. Treat them as secrets, validate origin/path, and do
    not reconstruct them.
12. **No refresh token.** The Vibe-minted key is a plain API key. If revoked,
    run `omp login mistral` again.

---

## 7. Live verification log (2026-11-26)

| Check | Result |
|---|---|
| `omp --version` | `19.1.1` |
| `omp login mistral` | printed a `console.mistral.ai/codestral/cli/authenticate` URL and waited for approval |
| `POST /api/vibe/sign-in` with PKCE | `200`; returned `process_id`, `sign_in_url`, `poll_url`, `expires_at` |
| `GET poll_url` before approval | `200`, `{"status":"pending"}` |
| `omp --model mistral/deepseek-v4-1-flash-1017:max --no-tools -p ...` | `ok` |
| `GET /v1/models` | `200`, 63 models, includes `deepseek-v4-1-flash-1017` |
| Non-stream chat, `reasoning_effort=low` | `200`; typed thinking + text parts |
| Stream chat, `reasoning_effort=high` | `200`; thinking parts in `delta.content`, then text |
| Tool call, non-stream | `200`; `finish_reason: tool_calls`; 30-char ID |
| `reasoning_effort=medium` | `400`; supported values `none, low, high, xhigh, max` |
| `POST /v1/messages` | `404` |
| `POST /v1/responses` | `200` for `mistral-small-latest` and `deepseek-v4-1-flash-1017` |
| Invalid API key | `401`, `{"detail":"Invalid API Key"}` |

---

## Appendix: one-page checklist

- [ ] OMP >= 19.1.1.
- [ ] `MISTRAL_API_KEY` exported, or `omp login mistral` completed.
- [ ] `omp models mistral` lists `deepseek-v4-1-flash-1017`.
- [ ] `omp --model mistral/deepseek-v4-1-flash-1017:max -p "..."` returns a
      response.
- [ ] `modelRoles.default` set to the Mistral selector.
- [ ] Provider port: base URL, Bearer auth, Chat Completions only.
- [ ] Content normalizer handles string/parts.
- [ ] Stream parser handles string/parts and `[DONE]`.
- [ ] Tool IDs 9 alnum; tool result name; assistant bridge.
- [ ] `reasoning_effort` restricted per model.
- [ ] Vibe flow: PKCE → start → poll 3 s → exchange → store key.
- [ ] Validate Vibe URLs; never log tokens.
- [ ] Retry `429`/`5xx`; not `400`/`401`/`403`/`404`.
