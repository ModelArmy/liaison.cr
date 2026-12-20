# Anthropic Messages

Protocol identity `anthropic`; vendor namespace `anthropic`.

The checkpoint, together with Gemini. Written and structurally verified without
a key: **keys gate execution, not mapping.**

## Why this protocol is the pair to Chat Completions

It is simultaneously the **most capable** target and the **strictest**
validator, and the conformance suite leans on both.

Most capable, because `tool_result.content` is an array of blocks including
images. The fixture Chat Completions can only fake maps here natively, with no
compensation at all. That pair — one protocol inventing a capability, one with
it built in, exercised by the same fixture — is what validates the design.
Neither alone proves anything.

Strictest, because roles must alternate, the first message must come from the
user, and `max_tokens` is required with no default. None of that is expressible
as a block outcome, which is why sequence-level adaptations exist.

## Declared capabilities

Capability     |Declared   |Note                                                              
---------------|-----------|------------------------------------------------------------------
Binary content |`Native`   |Media type and base64 stay separate, as MPSH stores them          
Tool calls     |`Block`    |`tool_use`, a content block                                       
Tool results   |`Blocks`   |**Nested block array — the capability that forced the union rule**
Reasoning      |`Block`    |`thinking`, carrying a signature                                  
Reasoning unit |`Either`   |**Both, and the model decides which.** See below                  
Server-executed|`true`     |Distinct block types, not a flag                                  
Refusal channel|`false`    |A refusal is carried as text                                      
Media accepted |images, PDF|**No audio at all**                                               
Alternation    |required   |Sequence-level normalisation                                      
System prompt  |`Parameter`|The `system` field                                                

## The exact path

Canonical form: one user message holding a `tool_result` whose nested content is
`[text, image]`. Wire form: exactly that, in position, with no placeholder and
no synthesized message.

It also **passes under strict policy**, which Chat Completions cannot. That
single assertion is the cleanest statement of what the capability model buys.

Two smaller wins fall out of the wire shape. Media type and base64 stay
separate, so there is no fusing and nothing to parse back apart. And
`tool_use.input` is a structured object rather than a JSON string, so MPSH's
decision to store arguments structured needs no conversion here.

## Sequence-level normalisation

Applied after rendering, before sending. Three adaptations, and two of them are
one-way.

Adaptation              |Outcome        |Recoverable on export?                        
------------------------|---------------|----------------------------------------------
Move system prompt      |Restructured   |Yes — it is a parameter                       
Merge consecutive roles |**Compensated**|**No** — export cannot know where the seam was
Prepend user placeholder|**Compensated**|Only by its exact text                        
Drop empty message      |Degraded       |No                                            

`FIRST_USER_PLACEHOLDER` is a protocol marker on the same terms as the
compensation placeholder: matched exactly on export, so it must stay
byte-identical, and a foreign session using different wording is undetectable.

Dropping an empty message is **recorded**, not done quietly. It is easy to reach
for `reject` and lose a message silently — which is the failure this whole
design objects to.

## Server-executed tools

Provider-run tools are a **distinct block type** here — `server_tool_use` and a
tool-specific result such as `web_search_tool_result` — rather than a flag on an
ordinary call. That is the protocol agreeing with MPSH's own categorisation: a
server-executed call is a different category, not a variation, and a client must
never dispatch one.

Consequence: the `server_executed` flag survives a round trip here and degrades
on every other protocol.

The result block type is tool-specific and not derivable, so it is preserved
under `provider_metadata["anthropic"]["result_type"]` rather than guessed at on
the next mapping.

Emitting a provider-run call as an ordinary `tool_use` would be worse than a
fidelity bug: a client re-importing it would see a call awaiting dispatch and
try to run a tool it does not have.

## Degrade versus refuse

The first protocol where the ladder actually fires. No audio media type is
accepted, so a voice note becomes its transcript — or stops the request if it
has none.

Note that `unsupported_media_type` (a WEBP image) is **exact** here. WEBP is
accepted; the fixture name describes the OpenAI case that motivated it, not a
universal fact. Read declarations, not fixture names.

## Two controls, two homes, and a 400 for the wrong one

This protocol asks for reasoning in two units, and which one it accepts depends
on the **model**, not the protocol.

Mode                                       |Where            |Accepted on                                                    
-------------------------------------------|-----------------|---------------------------------------------------------------
`thinking: {type: enabled, budget_tokens:}`|`thinking`       |Up to Sonnet and Haiku 4.5; deprecated on 4.6; **400 from 4.7**
`output_config: {effort:}`                 |its own parameter|Opus 4.5 (which takes both), and 4.6 onward                    

So `reasoning_unit` is declared `Either` and `Capability::Catalog` resolves it
per call. Declaring whichever unit today's models want would be a profile
describing a moment rather than a protocol, and the failure is loud: a budget
sent to a current model is a rejected request, not a degraded one.

Two rules the budget path must obey, both from the vendor's documentation: the
budget is **at least 1,024** and **strictly below `max_tokens`**, because
thinking tokens count against the same ceiling as the answer. The mapper clamps
to fit and, where the clamp would fall under the floor, drops the control and
records it — it never raises the caller's cap to make a budget fit.

Confirmed live rather than assumed, against `claude-haiku-4-5`: a budget of
exactly 1,024 — `REASONING_BUDGETS[Low]`, the floor itself — is accepted, and
the model spent 95 of those tokens rather than the full budget; nothing here
suggested a minimum spend is enforced, only a minimum offer. See
`spec/transcripts/anthropic_thinking_signature_replay.json`.

`effort` is deliberately not inside `thinking`: it shapes the whole response,
tool calls included, and works whether or not thinking is enabled.

**Whether effort alone thinks depends on the generation.** Anthropic's
per-model table: with no `thinking` field, thinking is adaptive on every
Claude 5 model and Mythos Preview, and off on Opus 4.5–4.8 and Sonnet 4.6.
Recorded for Fable: `claude-fable-5-1` spent 69 thinking tokens on a question
that warranted them, at high effort, and none on easier ones, at medium effort
with or without `adaptive` (`spec/transcripts/anthropic_adaptive_thinking_high.json`,
`anthropic_adaptive_thinking_medium.json`); the identical high-effort request,
repeated, spent none. Adaptive thinking is the model's call and not
repeatable, so no spec relies on it occurring on an easy question.

Recorded for the other generation (`anthropic_adaptive_thinking_sonnet46`):
asked a Pell equation at high effort with no `thinking` field,
`claude-sonnet-4-6` returned no thinking block and worked the continued
fraction in its answer instead; with `adaptive`, it thought for 887 tokens and
answered apart. Effort alone there does not withhold reasoning so much as
move it into the reply, where it is answer text to every protocol. Where
nothing was thought, `usage` omits `output_tokens_details` entirely.

**Liaison asks for the reasoning as text.** `thinking.display` defaults to
`omitted` on every Claude 5 model, Opus 4.7 and 4.8 and Mythos Preview: the
block arrives with `"thinking": ""` and a signature holding the full thinking,
encrypted, which replays on Anthropic and carries nothing to another vendor.
By `DEVELOPMENT.md`'s *capture as much as each API will return*, the mapper
sends `thinking: {type: adaptive, display: summarized}`, by model:

- **Thinks by default** (every Claude 5 model, and any name the lists below do
  not hold): always, with an effort or without, since the model thinks anyway
  and only the text is in question.
- **Off by default** (`THINKING_OFF_BY_DEFAULT`: Opus 4.6–4.8, Sonnet 4.6):
  only with an effort, which switches on the thinking the caller asked for.
  Without one, nothing, rather than switch thinking on uninvited.
- **Budget only** (`Catalog::BUDGET_ONLY`, now with Opus 4.5, which rejects
  `adaptive`): `type: enabled` with a budget, as before, and no `display`,
  whose default there is already `summarized`.
- **A compatible endpoint** (a profile whose `metadata_key` is not
  `anthropic`, such as Ollama): nothing, since its models are not Claude.

`Options#reasoning_text` set to `Reasoning::Text::Omitted` sends `display:
omitted` instead, for a shorter wait to the first streamed token at the cost
of fidelity when the session is continued. The text is a summary at best.
`anthropic_reasoning_text_summarized` records Fable returning it.

**Turning thinking off is model-dependent too.** `Reasoning::Off` is spelled
`thinking: {type: disabled}`, and models whose thinking is always on reject it:
`claude-opus-5-5`, `claude-fable-5` and `claude-fable-5-1` each answered with a
400 (`spec/live/anthropic_spec.cr`, catalog probes); Opus named adaptive
thinking and `effort` as the alternative.
`CANNOT_DISABLE_THINKING` lists such models, and the mapper sends the lowest
rung in place of `disabled`, recorded as `Degraded`, as Gemini's list of the
same name does for `gemini-3.1-pro-preview`.

One consequence worth knowing before prompt caching arrives: **changing either
control between turns invalidates cached prefixes**, because the value is
rendered into the prompt.

## Tool choice, and emptying `tools` instead

`tool_choice` is an object here, where the OpenAI protocols take a bare string:
`{"type": "auto"}` and `{"type": "none"}`. Both are accepted on every model.

The other way to guarantee a turn makes no call is to send it with no tools.
That is widely reported to fail on this endpoint:

```
Requests which include `tool_use` or `tool_result` blocks must define tools.
```

### Live finding: tool history without tools is accepted

`spec/transcripts/anthropic_tool_history_no_tools.json` sends a completed
weather exchange with no `tools` key on `claude-haiku-4-5`. It came back 200,
answered from the tool result, with no call. The reported rule did not apply.

So emptying `tools` works here. It costs what it would cost anywhere: the
definitions render ahead of everything else, so withdrawing them invalidates
the cached prefix on the turn carrying the most history. That cost is why
`Options#tool_choice` is the recommended way to end a loop. See
`docs/TOOL_EXECUTION.md` under *Ending the loop*.

One model, one recording. If a rejection turns up on another model, it is a
`Capability::Catalog` question, and it needs its own transcript.

### Live finding: `none` is honoured, and yields an empty turn where it binds

`spec/transcripts/anthropic_tool_choice_none.json` records the harshest
arrangement available: a completed weather exchange for one city, a question
about a second, and the tool still declared. Under `auto` that is a tool call.
With `{"type": "none"}` it is not — the field is genuinely enforced, not merely
accepted.

What it cost is the part worth knowing. The reply came back **empty** —
`"content": []`, `stop_reason: end_turn`, nine output tokens — rather than a
sentence explaining that the answer needed a lookup. Forbidding the only move
that could answer the question does not produce an apology; it produces
silence.

That is survivable rather than fatal: an empty assistant message is dropped by
`normalize` on the next request and recorded as `DropEmptyMessage`, so the
session stays sendable. But a caller ending a tool loop should ask for
something the history can already answer — a summary, a status, a handover —
and `docs/TOOL_EXECUTION.md` says so under *Ending the loop*.

One consequence worth knowing before prompt caching arrives: the published
invalidation table puts `tool_choice` in the **messages** tier, so changing it
between turns keeps the tools and system prefixes and loses the conversation —
the opposite tier from a change to the tool definitions themselves, which
invalidates everything.

**`Required` is not implemented**, and this protocol is the reason for both
halves of that decision: forced tool use is model-gated here, and it is
incompatible with extended thinking. `SCOPE.md` carries the detail.

## Reasoning requires a replayable signature

A `thinking` block must carry the signature the provider issued, replayed
unmodified — and confirmed live rather than assumed: `signature` is a
**required field on Anthropic's own request schema**, not merely validated
when present. A block with none fails outright
(`messages.N.content.M.thinking.signature: Field required`), whether the
block is genuinely foreign or simply carries no `provider_metadata` at all —
the two are indistinguishable on the wire, and this protocol is the only one
of the four where that distinction matters.

`Profile#reasoning_signature_required?` records this, true only here. The
resolver checks it — via a `replayable?` lookup under this protocol's own
`metadata_key` — ahead of the general `own?` rule, whose "empty metadata is
portable" default is right everywhere else and wrong for exactly this reason.
A block that fails the check is **Degraded**: dropped from the wire, kept in
MPSH, same treatment as any other information this protocol cannot carry.

Consequence worth knowing: `Policy::Compensating`, the client's own default,
refuses any Degraded outcome. So a session carrying an unattributed or
foreign reasoning trace into this protocol now raises `RefusedError` unless
the caller opts into `Policy::Lenient` — correctly, since the trace really is
being dropped, but a caller who does not expect a refusal here will find one.

Guarded offline in `spec/conformance/anthropic_spec.cr` ("declared
divergences"), since the fix makes the request that produced the original 400
one the client no longer builds under any policy.

The 400 itself is recorded in
`spec/transcripts/anthropic_thinking_no_signature.json` and replayed by
`spec/live/anthropic_spec.cr`. No policy can produce that request any more, so
the spec maps through a `Profile` built by hand with
`reasoning_signature_required: false`, a configuration the library forbids, and
posts through `Server#post`. The replay asserts Anthropic's schema, not this
shard, so it cannot go red for a change here; it is kept because a transcript
nothing consumes was lost once already.

The other half — that a *genuine* signature really does replay — is not
something the rejection proves, only implies. Confirmed separately:
`spec/transcripts/anthropic_thinking_signature_replay.json` requests a real
`thinking` block, then replays it verbatim as history on the next turn. The
signature string in that transcript's second request is byte-identical to the
one the first response returned. `own?` and `replayable?` agree this is Exact
for the block itself; the turn as a whole reads Restructured only because a
system prompt is present, which is `MoveSystemPrompt`'s doing and unrelated to
reasoning entirely — see `spec/live/anthropic_spec.cr` for why the test checks
annotations rather than `report.worst` for this reason.

### A valid signature on the wrong model

Anthropic documents that thinking from `claude-fable-5` and `claude-mythos-5`,
and their point releases, is tied to the model that produced it: any other
Claude model accepts the block and ignores it. Same vendor key, same valid
signature, so `own?` alone would call it Exact. `Catalog::MODEL_BOUND_REASONING`
lists the producers by exact name, and `Resolver` reads the producer from the
message's `provenance.model`. Sent to another model, the block is
`Restructured`:

- **Sent unchanged.** Stripping it would save nothing the model was going to
  use, and a missing signature is the 400 above.
- **Not Refused mid-tool-call.** The target accepts it there too.
- **Always annotated**, through `Report#record`'s `note:`, though a
  rearrangement otherwise is not: *reasoning by claude-fable-5-1, which
  claude-opus-5-5 ignores*. The note stays with the report and is not added to
  the session, since back on Fable the reasoning is usable again.

`spec/transcripts/anthropic_model_bound_reasoning_handoff.json` hands Fable's
thinking to Opus: the Fable turn is taken from the recording in which Fable
thought, since adaptive thinking cannot be relied on to recur. A reply cannot
show whether it was ignored; that rests on the documentation.

## Reasoning in an open tool loop

### Live finding: a loop without its thinking block is accepted

Anthropic documents that, while thinking is on, the assistant turn awaiting a
tool result must start with its thinking block. Taken at its word, reasoning
there that this protocol cannot replay — a foreign trace, or one with no
signature — could not be dropped, only refused.

Recorded, the rule does not hold. `spec/live/anthropic_spec.cr` sends a tool
loop begun with no reasoning at all, continued with thinking on, to four
models:

Model              |Thinking sent  |Result                        
-------------------|---------------|------------------------------
`claude-haiku-4-5` |budget 1,024   |200, answered from the result 
`claude-opus-5-5`  |adaptive       |200, answered from the result 
`claude-sonnet-5-5`|adaptive       |200, answered from the result 
`claude-haiku-5-5` |adaptive       |200, answered from the result 

A dropped block and one that never existed look the same on the wire, so
these settle both. Such reasoning is therefore `Degraded` here as anywhere,
and a session handed to Claude part-way through a tool loop goes through.

Two things worth knowing. None of the four replies carried a thinking block
of its own, so whether a model would have thought on that turn is not shown.
And this is four models on one day: a rejection on another is a per-model
`Capability::Catalog` question, with its own transcript.

## Streaming

`Protocol::Anthropic::Assembler`, over `"stream": true` on the same path.

### The protocol where the assembler rule stopped being one verdict

`Streaming::Assembler`'s rule — never stitch anything whose partial form is
invalid — had a single answer per protocol until this one. Responses emits
finished items; Gemini emits fragmentary text; each needed one decision.
Anthropic emits both **in the same stream**, block by block:

Block     |Deltas carry                            |Cut mid-flight                       
----------|----------------------------------------|-------------------------------------
`text`    |`text_delta`                            |**Kept** — a prefix of prose is prose
`thinking`|`thinking_delta`, then `signature_delta`|**Kept**, signature or not           
`tool_use`|`input_json_delta`                      |**Dropped** — fragments of an object 

So a stream cut while a tool call is still arriving yields the text and the
thinking it had and no call at all. That is not a partial reply being tidied
up: a half-received `partial_json` is not arguments, and a call that reached a
session could be dispatched. The decision is made per block in `#materialise`,
and both halves are pinned in `spec/streaming/anthropic_assembler_spec.cr`,
which is also the only place they can be — a live server cannot be asked to
stop mid-call on demand.

### Blocks are reconstructed, then read by the ordinary reader

`content_block_start` carries a block's skeleton, deltas fill it,
`content_block_stop` closes it. Rather than building `Wire::Block`s directly,
the assembler rebuilds the JSON object a non-streamed reply would have carried
and hands it to `Wire::Response.from_content_block`. One understanding of what
a block is, including the suffix rule that makes an unheard-of `*_tool_result`
read as provider-run — a second reader would have had to remember that.

### Two details that are easy to lose

**Indices, not arrival order.** Every block frame carries an `index` and this
protocol does not promise they arrive in order. Blocks are held in a hash and
sorted on the way out. An assembler appending in arrival order would be right
almost always, which is the worst frequency for a bug.

**Usage arrives in two halves.** `message_start` reports input tokens;
`message_delta` reports output tokens; neither carries the other. They are
merged, so a streamed reply reports the same usage a non-streamed one does.
Taking only the later frame would drop the input count silently.

### Live finding: Ollama's compatibility port streams the whole shape

Recorded in `spec/live/ollama_anthropic_streaming_spec.cr`. The port streams
text, thinking and tool calls, terminates properly, and reports its stop
reason on `message_delta` as the protocol says. The thinking case was the one
worth asking: the non-streamed path already returns thinking blocks from this
endpoint, so a streamed path without them would have been an emulator
supporting less than the protocol it imitates. It does not.

### Live finding: a streamed signature survives, and the provider accepts it back

`spec/live/anthropic_streaming_spec.cr`, against the real API. This is the
detail the whole protocol turns on: `signature` is a required field on
Anthropic's own request schema, so a `thinking` block replayed without one
fails outright, and the streamed shape delivers that signature on its own
`signature_delta` — after the thinking text, before the block closes. An
assembler can lose it two ways, by ignoring that delta or by closing the block
on first sight of text, and every offline test would still pass because those
frames were written by the same hand as the code.

It does not lose it. And the spec goes one step past *present* to *intact*: a
streamed thinking turn is appended to its session and sent back, which is the
only check that distinguishes a signature that arrived from a signature that
survived unmodified. The provider accepts it, with no `Degraded` outcome under
the default `Compensating` policy — which would have raised rather than passed
quietly.

**Ollama emits no signatures at all**, on either the streamed or non-streamed
path. Not a streaming divergence but the expected limit of an emulator: a
signature is Anthropic's own attestation and a local model cannot mint one. So
this path could only ever have been proved against the vendor, and the
compatibility port's green run was never evidence about it.

## Conformance

`spec/conformance/anthropic_spec.cr`. Ten fixtures round-trip untouched.

Fixture                          |Expected                                                
---------------------------------|--------------------------------------------------------
`tool_call_image_result`         |**Exact**, and passes under strict policy               
`consecutive_same_role`          |Compensated — 3 messages become 2, declared             
`assistant_first`                |Compensated — placeholder prepended, discarded on export
`audio_with_transcript`          |Degraded to the transcript                              
`audio_without_transcript`       |**Refuses**                                             
`server_executed_tool`           |Flag survives; `tool_name` metadata dropped and named   
`empty_message`                  |Degraded, and recorded                                  
`reasoning_with_text`            |Degraded — no signature to replay, dropped              
`reasoning_with_provider_payload`|Degraded here, Restructured on Gemini — see above       

## Not yet built

Prompt caching (`cache_control` markers), which is `provider_metadata`
territory when it arrives. Deferred with the rest of the stateful-session
work — see `../../HANDOFF.md`, "Deferred, and staying deferred."
