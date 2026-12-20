# MPSH Specification
## Minimal Portable Session History

**Status**: Authoritative definition of the canonical format. Supersedes the scattered definitions in `LLM_PROTOCOL_COMPARISON.md` §4, the stateful-session design §4, and `IMPLEMENTATION_PLAN.md` §2.

**Scope**: The canonical message format, its content block catalog, and the capability model that governs mapping to and from provider protocols. Does not cover the session tree, branching, or provider bindings.

---

## 1. The Central Claim

**Mapping between protocols is not format conversion. It is capability adaptation.**

The earlier comparison document assumed every protocol could express the same information in different arrangements. That is false. Concretely: Anthropic's `tool_result` accepts an array of content blocks including images, so a tool that returns a screenshot is natively expressible. Chat Completions requires tool results to be strings, so the same conversation can only be rendered by *inventing messages that never occurred* — a placeholder result plus a synthetic user turn carrying the image.

Three rules follow, and they shape everything below:

Rule                                                                |Consequence                                                                                                                                   
--------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------
**MPSH is the union of provider capabilities, not the intersection**|Claude keeps image-bearing tool results even though OpenAI can't express them. An intersection format caps every provider at the weakest one  
**Mappers may synthesize; synthesized content is never stored**     |Protocol workarounds are rendering artifacts, with the same status as overlays. They must not travel with the session                         
**Loss must be visible**                                            |Silently dropping content produces a model answering confidently about something it never received. Every lossy mapping is recorded or refused

> **Evidence for the third rule.** A mature Python multi-provider client stores tool-result attachments faithfully and then **silently discards them** in both of its OpenAI mappers — the wire form carries only the text output, with no error and no record. Its capability model has a single outcome (validate-and-raise), so the tool-result case had nowhere to go and fell through. The alternative to explicit outcomes is not refusal; it is silence.

---

## 2. Structure

```
MPSH
├── system_prompt : text?
└── messages[]
    ├── role : user | assistant
    ├── content[] : ContentBlock
    ├── ending : complete | truncated | stopped | interrupted
    └── provenance? : { provider, model, bias }
```

That is the whole top level. Deliberately smaller than the PSR — no tree, no branches, no bindings.

### Invariants

#|Invariant                                                |Rationale                                                                                                    
--|---------------------------------------------------------|-------------------------------------------------------------------------------------------------------------
1|Roles are `user` and `assistant` only                    |`system`, `developer`, `tool`, `model` are all provider spellings. None is stored                            
2|`content` is always a list                               |The string shorthand three protocols accept is a serialization convenience. Gemini has none, which settles it
3|Everything that any protocol models as content is a block|See §3                                                                                                       
4|Identifiers are MPSH's own                               |Provider IDs live in translation state, never in canonical content. See §5                                   
5|Binary payloads may be references                        |See §6                                                                                                       

---

## 3. The Field-vs-Block Rule

Protocols disagree about whether a concept is a message-level field or a content block. **When they disagree, MPSH stores the block form.**

Concept    |Chat Completions                                                    |Responses                  |Anthropic                                |Gemini                 |MPSH     
-----------|--------------------------------------------------------------------|---------------------------|-----------------------------------------|-----------------------|---------
Tool call  |`tool_calls` field on the assistant message                         |`function_call` item       |`tool_use` block                         |`functionCall` part    |**Block**
Tool result|`role: "tool"` message                                              |`function_call_output` item|`tool_result` block inside a user message|`functionResponse` part|**Block**
Reasoning  |`reasoning` / `reasoning_content` / `thinking` field, unstandardized|`reasoning` item           |`thinking` block                         |thought parts          |**Block**

The justification is asymmetry of effort: **hoisting a block into a message-level field is mechanical and lossless; splitting a field into blocks requires invention.** Storing the block form puts the easy direction in every mapper. Two of four protocols already agree with it natively.

This rules out modelling tool results as a message role — a design that only looks natural if Chat Completions is the only protocol in view.

---

## 3a. What a Session Deliberately Does Not Hold

This specification covers tool *calls and results* in detail and says nothing
about tool *definitions*, output caps, or reasoning controls. That omission is
a decision, not an oversight, and it is recorded here so a later reader does
not mistake silence for the question never having been asked.

The rule is the same one that produced the field-vs-block table: **a session
holds what was said, not what was asked of the model when it was said.**

Concern                                   |Where it lives  |Why                                                
------------------------------------------|----------------|---------------------------------------------------
Tool call, tool result, reasoning content |The session     |It is conversation; the next turn reads it         
Tool *definitions* offered on a call      |`Options`       |What the caller offers *now*, not what was said    
Output cap                                |`Options`       |A property of one request                          
Reasoning effort or budget                |`Options`       |Ditto — and the vendors disagree about the unit    
Playback preference (`ReasoningRetention`)|Caller, per call|A preference about replay, not a fact about history

A stored conversation that remembered how hard the model was asked to think, or
which tools happened to be on offer that afternoon, would have acquired a
provider's assumptions and a moment's context. Portability is the thing this
format refuses to give up, so those stay outside it.

The practical consequence: `Liaison::Options` was built past the edge of this
specification rather than against it, and correctly so. Reasoning controls in
particular drove a new `Capability::Profile` field and the first model catalog
without any of it entering a session. If a future concern is genuinely a
property of *the conversation* rather than of *a request*, that is when this
section needs revisiting.

### The one concern that has come back through that door

**`ending`**, and it is the reason the paragraph above ends the way it does.

The line is worth drawing precisely, because the two look alike at a glance.
`max_output_tokens: 24` is what was asked of the model, and stays in `Options`.
*This reply stopped at 24 tokens* is a fact about the reply — about how much of
what was said arrived — and belongs to the message that got cut. A conversation
whose last turn is a fragment is a different conversation from one whose last
turn is a short answer, and nothing in the content distinguishes them.

Four members, of which only the first three have any vendor field behind them:

Member       |Means                                                   |Set by                                       
-------------|--------------------------------------------------------|---------------------------------------------
`complete`   |The model finished                                      |The default                                  
`truncated`  |An output cap or resource limit stopped generation short|An exporter, from its own protocol's spelling
`stopped`    |The caller asked for the turn to end                    |The client                                   
`interrupted`|The stream ended without its terminal event             |The client                                   

**It must be settable, not merely derivable, and that is the whole argument for
a canonical field over a lookup across the four vendor spellings.** The first
three can be read off `provider_metadata` — `max_tokens`, `length`,
`MAX_TOKENS`, `incomplete`. The fourth cannot be read off anything, because a
dropped stream carries the fact as an *absence*: no status, no error object, no
field. A design that could only normalise could not express it at all.

**Why not the per-call report instead.** Because a report is not archived and a
session is. A session reloaded in another process has no report, and still has
to know whether its last turn was an answer or a fragment.

**Not a fidelity outcome, and not an annotation.** An interrupted turn is not
a mapping that lost something; the annotation channel means damage this format
inflicted, and mixing a transport observation into it makes the channel
worthless. It is the same reasoning that keeps `reasoning_dropped` a plain
count.

**Outside round-trip identity**, on the same terms as `text_fallback`. No
protocol has a *request*-side field meaning "this message was cut short" — every
vendor spelling belongs to the response direction — so an ending cannot survive
a round trip through any of the four, and comparing it would report a permanent
divergence that reads as a mapper bug. It is the archive's job to preserve it,
and conformance comparison should say in writing that it does not check it.

**What it obliges.** A cut turn may hold a tool call the model never finished
planning, and a dangling call is the one shape a protocol rejects outright.
Repairing that is a pure operation over this format — drop the calls, keep any
text — and the invariant it closes on is that no session is ever left in a state
a subsequent request cannot build on.

---

## 4. Content Block Catalog

### Universal fields

Every block and every message carries an optional **`provider_metadata`**: a map keyed by **vendor namespace**, holding data meaningful only to whoever issued it.

The key is not a protocol and not an endpoint. It names *whoever can read the payload back*, which is a coarser identity than either:

Identity            |Example                    |Answers                                            |Is it the metadata key?
--------------------|---------------------------|---------------------------------------------------|-----------------------
**Vendor namespace**|`openai`                   |Whose opaque data is this, and who can interpret it|**Yes**                
Protocol            |`openai.chat_completions`  |What shape does the request take                   |No                     
Provider instance   |Ollama at `localhost:11434`|Where is it sent, which models are served          |No                     

The distinction has teeth in both directions. One vendor may offer several protocols — an encrypted reasoning item issued over OpenAI's Chat Completions is replayable over its Responses API, because the party that can decrypt it is unchanged. And one protocol may be served by many providers: Ollama, LM Studio and vLLM all speak Chat Completions, and none of them issues OpenAI's ciphertext. A key that named the protocol would fail the first case; one that named the endpoint would fail both.

Where a vendor offers exactly one protocol the two coincide, which is why the distinction is easy to miss until a second protocol from the same vendor arrives.

```
provider_metadata: { "openai": {...}, "anthropic": {...} }
```

This replaces an earlier "portability class" scheme, and is better for one reason: **cross-provider drop happens automatically.** A mapper reads only its own key, so provider-specific data is left behind without any explicit drop logic to write or forget. The Anthropic mapper never sees OpenAI's encrypted reasoning payload because it never looks for it.

Use it for anything a provider needs echoed back but no one else can interpret: encrypted reasoning content, item IDs, thinking signatures, cache markers.

### Blocks

Kind         |Fields                                                             |Notes                                                                                                                                                                                                                                                                                                          
-------------|-------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
`text`       |`text`                                                             |The only block every protocol handles identically                                                                                                                                                                                                                                                              
`image`      |`payload`, `media_type`, `text_fallback?`, `name?`                 |Payload per §6                                                                                                                                                                                                                                                                                                 
`audio`      |`payload`, `media_type`, `text_fallback?`, `name?`                 |`text_fallback` is typically a transcript, and is the difference between degradation and refusal                                                                                                                                                                                                               
`document`   |`payload`, `media_type`, `name`, `text_fallback?`                  |PDFs and similar                                                                                                                                                                                                                                                                                               
`tool_call`  |`call_id`, `name`, `arguments`, `server_executed`                  |Appears in assistant messages                                                                                                                                                                                                                                                                                  
`tool_result`|`call_id`, `content[]`, `is_error`, `exception?`, `server_executed`|Appears in user messages                                                                                                                                                                                                                                                                                       
`reasoning`  |`text?`, `redacted`, `provider_metadata?`                          |See below                                                                                                                                                                                                                                                                                                      
`refusal`    |`reason?`                                                          |Some protocols emit a distinct refusal channel rather than text. Carrying the reason as text to a protocol without that channel loses nothing — a past refusal is simply history, and the session replays as it happened. A refusal with no `reason` has nothing to carry, and that is the case worth recording

### `reasoning`: record the fact, not just the content

A reasoning block with `redacted: true` and empty `text` marks the case where a provider reports that reasoning occurred but withholds the content — OpenAI's encrypted reasoning items, Gemini without thought inclusion.

**Do not drop reasoning blocks on cross-provider handoff.** Dropping them silently alters message structure. Retain the block, let `provider_metadata` carry whatever the originating provider needs echoed back, and let the target provider's mapper ignore what it can't read. What survives a handoff is the structural fact that reasoning happened, plus any plain text; what's left behind is the opaque payload, automatically.

Some providers require reasoning items be replayed **unmodified** in later turns of the same session, particularly mid-tool-call. That is precisely what namespaced `provider_metadata` preserves — and it is the one place where dropping foreign reasoning is not cosmetic. Anthropic documents that, while thinking is on, a turn awaiting a tool result must start with its thinking block, which would make dropping it there break the request. Recorded, it does not: four Claude models, budget and adaptive thinking alike, accepted a tool loop whose awaiting turn had no thinking block. So no position maps reasoning to **Refused**; reasoning a target cannot replay is lost in a tool loop as anywhere else.

Elsewhere, handing foreign reasoning to a provider that cannot read it is **Restructured**, not Degraded. The block survives in MPSH, a later return to the originating provider replays it intact, and the only thing the new provider misses is working it could never have interpreted.

#### Retention is a separate axis

Whether reasoning *can* be carried is capability. Whether the caller *wants* it replayed is not, and the two must not be conflated.

At least one model family asks that reasoning be dropped once a turn closes, while requiring it within an open one. That is a playback preference, expressible against any protocol, and implementations should offer it as such: retain all reasoning, retain only within the open turn, or retain none.

A **turn** runs from one genuine user input to the next. A tool result rides in a user-role message but is not user input and does not open a turn — a rule phrased per-turn that segments on role instead will cut a tool-calling exchange in half. Retention applies only to *completed* turns, which is why the mid-tool-call case above needs no separate guard.

Reasoning omitted by retention is **not an annotation**. Annotations record loss the caller did not ask for; requested trimming is counted instead. Mixing them makes the annotation channel worthless, since a reader can no longer distinguish damage from choice.

> **Open**: this requirement is *model*-specific, while everything else here is keyed on protocol. Whether a model catalog should exist independent of protocol, and what minimal preference set it carries, is deliberately unresolved. The constraint on any such catalog: a preference may only ask for *less* than the protocol can carry. One that can override capability is a back door around this model.

### `server_executed`: tools the provider ran

Both `tool_call` and `tool_result` carry a `server_executed` flag marking tools executed **inside the provider's infrastructure** — Anthropic's web search, Gemini's code execution — rather than dispatched by the client.

&nbsp;                   |Client-executed         |Server-executed                                
-------------------------|------------------------|-----------------------------------------------
Who runs it              |Your tool framework     |The provider                                   
Arrives as               |A call awaiting a result|A call *and* its result, already complete      
Client must execute it   |✅ Yes                   |❌ **Never** — re-execution is a correctness bug
Portable across providers|✅ Generally             |❌ Rarely — mostly no equivalent elsewhere      

This is a distinct category, not a variation. A client that treats a server-executed call as work to dispatch will attempt to run a tool it does not have. On handoff, server-executed pairs are usually **degraded to text** — the result content survives as conversation, the tool framing does not — because the target provider has no equivalent capability to invoke.

### `tool_result.content` is a nested block list

The single most consequential shape decision in the catalog. It matches Anthropic natively, and it is what makes an image-returning tool representable at all. A string-typed result makes the capability permanently unreachable *regardless of which provider you're talking to*.

> **Open question.** A mature Python multi-provider client models this as a flat `output: str` plus an `attachments: []` sidecar. That is simpler, but cannot express interleaved content (text, image, text) and requires assembly when mapping to Anthropic. This specification takes the nested form; the trade is real and worth revisiting if the recursive type proves awkward in Crystal.

### `text_fallback` is the degradation mechanism

Not documentation. Without it, an audio block reaching a text-only provider can only be refused; with it, the mapping degrades to a transcript. Populate at ingest wherever possible.

**It sits outside round-trip identity, deliberately.** No protocol has a field meaning "here is a text version in case you cannot take the real thing" — a fallback is an instruction to future mappings, not content the conversation contained. It is therefore in the same category as `provider_metadata`: carried in MPSH, never on the wire, and not compared when checking round-trip fidelity.

The consequence is easier to see by cases. Where the target accepts the media, the fallback is unused and rides along in MPSH untouched, so nothing diverges. Where the target does not, the mapper emits the fallback text *in place of* the block — and export reads back a plain text block, correctly, because a plain text block is what was sent. The audio is gone and so is the fallback, but that loss is already named: the outcome was **Degraded**, recorded as an annotation.

Comparing fallbacks separately would therefore add a divergence to every binary fixture while reporting nothing the Degraded outcome does not already say. Implementations should exclude it from round-trip comparison and say so where the comparison is defined.

---

## 5. Identity

Provider-issued identifiers must not enter canonical content.

Concern          |Wrong                        |Right                                                                     
-----------------|-----------------------------|--------------------------------------------------------------------------
Tool call pairing|Store OpenAI's `tool_call_id`|Mint an MPSH `call_id`; keep provider IDs in per-binding translation state

The reason is concrete. OpenAI issues `call_...` IDs, Anthropic issues `toolu_...` IDs, and Gemini historically pairs `functionCall` to `functionResponse` by **function name and ordering, with no ID at all**. A session that starts on OpenAI and continues on Gemini needs pairing information that a stored OpenAI ID cannot supply, and a Gemini-originated session has no ID to store in the first place.

MPSH owns the identifier; each provider binding holds a translation table (`mpsh_call_id ↔ provider_call_id`) alongside its session handle. Both are disposable optimization state under the same lifecycle rules.

Retrofitting this is unusually painful because existing sessions won't carry the IDs, so it belongs in the first version of the format.

---

## 6. Payloads: Inline or Reference

Binary content blocks carry a `payload` that is one of:

Form       |Contents                                  |Used when                                         
-----------|------------------------------------------|--------------------------------------------------
`inline`   |base64 bytes                              |Small payloads, or after materializing a reference
`reference`|content-addressed handle into a blob store|Default for anything non-trivial                  

Both forms always carry `media_type` and `byte_size`.

**Store raw base64 and a separate media type — never a `data:` URI.** Anthropic and Gemini both want the parts separated; the two OpenAI protocols want them fused. Synthesizing a URI at map time is trivial string concatenation; parsing one back out is error-prone. Store the strict form.

References matter more than they first appear. Inlining base64 into stored history means every replay carries the full payload forever — which collides directly with the payload-size problem that motivated stateful sessions in the first place, and audio makes it materially worse than images ever did. Statefulness avoids *resending*; references keep what you do send small. They are complementary, and adding references after four mappings exist means touching all four.

---

## 7. Capability Model

### Mapping outcomes

Every (block, protocol) pair resolves to exactly one outcome:

Outcome         |Meaning                              |Stored?                                   
----------------|-------------------------------------|------------------------------------------
**Exact**       |Native support, direct translation   |—                                         
**Restructured**|Same information, different shape    |—                                         
**Compensated** |Synthesized messages preserve meaning|Synthesized content **never** written back
**Degraded**    |Information lost; substitute used    |Loss recorded as an annotation            
**Refused**     |Cannot map; fail loudly              |Nothing sent                              

```mermaid
flowchart TD
    A["Block → target protocol"] --> B{{"Native support?"}}
    B -- Yes --> C["Exact"]
    B -- No --> D{{"Expressible by<br/>rearranging?"}}
    D -- Yes --> E["Restructured"]
    D -- No --> F{{"Expressible by<br/>synthesizing messages?"}}
    F -- Yes --> G["Compensated<br/><i>synthetic content not stored</i>"]
    F -- No --> H{{"text_fallback present?"}}
    H -- Yes --> I["Degraded<br/><i>record annotation</i>"]
    H -- No --> J["Refused<br/><i>error</i>"]
```

### Capability granularity

Declare capability **per media type, not per block kind.** "Supports images" is too coarse — a model may accept PNG and JPEG but not WEBP, or PDFs but not DOCX. An implementation's declaration should carry an accepted media-type set, and mapping should test the block's actual `media_type` against it.

Kind-level capability remains meaningful only for non-payload blocks (`tool_call`, `tool_result`, `reasoning`).

### Capability is a chain, not a predicate

Implementing three of the four protocols found the same mistake three times, in three disguises. Each time the matrix stated a capability as one fact per protocol, and each time it was really a chain of conditions where any link can break.

Link                                      |Question                                                           |Found by                                                                         
------------------------------------------|-------------------------------------------------------------------|---------------------------------------------------------------------------------
**Does the protocol have the concept?**   |Can a request express reasoning, or a server-executed tool, at all?|Declaring four profiles                                                          
**Can the form hold this content?**       |A `reasoning_content` string cannot carry a payload with no text   |Round-tripping redacted reasoning; the block vanished while the matrix said Exact
**Does this block belong to that vendor?**|One vendor's opaque item is unreadable by another                  |Declaring four profiles                                                          

All three must hold for **Exact**. A single-cell matrix flattens them, which is why its rows keep needing to be split. Read the tables below as summaries of a chain, not as constants — and when a row seems to say something surprising, the question is usually which link is failing.

The remainder of this section works through the second and third links, which are the two that are not obvious.

### Wire form decides what a capability can hold

Declaring that a protocol supports reasoning is not enough; *where* it puts one determines what survives.

Form     |Where reasoning lives in a request|Carries an opaque payload?|Example                                  
---------|----------------------------------|--------------------------|-----------------------------------------
**Block**|A content block in the message    |Yes                       |Anthropic `thinking`, Gemini parts       
**Item** |An item in the input array        |Yes                       |Responses API `reasoning` item           
**Field**|A message-level string field      |**No** — text only        |`reasoning_content`, a de-facto extension
**None** |Nowhere                           |No                        |Strict OpenAI Chat Completions           

The consequence that the matrix originally missed: **redacted reasoning against a `Field` protocol is Degraded, not Exact.** Redacted reasoning is by definition a block with no text, whose content sits in `provider_metadata`. A string field has nothing to hold. Ownership does not save it, and neither does the protocol nominally supporting reasoning.

`None` is not hypothetical either. `reasoning_content` is not in OpenAI's own specification — it is an extension implemented by vLLM, Ollama and others serving reasoning models over the Chat Completions protocol. A profile targeting OpenAI's endpoint strictly declares `None`; one targeting a self-hosted server declares `Field`. Same protocol, two profiles, which is the sharpest evidence yet that a profile describes a wire shape rather than an endpoint.

### Ownership is a property of the block, not the protocol

Two capabilities cannot be declared per protocol at all, and attempting it is a mistake worth naming because it looks reasonable on paper.

"Exact for its own tools, degraded for everyone else's" is not a fact about a protocol. Anthropic's web search and Gemini's code execution are both server-executed, and each is opaque to the other; a single flag per protocol answers the wrong question. The same applies to reasoning: whether an item is replayable depends on who issued it, not on what the target protocol supports.

The answer is already in the data. An item a vendor issued and needs echoed back carries that vendor's `provider_metadata` key, and nothing else does. So:

Block state                         |Meaning                                    |Outcome                                             
------------------------------------|-------------------------------------------|----------------------------------------------------
No `provider_metadata` at all       |Portable by construction; belongs to no one|Exact everywhere                                    
Carries the target's vendor key     |The target issued it and can read it back  |Exact                                               
Carries only some other vendor's key|Opaque to the target                       |Restructured (reasoning), Degraded (server-executed)

The vendor key is necessary for reasoning to be the target's own, not always sufficient. Some vendors bind reasoning to the model that produced it: Anthropic documents that thinking from its Fable and Mythos models is ignored, not rejected, by any other model. A reasoning block whose message's `provenance.model` is such a model, sent to a different model, is therefore **Restructured** rather than Exact. It is still sent, and not Refused mid-tool-call, since the target accepts it. Unlike other rearrangements it is always annotated: the target discards it, a loss that is real for that request only. A message without `provenance` is taken as unbound. The producer is already in the envelope (§2), so this needs no new field.

A protocol-level declaration remains necessary but not sufficient: a protocol that has no notion of server-executed tools degrades them regardless of who ran them.

The matrix below therefore reads its `server_executed` and `reasoning` rows as *rules parameterized by ownership*, not as per-protocol constants.

### Capability matrix

Values below are a starting point, not a source of truth — **each implementation must confirm against current provider documentation**, since capabilities change more often than protocol shapes do.

Block                                                   |Chat Completions                     |Responses                |Anthropic                          |Gemini                     
--------------------------------------------------------|-------------------------------------|-------------------------|-----------------------------------|---------------------------
`text`                                                  |Exact                                |Exact                    |Exact                              |Exact                      
`image` (in user message)                               |Restructured (data URI)              |Restructured (data URI)  |Exact                              |Exact                      
`audio` (in user message)                               |Restructured, model-gated            |Restructured, model-gated|**Refused** → degrade to transcript|Exact                      
`document`                                              |Restructured                         |Restructured             |Exact                              |Exact                      
`tool_call` (client)                                    |Restructured (hoist to field)        |Restructured (item)      |Exact                              |Exact                      
`tool_result` (text only)                               |Restructured (`role: "tool"` message)|Restructured (item)      |Exact                              |Exact                      
**`tool_result` (containing image)**                    |**Compensated**                      |**Compensated**          |**Exact**                          |Verify — likely compensated
`tool_call` / `tool_result` (`server_executed`, own)    |**Degraded** → text (no such concept)|Exact                    |Exact                              |Exact                      
`tool_call` / `tool_result` (`server_executed`, foreign)|**Degraded** → text                  |**Degraded** → text      |**Degraded** → text                |**Degraded** → text        
`reasoning` (foreign)                                   |Restructured                         |Restructured             |Restructured                       |Restructured               
`reasoning` (own vendor, or unattributed)               |Exact                                |Exact                    |Exact                              |Exact                      
`refusal` (with `reason`)                               |Restructured → text                  |Restructured → text      |Restructured → text                |Restructured → text        
`refusal` (no `reason`)                                 |**Degraded**                         |**Degraded**             |**Degraded**                       |**Degraded**               

Three rows deserve attention. The **image-bearing tool result** is what forced this entire model, and demonstrates why the union rule is right: an intersection format would have deleted a capability Claude offers natively to accommodate a protocol that lacks it. The **server-executed** rows show a capability that is exact for exactly one vendor and degrades everywhere else — the sharpest case of an asymmetry a format-conversion model cannot represent, and the one that forced ownership to be derived from the block rather than declared per protocol. The **foreign reasoning** row was Degraded in v1.1 and is corrected here: nothing leaves MPSH, since the block is retained and only the unreadable payload is shed by namespacing. Calling it a loss would make `strict` refuse every cross-provider handoff of a reasoning-model session — precisely the move this format exists to permit.

### Compensation, illustrated

A tool returns a screenshot. The canonical form is one user message containing a `tool_result` block whose nested content is `[text, image]`.

Target              |Rendering                                                                                                             
--------------------|----------------------------------------------------------------------------------------------------------------------
**Anthropic**       |One user message, `tool_result` with `content: [text block, image block]`. Exact                                      
**Chat Completions**|A `role: "tool"` message whose content is a placeholder string, **plus a synthesized user message** carrying the image

The second rendering is two messages where the conversation had one. Those two messages are **request-time output only**. What returns to MPSH is the assistant's reply — never the scaffolding that made the request legal.

### Structural adaptations: the second axis

The matrix above is block-centric. Some adaptations are not: merging consecutive same-role messages, prepending a placeholder when history opens with the assistant, and relocating the system prompt all operate on the message *sequence*.

Adaptation                               |Outcome        |Why                                                                         
-----------------------------------------|---------------|----------------------------------------------------------------------------
Move system prompt to its protocol's home|Restructured   |Placement differs; content does not                                         
Merge consecutive same-role messages     |**Compensated**|One-way. Three messages become two and export cannot know where the seam was
Prepend user placeholder                 |**Compensated**|A message that never occurred                                               
Drop empty message                       |Degraded       |Content removed to satisfy a validator                                      

The merge classification matters for conformance rather than aesthetics. Joining two user messages is not round-trippable, so declaring it Restructured makes the fixture fail permanently and read as a mapper bug. Declared Compensated, the matrix predicts the divergence and the fixture asserts it. The classification also carries the right instruction: a merged message is wire-only and must never be written back, which is what stops one provider's alternation workaround travelling to a provider that never needed it.

A useful consequence: under **strict**, a protocol requiring alternation refuses non-alternating history rather than quietly reshaping it.

### Degradation policy

Which outcomes are acceptable is a session-level policy, not a mapper decision:

Policy          |Behavior                                                                                  
----------------|------------------------------------------------------------------------------------------
**Strict**      |Refuse on anything below Restructured. Suited to agents where silent loss corrupts results
**Compensating**|Allow Compensated; refuse Degraded                                                        
**Lenient**     |Allow Degraded, recording each degraded block                                             

Degradation events are recorded as **annotations** — the same off-path metadata category defined for rankings in the branching document. They are not conversation content, must never enter the linearization path, and exist so that a session's fidelity history is auditable after the fact.

A session's annotations are a **register of content losses**, not a log of sends. An entry records that a block of the history reached a provider in degraded form, identified by `(outcome, provider, message_index, block_kind)`, and is recorded once however often that history is sent there again. Another provider losing the same block is a second entry. Outcomes that describe one request rather than the history — compensations, adaptations of the message sequence, and request options such as reasoning controls — are reported per call and not stored with the session.

---

## 8. Export: Protocol → MPSH

Every implementation must map in both directions. The export direction has obligations the import direction doesn't:

Obligation                      |Detail                                                                                                      
--------------------------------|------------------------------------------------------------------------------------------------------------
Normalize roles                 |`model`, `developer`, `tool` → canonical roles; tool results become blocks in a user message                
Mint MPSH identifiers           |Record `provider_id → mpsh_id` in binding translation state                                                 
Split fused representations     |A `data:` URI becomes raw base64 plus a media type                                                          
Un-hoist fields into blocks     |`tool_calls` field → `tool_call` blocks                                                                     
Namespace provider data         |Anything not canonically representable goes under `provider_metadata[<vendor>]`, never into canonical fields
Flag server-executed tools      |Provider-run tool calls and results marked `server_executed: true` so no client ever dispatches them        
Preserve redacted reasoning     |Reasoning that occurred but was withheld becomes `reasoning(redacted: true)`, not an omission               
Record how the turn ended       |A protocol's own stop reason is normalized onto `ending` *and* kept verbatim under `provider_metadata`      
Discard compensation scaffolding|A synthetic user message this client generated must not be re-imported as if it were real                   

That last one is only achievable if compensation is generated at map time and never round-tripped. It is the practical reason rule 2 of §1 is stated as an invariant rather than a guideline.

---

## 8a. What the Checkpoint Established

> **A record of one checkpoint, kept in its own tense.** It describes the state
> at the point all four protocols were implemented and none had been executed.
> Everything under *What remains unproven* has since been settled live. For
> where the work stands now, read `HANDOFF.md`; this section is retained
> because the *distribution* of corrections is evidence about the format, and
> that does not expire.

At that point, all four protocols were implemented and passed a shared
structural conformance suite offline. Anthropic and Gemini were
**unexecuted**: keys gate execution, not mapping.

The checkpoint existed to find out whether this format survives a protocol from
a different family. It did, without a format change — and the distribution of
corrections is the useful evidence:

Corrections found by                            |Where they landed       
------------------------------------------------|------------------------
Declaring four capability profiles              |**The capability model**
Round-tripping fixtures through mappers         |**The capability model**
Implementing the structurally divergent protocol|The mappers only        

Three corrections changed this document (ownership is per block not per
protocol; ownership does not imply a wire home; a wire home does not imply the
form can hold the payload). Gemini — the protocol most likely to break the
format — changed only mapper code.

Two decisions paid off in ways that would have been expensive to retrofit:

- **MPSH mints its own `call_id`.** Gemini's `functionCall` carries no
  identifier at all, so pairing is reconstructed from function name and
  ordering through the same translation table the other protocols use for real
  identifiers. A canonical format storing a provider id could not have done
  this.
- **`tool_result.content` as a nested block list.** One protocol expresses an
  image-bearing tool result natively and passes under strict policy; two must
  synthesize scaffolding. The same fixture exercises both, which no intersection
  format could have represented.

### What remained unproven at the checkpoint

Structural verification cannot settle behaviour at request time. Three
questions were open here and all three have since been answered live: whether a
`thinking` block lacking a signature is rejected (it is — see
`docs/protocols/ANTHROPIC.md`), whether Gemini's `functionResponse` accepts
inline binary, and whether `reasoning_content` is accepted by the servers that
implement it (`docs/servers/OLLAMA.md` — it is spelled `reasoning` there, which
is how the reader's assumption was caught).

Export also handled **requests only** at this point. Response-shaped export,
which a live handoff needs, was unbuilt and is now built.

The lesson worth keeping is the shape of the gap rather than its contents: a
green structural suite says nothing about what a server will accept, and each
of these was settled by one recording against a real endpoint.

---

## 9. Conformance

**Round-trip fidelity**: an MPSH conversation mapped to a protocol and exported back must reproduce the original exactly — *except* where the capability matrix declares the mapping Compensated or Degraded, in which case the divergence must match what the matrix predicts.

This is stronger than the plan's original formulation. A round-trip failure is now one of three things, and naming which is mandatory:

Failure                  |Meaning                            |Action                                   
-------------------------|-----------------------------------|-----------------------------------------
Mapping bug              |Implementation error               |Fix the mapper                           
Undeclared capability gap|Matrix is wrong                    |Update the matrix                        
Genuine MPSH gap         |Format can't express something real|**Format change** — expensive, deliberate

Fixture set, extending the plan's:

Fixture                                                                |Targets                                                               
-----------------------------------------------------------------------|----------------------------------------------------------------------
Single user turn; multi-turn alternating                               |Baseline                                                              
System prompt present / absent                                         |Placement rules                                                       
Consecutive same-role; assistant-first                                 |Anthropic's alternation and first-user rules                          
Single vs. multiple text blocks                                        |Shorthand handling; Gemini's lack of it                               
Text + image in one user message                                       |Content-block path                                                    
Tool call → text result                                                |Field-vs-block hoisting, ID translation                               
**Tool call → result containing an image**                             |Compensation; the synthetic message must not round-trip               
**Server-executed tool call + result**                                 |Never dispatched; degrades to text on providers without the capability
Audio with transcript / without                                        |Degrade vs. refuse                                                    
Reasoning with text / redacted / with provider payload                 |Structural retention; namespaced payload dropped cross-provider       
Block carrying `provider_metadata` for a *different* provider          |Must be ignored, not misread                                          
Unsupported media type within a supported kind                         |Per-MIME capability, not per-kind                                     
Reference payload                                                      |Materialization at map time                                           
Empty / whitespace-only message                                        |Divergent provider handling                                           
**Refusal block with and without `reason`**                            |Restructured vs. Degraded                                             
**Consecutive same-role messages, alternation-requiring profile**      |Must assert the *predicted* Compensated divergence, not fidelity      
**Reasoning under each retention mode, with an open tool-calling turn**|Turn segmentation; the open turn is never trimmed                     

All structural. No API key, no model, no network.

---

## 10. Checklist

- [ ] Roles canonical; no provider spellings stored
- [ ] Content always a list
- [ ] Tool calls and results are **blocks**, not message roles or fields
- [ ] `tool_result.content` is a nested block list, not a string
- [ ] `tool_result` carries `exception` distinct from `is_error`
- [ ] `server_executed` on both `tool_call` and `tool_result`; never dispatched by the client
- [ ] MPSH mints its own `call_id`; provider IDs in binding translation state
- [ ] `provider_metadata` available on every block and message, keyed by **vendor namespace** — not protocol, not endpoint
- [ ] Ownership of `server_executed` and `reasoning` derived from the block's metadata, never declared per protocol
- [ ] Reasoning retained structurally, including `redacted` with no text
- [ ] Binary payloads support inline and reference forms
- [ ] Raw base64 + separate media type; no `data:` URIs in storage
- [ ] `text_fallback` on every binary block, and excluded from round-trip comparison
- [ ] Capability declared **per media type**, not per block kind
- [ ] Capability matrix declared per implementation, verified against live docs
- [ ] Compensation synthesized at map time, never written back
- [ ] Degradation recorded as annotations; refusal is a real outcome
- [ ] Foreign reasoning is Restructured, not Degraded, in a tool loop as anywhere
- [ ] Refusal carries its reason as text where there is no refusal channel
- [ ] Structural adaptations classified; merge and placeholder are Compensated
- [ ] Reasoning retention offered as a playback preference, counted and not annotated
- [ ] `ending` set from the protocol's stop reason on export, and from transport observation by the client
- [ ] `ending` archived, and excluded from round-trip comparison
- [ ] No session left holding a tool call without its result
- [ ] Round-trip conformance distinguishes bug / matrix error / format gap

---

**Document Version**: 1.10

**Last Updated**: 2026-12-19

**Changes from 1.9**: The mid-tool-call refusal is withdrawn. Recordings against four Claude models found none that rejects a tool loop without its reasoning, Anthropic's documentation notwithstanding, so reasoning a target cannot replay is lost in a tool loop as anywhere else. The format is unchanged.

**Changes from 1.8**: The mid-tool-call refusal becomes a property of the target, declared by its profile: reasoning a target cannot replay in a tool loop is Refused only where that target requires it, which is Anthropic while thinking is on. Elsewhere it is lost as in any other position. The format is unchanged.

**Changes from 1.7**: §7's ownership rule gains a condition: reasoning from a model that binds it to itself is Restructured, and annotated, on any other model, read from the message's existing `provenance.model`. The format is unchanged.

**Changes from 1.6**: Adds `ending` to the message envelope — the first concern
to come back through the door §3a leaves open, and the section argues why it is
a property of the conversation rather than of a request. Records that it must be
settable rather than derived, since one of its four causes has no vendor field
to derive from; that it sits outside round-trip identity on `text_fallback`'s
terms; and the repair obligation it carries.

**Changes from 1.5**: Adds §8a recording what the checkpoint established — four protocols implemented, the format unchanged by the structurally divergent one, and which decisions paid off — together with what structural verification leaves unproven.

**Changes from 1.4**: `text_fallback` placed outside round-trip identity, on the grounds that it is an instruction to future mappings rather than conversation content — the same category as `provider_metadata`. Where it is used, the Degraded outcome already records the loss.

**Changes from 1.3**: Capability restated as a chain of three conditions rather than one predicate per protocol, after implementation found the same flattening error three times. Adds the wire-form axis (Block / Item / Field / None) governing what a declared capability can actually hold, and the consequence that redacted reasoning degrades against a text-only field. Notes that one protocol may need two profiles.

**Changes from 1.2**: Corrections arising from implementing the capability model. `provider_metadata` is keyed by **vendor namespace**, defined in §4 against protocol and provider-instance identity. Ownership of `server_executed` and `reasoning` moved out of the per-protocol matrix into a derived rule (§7), since it is a property of a block seen from a protocol rather than of the protocol. Matrix rows split accordingly.

**Changes from 1.1**: Four rulings from Phase 0 implementation review. Foreign `reasoning` corrected from Degraded to Restructured, with Refused reserved for the mid-tool-call position. `refusal` given explicit outcomes: Restructured with a reason, Degraded without. Structural adaptations added as a second axis, classifying message merges and placeholders as Compensated. Reasoning retention introduced as a playback preference distinct from capability, with turn segmentation defined and the model-catalog question recorded as open. Three fixtures added.

**Changes from 1.0**: Portability class replaced by namespaced `provider_metadata`. Added `server_executed`, `redacted` reasoning, `tool_result.exception`. Capability granularity moved to per-media-type. Prior-art evidence added for the loss-visibility rule.
