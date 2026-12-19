# Development of Liaison

For contributors, human and AI. It covers **how the shard is built and how to
extend it** — the layering, the conventions, the invariants a change must not
break, and the procedure for adding a protocol.

It deliberately does **not** restate design rationale. That lives in the design
documents under `docs/`, which are the specification; where this document and
`docs/MPSH_SPECIFICATION.md` disagree, the specification wins.

## Where things are written down

Five kinds of content, separated by how often they change. The separation is the
point: interleaving them is how a development document becomes unreadable, since
nobody can tell which paragraphs are still true.

Document                                   |Changes                     |Holds                                                    
-------------------------------------------|----------------------------|---------------------------------------------------------
`docs/MPSH_SPECIFICATION.md` and companions|Rarely; a change is an event|Why MPSH is shaped this way                              
`DEVELOPMENT.md` (this file)               |Slowly                      |Layering, conventions, invariants, how to add a protocol 
`docs/protocols/<name>.md`                 |Per mapper                  |One protocol's declaration, gotchas, compensations       
`docs/STREAMING_DESIGN.md` and companions  |Per feature                 |Why one subsystem is shaped this way, decided before code
`HANDOFF.md`                               |When a phase completes      |Where the work stands, what is next, how to work here    
`SCOPE.md`                                 |Fast; shrinks               |What is outstanding                                      

`HANDOFF.md` and `SCOPE.md` are the pair most likely to drift into each other.
The division: HANDOFF *names* the next pieces and points at SCOPE for their
detail. If an edit to HANDOFF starts restating SCOPE's entries, it is drifting —
and a stale orientation document is worse than none, which is why its state
section is kept short and factual enough to check against reality in seconds.

**The test for this file**: if a paragraph would need editing when a fifth
protocol arrives, it belongs in a protocol document instead.

## Getting started

Command         |Description                                                
----------------|-----------------------------------------------------------
`ops up`        |Sets everything up, including `crystal` via `apt` or `brew`
`ops lint`      |Run `ameba`                                                
`ops test_specs`|Run the specs                                              
`ops test`      |Specs, a build of the samples, and the linter              

Requires [`ops`](https://github.com/nickthecook/crops), via `gem install ops_team`
or `brew tap nickthecook/crops && brew install ops`.

**Tests never touch the network.** Conformance is structural: no API key and no
running model. Live specs replay recorded transcripts; see *Live specs*.

## What this shard is for

One sentence, because every decision below serves it: **a session started with
one provider can be exported and resumed with a different one.**

Portability is not a feature among features. Any change that trades it for
convenience is the wrong change, however much nicer the resulting API looks.

**Capture as much as each API will return, by default.** A session can only be
resumed with what was captured, and what an API leaves out of a reply cannot
be asked for afterwards. Where a vendor's default withholds content, reasoning
text above all, liaison asks for it, and a caller may decline it at the cost
of fidelity when the session is continued. Three limits keep this honest:

- **The most an API returns is not everything.** Reasoning comes back as a
  summary at best; the full thinking lives in an encrypted payload only its
  issuer can read. Across vendors the summary is all that travels.
- **The price of declining is fidelity, not money.** Vendors bill withheld and
  returned reasoning alike; what returning it costs is latency to the first
  streamed token, and the size of what is stored.
- **Capturing is not showing.** Whether reasoning is displayed belongs to the
  application, as `ReasoningRetention` governs replay and not display. What a
  capture default does change is what is stored, which a caller with privacy
  constraints should know.

Gemini's `includeThoughts` was the first application, before the rule was
written down; `SCOPE.md` tracks where it is not yet met.

## Layering

```mermaid
flowchart TB
    subgraph MPSH["mpsh/ — canonical, knows nothing of HTTP or providers"]
        S["Session<br/>system_prompt + messages + annotations"]
        M["Message<br/>role: user | assistant"]
        B["Block union<br/>text · image · audio · document<br/>tool_call · tool_result · reasoning · refusal"]
        P["Payload<br/>inline base64 | reference"]
        T["CallIdTable<br/>mpsh_id ↔ provider_id"]
        S --> M --> B --> P
    end

    subgraph CAP["capability/ — depends on mpsh, never the reverse"]
        PR["Profile<br/>per-media-type declaration"]
        R["Resolver<br/>one algorithm, four declarations"]
        ST["Structural<br/>sequence-level adaptations"]
        PO["Policy · Report · RefusedError"]
        RC["ReasoningControl<br/>request-option axis"]
        CT["Catalog<br/>resolves a model-keyed unit"]
        PR --> R
        PR --> ST
        PR --> RC
        CT --> PR
        R --> PO
        ST --> PO
        RC --> PO
    end

    subgraph PROTO["protocol/ — one directory per protocol"]
        C1["chat_completions"]
        C2["responses"]
        C3["anthropic"]
        C4["gemini"]
        W["each: capabilities · wire/request<br/>wire/response · mapper · export · stream"]
    end

    subgraph STREAM["streaming/ — the shared vocabulary of a streamed turn"]
        SSE["Sse<br/>bytes → frames"]
        AS["Assembler<br/>frames → reply"]
        EV["Event union<br/>text · reasoning · tool_call_started<br/>annotation · provider"]
        TU["Turn<br/>cooperative stop"]
        SSE --> AS --> EV
    end

    subgraph LIVE["the live layer — the only part that touches a network"]
        SV["Server<br/>deployment · connection · status→error"]
        PV["Provider<br/>server + protocol + vendor"]
        AD["Adapter<br/>path · headers · prepare/read"]
        CL["Client<br/>send → (Message, Report)"]
        OP["Options<br/>tools · output cap · reasoning"]
        SV --> PV --> AD --> CL
        OP --> AD
    end

    subgraph TOOLS["tool execution — caller-facing, independent of the live layer"]
        TB["Toolbox · Function<br/>declarations out, results back"]
    end

    AS -.exports through.-> PROTO
    CL -.drives.-> SSE
    TU -.answers.-> CL
    TB -.declares through.-> OP
    TB -.answers calls in.-> S

    B -.consumed by.-> R
    R -.governs.-> PROTO
    T -.owned by.-> PROTO
    PROTO -.exports back to.-> S
    PROTO -.driven by.-> AD

    classDef built stroke:#2e7d32,stroke-width:3px
    class S,M,B,P,T,PR,R,ST,PO,RC,CT,C1,C2,C3,C4,W,SV,PV,AD,CL,OP,SSE,AS,EV,TU,TB built
```

```
src/liaison/
  mpsh/         canonical types — knows nothing of HTTP or any provider
  capability/   outcomes, profiles, policy — depends on mpsh, never the reverse
  protocol/     errors.cr, arguments.cr, then one directory per protocol:
                  capabilities.cr   declared Profile
                  wire/request.cr   serialize-only — what we build
                  wire/response.cr  parse-only — what we read
                  mapper.cr         MPSH → request
                  export.cr         request or response → MPSH
                  stream.cr         frames → a reply: the protocol's assembler
  streaming/    the streamed turn's vocabulary — depends on mpsh only:
                  sse.cr        frame the byte stream, protocol-agnostic
                  assembler.cr  the abstract assembler each protocol implements
                  event.cr      the closed union a caller may watch
                  turn.cr       the handle a caller stops a turn with
  adapters/     path, headers, prepare/read — one file per protocol adapter:
                  adapter.cr              the abstract base every adapter models on
                  <protocol>.cr           a protocol's own adapter
                  <deployment>/<protocol>.cr  a deployment amending one — Azure's two
  server.cr     one deployment: host, credential, connection, status errors
  provider.cr   a server speaking one protocol, plus its vendor claim
  client.cr     send(session, model) → (Message, Report)
  options.cr    tools, output cap, reasoning — per call, never stored
  reasoning.cr  the caller's reasoning request: a rung, a budget, or off
  function.cr   a tool the caller can declare and run
  toolbox.cr    runs a reply's calls, returns their results
```

`server.cr`, `provider.cr`, `client.cr`, `options.cr`, `reasoning.cr`,
`function.cr` and `toolbox.cr` stay flat files, because a directory here *is* a
namespace and none of these wants one yet. `adapters/` did, once there were enough concrete adapters to
share a vocabulary — six, two of them a deployment amending a protocol rather
than declaring one — which is the condition worth watching for in whatever's
still flat above. Group when it's met, not before.

Two structural rules, both absolute:

1. **Nothing under `mpsh/` may know that HTTP or any provider exists.**
2. **Storage form is never wire form.** No canonical type serializes into a
   request body. They carry no serialization identity at all — no
   `JSON::Serializable` under `mpsh/` — so nobody can hand one to an HTTP client
   by accident. Persistence is an explicit Archive beside the types.

Rule 2 is the failure that makes a client un-portable, and it has been made
before: once storage form is wire form, there is no mapping layer, and therefore
nothing to make portable.

Note the asymmetry it produces in `wire/`. A request is something this shard
*builds*, so `request.cr` is serialize-only; a response is something it *reads*,
so `response.cr` is parse-only. One direction per file, because the two fail in
different ways and mixing them invites a request type to grow a reader nobody
needs.

### One connection per server, read to its end

A `Server` holds one keep-alive connection, shared by every `Provider` on it.
So a response body left part-read is not that call's problem: the next request
on the connection, possibly through another `Provider`, reads the remainder as
its own response and fails there, on the wrong call. The stdlib does not
prevent this. Closing a body IO does not skip to its end, and the socket closes
only when the response is not keep-alive.

The rule for anything on `Server` that reads a body: **read it to its end, or
close the connection.** `post` reads every body whole. `stream` is the method
that can stop early, and closes in an `ensure` unless the body was drained:

```mermaid
flowchart TD
    start([Server#stream]) --> status{{2xx?}}
    status -- no --> errbody[Read error body to end] --> raiseT[Raise TransportError]
    status -- yes --> frame[Read next frame]
    frame --> eof{{Body ended?}}
    eof -- yes --> keep([Keep connection])
    eof -- no --> callblk[Call block]
    callblk --> outcome{{Block returned?}}
    outcome -- true --> frame
    outcome -- false --> close([Close connection])
    outcome -- raised --> close
    frame -. reader raised .-> close
    raiseT --> keep

    classDef open stroke:#2e7d32,stroke-width:3px
    classDef shut stroke:#c62828,stroke-width:3px
    class keep open
    class close shut
```

A raise is the exit worth remembering. The caller's event handler raises, and
so does an assembler rejecting a frame. Both arrive inside `stream`'s block.

## Three identities, kept apart

The distinction that the live layer exists to preserve, and the one most likely
to be collapsed by a well-meaning simplification:

Axis    |Question                                    |Where it lives             
--------|--------------------------------------------|---------------------------
Protocol|Which wire shape?                           |`Capability::Profile`      
Server  |Which deployment?                           |`Server`                   
Vendor  |Whose opaque data does this endpoint honour?|`Provider` → `metadata_key`
Model   |Which capabilities within a protocol?       |`Capability::Catalog`      

Ollama forces them apart: one server, three protocols, none of them its own
vendor. A gateway forces them apart the other way — OpenRouter fronting Claude
is `server: openrouter, vendor: anthropic`, and the opaque data really does
replay.

The fourth identity is now open one axis wide. Two protocols spell reasoning
control in two units and reject being handed both, and which unit a deployment
wants is a fact about the model — so `Capability::Catalog` resolves it per call,
by narrowing the same `Profile` rather than by adding a decision path. Any
further axis should look like that or it is probably wrong.

`Provider` narrows a `Profile` when server and vendor disagree, by reassigning
`metadata_key` so `Resolver#own?` stops recognising foreign opaque data.
**Narrowing only.** A misconfigured provider can degrade, never fabricate a
capability the wire lacks. The default is pessimistic and falls out of comparing
names rather than needing a flag, because the two errors are not symmetric:
wrongly optimistic replays a signature a real endpoint rejects and breaks the
turn, while wrongly pessimistic costs fidelity that is recorded and
recoverable.

**The reasoning unit is a deliberate exception**, and the exception is argued
rather than assumed: its budget-only models are a closed, shrinking set, so an
unknown model is far likelier to be new than ancient and the optimistic default
is right by construction. Where no such argument holds, the pessimistic default
stands.

**Tool-call signatures are optimistic too, by a different argument.**
`Catalog::SIGNED_TOOL_CALLS` lists the *new* behaviour, so an unlisted model is
likelier to need an entry than not, and a stale table fails open. It stays
optimistic because the two errors differ in reach: a missing entry is a 400 that
names the missing field and is fixed by one line, while a wrong entry silently
degrades every tool call sent to a model that never needed it. A loud failure on
one new model beats a quiet one on every old model. For the same reason, entries
are only spellings this repository has used or seen named by the API.

**Catalog entries are exact strings, never patterns.** Model names arrive as bare
API names, Ollama tags (`gemma4:26b-mxfp8`) and Bedrock identifiers
(`anthropic.claude-sonnet-4-20250514-v1:0`), and a pattern over them misfires
silently. An unlisted spelling gets the default. Where that is wrong,
`Provider`'s `reasoning_unit:` overrides it, which a deployment name carrying no
model identity, such as Azure's, requires.

**Reasoning retention is not a catalog axis, though it is keyed on the model.**
`ReasoningRetention::CompletedTurns` exists because one model family asks that
past reasoning be dropped once a turn closes, yet it stays a preference the
caller supplies per call. `Catalog` holds hard protocol facts: get one wrong and
the request is rejected, and the vendor's API is the authority. Retention is a
soft preference: get it wrong and the answers are merely worse, the source is a
model card, and two operators may reasonably disagree. So it belongs in an
application's configuration, where adding a model needs no release of this
shard.

## Conventions

**Layering is expressed with modules and `abstract def`.** Crystal has no
interfaces; a module declaring abstract methods is the closest construct that
both shares implementation and is checked at include time. Applied consistently:
`ProviderScoped`, `BlockRole`, `BinaryBlock`. Do not introduce a parallel
mechanism.

**The block catalog is a closed union, not a class hierarchy.** `MPSH::Block` is
`alias`ed over the eight block classes, which gives mappers
`case block; in TextBlock` with compiler-enforced exhaustiveness. This is the
only guard against a mapper silently forgetting a block kind, and it is why no
block has a common superclass. Adding a block kind therefore breaks every mapper
until each says what it does — as intended.

**`tool_result.content` is a nested block list, not a flat string.** Prior art
in Python uses a flat `output : String` plus an `attachments` sidecar —
simpler, but cannot express interleaved content and needs assembly when
mapping to Anthropic, whose own `tool_result` takes nested blocks natively.
Revisit only on evidence the recursive type is awkward in Crystal, with
specifics; quietly flattening it is the failure mode to avoid, since it makes
image-returning tools unrepresentable even for providers that support them
natively.

**Provider-specific data is namespaced, never special-cased.** Anything a
provider needs echoed back but nobody else can read goes under
`provider_metadata["<vendor>"]`, keyed by the profile's `metadata_key`. A mapper
reads only its own key, so
cross-provider drop happens with no drop logic to write or forget. Never add a
canonical field for one provider's bookkeeping.

**Identifiers are minted by MPSH.** Provider IDs live in `CallIdTable`, never in
canonical content. One provider pairs tool calls to results by name and ordering
with no ID at all, so a stored ID from elsewhere cannot supply what its mapper
needs.

**Store the strict form; synthesize the fused one at map time.** Raw base64 plus
a separate media type, never a `data:` URI. Structured tool-call arguments,
never a JSON string. The rule generalises: serialising is concatenation, parsing
is the direction that fails.

## The capability model

The single idea worth internalising: **mapping between protocols is capability
adaptation, not format conversion.** Protocols differ in what they can express,
not merely in how they arrange it.

Every block resolves to exactly one of five outcomes. Read them as *who gets
woken up*, not as descriptions:

Outcome       |Means                                     |Silent?                                
--------------|------------------------------------------|---------------------------------------
`Exact`       |Native support                            |Yes                                    
`Restructured`|Same information, different shape         |Yes                                    
`Compensated` |Meaning preserved by synthesizing messages|**Synthesized content is never stored**
`Degraded`    |Information lost, substitute used         |Annotated                              
`Refused`     |Cannot map                                |Raises; nothing sent                   

`Outcome` is ordered by fidelity, so a degradation policy is a comparison rather
than a table. Resolution starts from the block's kind:

```mermaid
---
config:
  layout: elk
---
flowchart TD
    A["Block + Profile + nesting"] --> K{{"Kind?"}}

    K -->|text| X1["Exact"]
    K -->|refusal| RC{{"Refusal channel?"}}
    K -->|reasoning| RS["Reasoning, below"]
    K -->|tool call / tool result| TL["Tools, below"]
    K -->|image / audio / document| BN["Binary, below"]

    RC -->|yes| X2["Exact"]
    RC -->|no| RT{{"Has a reason?"}}
    RT -->|yes| X3["Restructured<br/>carried as text"]
    RT -->|no| X4["Degraded"]

    X1 & X2 & X3 & X4 & RS & TL & BN --> POL{{"Policy permits?"}}
    POL -->|yes| OUT["Map; annotate if lossy or synthesized"]
    POL -->|no| ERR["RefusedError, nothing sent"]

    classDef refused stroke:#c62828,stroke-width:3px
    class ERR refused
```

Reasoning is the branch where ownership matters. Every path that cannot carry
the block ends the same way: `Degraded`, or `Refused` in an open tool loop on a
target that requires the reasoning replayed there (`tool_loop_reasoning_required`,
Anthropic while thinking is on).

```mermaid
---
config:
  layout: elk
---
flowchart TD
    R["Reasoning block"] --> NONE{{"Profile has nowhere<br/>to put reasoning?"}}
    NONE -->|yes| LOST["Cannot carry"]
    NONE -->|no| SIG{{"Signature required<br/>and none from this vendor?"}}
    SIG -->|yes| LOST
    SIG -->|no| RED{{"Redacted, no text,<br/>and a text-only field?"}}
    RED -->|yes| LOST
    RED -->|no| OWN{{"Own metadata,<br/>or none at all?"}}
    OWN -->|yes| X1["Exact"]
    OWN -->|no| MID1{{"Mid tool call, and<br/>the target requires it?"}}
    MID1 -->|no| X2["Restructured<br/>payload shed by namespacing"]
    MID1 -->|yes| X5["Refused"]

    LOST --> MID2{{"Mid tool call, and<br/>the target requires it?"}}
    MID2 -->|no| X4["Degraded"]
    MID2 -->|yes| X5

    classDef refused stroke:#c62828,stroke-width:3px
    class X5 refused
```

Tool calls and results:

```mermaid
---
config:
  layout: elk
---
flowchart TD
    C["Tool call"] --> CN{{"Profile has<br/>tool calls?"}}
    CN -->|no| CR["Refused"]
    CN -->|yes| CS{{"Server-executed?"}}
    CS -->|yes| CO{{"Profile has server tools<br/>and the call is its own?"}}
    CO -->|yes| CX["Exact"]
    CO -->|no| CD["Degraded"]
    CS -->|no| CG{{"Signature required<br/>and none from this vendor?"}}
    CG -->|yes| CD
    CG -->|no| CF{{"Native block form?"}}
    CF -->|yes| CX
    CF -->|no| CH["Restructured<br/>hoisted to a field or item"]

    T["Tool result"] --> TN{{"Profile has<br/>tool results?"}}
    TN -->|no| TR["Refused"]
    TN -->|yes| TS{{"Server-executed and<br/>not the profile's own?"}}
    TS -->|yes| TD["Degraded"]
    TS -->|no| TW["Worst of: Exact for block results,<br/>else Restructured, and each nested<br/>block resolved inside a tool result"]

    classDef refused stroke:#c62828,stroke-width:3px
    class CR,TR refused
```

Binary blocks, where the compensation carrier comes in:

```mermaid
---
config:
  layout: elk
---
flowchart TD
    B["Image, audio or document"] --> MT{{"Media type accepted<br/>and a binary form?"}}
    MT -->|no| FB{{"text_fallback?"}}
    MT -->|yes| NEST{{"Inside a tool result?"}}
    NEST -->|no| FORM{{"Binary form?"}}
    FORM -->|native| X1["Exact"]
    FORM -->|data URI| X2["Restructured"]
    NEST -->|yes| TRB{{"Tool results take<br/>nested blocks?"}}
    TRB -->|yes| FORM
    TRB -->|no| SYN{{"Can synthesize<br/>a user message?"}}
    SYN -->|yes| X3["Compensated<br/>placeholder + synthetic message<br/><i>never stored</i>"]
    SYN -->|no| FB
    FB -->|present| X4["Degraded<br/>fallback text sent"]
    FB -->|absent| X5["Refused"]

    classDef compensated stroke:#ef6c00,stroke-width:3px
    classDef refused stroke:#c62828,stroke-width:3px
    class X3 compensated
    class X5 refused
```

**The matrix is derived, not written.** Each protocol declares a `Profile`; the
shared `Resolver` turns declaration plus block plus nesting into an outcome. Four
hand-written tables would be four places to forget the same rule, and the matrix
a caller queries would drift from the branch a mapper takes. When a protocol
behaves unexpectedly, fix its `Profile` — not the resolver, unless the rule
itself is wrong for everyone.

There is deliberately no separate `UNSUPPORTED.md`: the matrix above *is* that
document, in a better form. Queryable at runtime, expressed per media type
rather than per feature, and incapable of drifting from what a mapper actually
does, which a hand-maintained prose version would not survive one phase.

**Capability is declared per media type, not per block kind.** "Supports images"
is too coarse for a model that takes PNG but not WEBP.

### The compensation carrier, both directions

`Compensated` is the one outcome above whose machinery outlives the block it
was decided for. The resolver says a tool result's image cannot travel where it
stands; getting it to the wire and home again is a *sequence*-level job, and it
is the same job on three protocols. `Capability::Carrier` owns it — see its
doc comments for the rules, and `spec/capability/carrier_spec.cr` for what is
pinned.

```mermaid
---
config:
  layout: elk
---
flowchart TD
    subgraph OUT["Map: MPSH to wire"]
      A["tool_result:<br/>text + image"] --> B["text stays,<br/>marker left in place"]
      A --> C["image buffered"]
      C --> D{{"next item?"}}
      D -->|another tool result| C
      D -->|user turn, model turn,<br/>or end of request| E["flush:<br/>carrier emitted"]
    end

    E --> W["wire: tool result,<br/>tool result, carrier"]

    subgraph BACK["Export: wire to MPSH"]
      W --> F["split:<br/>markers become blocks"]
      F --> G{{"carrier?<br/>synthetic, markers open,<br/>no text of its own"}}
      G -->|yes| H["absorb:<br/>image returns to its marker"]
      G -->|no| I["a genuine user turn"]
    end

    H --> J["tool_result:<br/>text + image, as it began"]

    classDef rule stroke:#ef6c00,stroke-width:3px
    classDef done stroke:#2e7d32,stroke-width:3px
    class D,G rule
    class J done
```

Three things in that picture cost somebody a bug.

**The flush point is anything that is not a tool result** — a user turn, a model
turn, or the end of the request — not merely a user turn. Strict servers,
Azure's OpenAI endpoint among them, reject scaffolding wedged between the tool
messages answering one assistant turn, so the carrier waits; but waiting *past*
the model's reply puts it beyond the results it belongs to, where export can no
longer pair them. The Gemini mapper flushed only before user messages and
produced two divergences from that one missing case.

**Deciding a message is a carrier is a guess, narrowed three ways.** The
`synthetic` flag is decisive and exists only within one process — a session
read back from JSON has none. Then a marker still open above, which is our own
constant. Then the message having no text of its own. A person genuinely
sending a photograph straight after a tool result is indistinguishable from
scaffolding, and always will be.

**Markers are addressed by position, not counted.** Each part is written to the
slot its own marker occupies, so a part the target cannot express spends its
slot and leaves that marker standing where it belongs. Counting markers and
filling the first one still open agrees with this only while every part
converts, which is how the two quietly disagreed for three implementations.


Annotations are a category borrowed from `docs/PSR_BRANCHING_AND_SCATTER_GATHER.md`,
which is otherwise deferred: never on the linearization path, never sent to a
provider, and archived with a session that holds them. Each call's annotations
arrive in its `Report`, and `Client#send` copies the content losses among them
onto the session it was handed, through `Report#annotate`.

**The session holds a register, not a log.** `Client` re-maps the whole history
on every send, so a block degraded once is degraded again on every later turn to
the same provider; copying every report would fill the session with the same
loss once per turn. So only `Degraded` outcomes carrying a `message_index` are
copied, each identified by outcome, provider, message index and block kind, and
the session keeps as many of each as the largest single report held. Counting
rather than testing presence matters: blocks nested in a tool result share their
message's index, and two degraded images there must stay two. Compensations,
sequence adaptations and request options stay in the `Report`, since they
describe one request rather than the history. `message_index` is a sound key
because nothing in this shard edits a session's history, only appends to it; a
caller who rewrites history takes on renumbering the annotations with it.

**Annotations record loss the caller did not ask for.** Requested trimming — for
instance `ReasoningRetention` — is counted, not annotated. Mixing the two makes
the channel worthless, since a reader can no longer tell damage from choice.

The same principle is why a **Restructured** request option is never
annotated. `Report` files an annotation only for Degraded, Refused and
Compensated, so a caller whose reasoning rung became a token budget learns it
from `report.worst` moving off `Exact` and nowhere else — annotating
Restructured would make the channel mean "something was translated" rather
than "something was lost." `Resolver` returns Restructured from five places
and the mappers record it at two dozen sites; a long session would annotate
roughly in proportion to its length, and the `reasoning_dropped` counter
exists precisely to keep that noise out. The pre-request answer is better
placed anyway: `provider.profile(model)` reports the unit *before* the call.

**Refusal is a real outcome.** The alternative to explicit outcomes is not
refusal; it is silence, and silence is a model answering confidently about
content it never received. This is not hypothetical: a widely used Python
multi-provider client stores tool-result images faithfully and then discards them
in both of its OpenAI mappers, with no error and no record, because its
capability model had only one outcome and the case had nowhere to go.

## How an agent uses this shard

Two models were considered, and the difference is not stylistic.

**Model A** — the provider owns the session, MPSH is an export format used at
save points. **Model B** — MPSH *is* the working state, and a request is built
from it every turn.

**Model B is the design.** Every protocol here is used statelessly, so the full
history crosses the wire each turn; a provider-held copy buys nothing and is
a second copy in a lossier format. Under Model A a session is portable
*sometimes*, at save points. Under Model B it is portable at every turn, because
the canonical form is never stale. `Mapper#map` already takes a whole session
and returns a request, which is Model B's per-turn operation.

Statefulness, where a protocol offers it, does not change this: a server-side
handle is a disposable optimization over an authoritative local record, and the
moment a session moves to another vendor the handle is worthless.

### The turn loop belongs to the caller

`send` performs **one request**: one exchange, one reply. It does not loop, does
not dispatch tools, and does not decide whether a turn is finished. That keeps
the client a translator.

```crystal
loop do
  reply, report = client.send(session, model) { |event, turn| present(event) }
  session << (MPSH::Repair.repaired(reply) || break)

  calls = reply.content.select(MPSH::ToolCallBlock).reject(&.server_executed?)
  break if calls.empty?

  results = calls.map { |call| dispatch(call) }
  session << MPSH::Message.new(MPSH::Role::User, results)
end
```

Five details there are load-bearing:

- **Tool calls are read off the reply, not accumulated from events.** The reply
  is the authoritative record; the event stream is not. This also removes any
  need for the caller to know that "the block returned" means "all calls have
  arrived".
- **`reject(&.server_executed?)`** — a provider-run call arrives already
  complete. Dispatching one means running a tool you do not have. This is the
  one line where an error is a correctness bug rather than a fidelity one.
- **All results go in one message.** Parallel calls answering one assistant turn
  *are* one turn, which is why the mappers defer carriers and the exporters
  collapse adjacent results. Separate messages would round-trip as one anyway.
- **No finish reason is consulted.** "Are there client-executed tool calls in
  the reply" is the whole condition.
- **A cut reply is repaired before it is kept.** A stopped or interrupted turn
  comes back with `ending` set and may hold calls that never finished planning;
  `MPSH::Repair.repaired` drops them, and returns `nil` when nothing else is
  left. `Toolbox#dispatch` repairs before it runs anything, too.

### Events are presentation; the session is state

Do not conflate them. Text arriving in three chunks is three events and one
`TextBlock`. Reasoning may be several events and one block, or a block with no
events at all. The stream describes what happened over time; the session records
what the turn contained.

The event type is a **closed union**, like `Block`, so `case ... in` is
compiler-checked and a new event kind breaks every consumer until each says what
it does. Never a stringly-typed tuple — that trap has been hit before, and it
makes every consumer re-parse.

Two consequences worth stating:

- **A terminal event carries no meaning.** Whether the model stopped or wants a
  tool is a fact about the reply, not the stream. Encoding it in an event tempts
  callers to branch on the thing that is not authoritative.
- **Degradation is an event.** Annotations reach the caller live rather than
  only post-hoc in the `Report`, which suits the loudness this design insists
  on.

Provider-specific values with no canonical equivalent travel as a namespaced
event variant carrying vendor plus `MPSH::Object` — the same namespacing as
`provider_metadata`.

### API shape

- `send` returns `(MPSH::Message, Capability::Report)`. The session stays the
  caller's; the client never owns it, because a client-owned session is Model A
  by another route.
- Degradation policy is set on the client, with an optional per-call override.
- The event block is optional. Without it the same pair is returned, minus
  progress.

## Adding a protocol

Expect the second protocol in a *family* to teach you nothing. Two OpenAI-shaped
protocols differ in surface — `messages` vs. `input`, `choices[]` vs. `output[]`
— while sharing every underlying assumption. The first real test of the
abstraction is the first protocol from a different family.

1. **Declare a `Capability::Profile`.** Accepted media types per kind, binary
   form, tool call and result forms, structural rules. Verify against current
   provider documentation, not memory — capabilities drift faster than protocol
   shapes.

   A `Profile` describes a **protocol**, never an endpoint: Ollama, LM Studio
   and vLLM all speak Chat Completions and share one profile. Its
   `metadata_key` names the **vendor** whose opaque data can be replayed, which
   is a different identity again — both OpenAI protocols declare `openai`,
   because an encrypted reasoning item issued over one is readable over the
   other.

   Two things are *not* declarable here. Whether a server-executed tool or a
   reasoning item belongs to the target is a property of the block, derived from
   its `provider_metadata` by `Resolver#own?`. A profile only says whether the
   protocol has the concept at all — necessary, not sufficient.
2. **Write the map direction.** MPSH view in, request body out. Every outcome
   goes through `Report#record`; that is where policy is enforced, and where a
   mapper that wants to lose something has to say so.

   If the protocol cannot carry non-text content inside a tool result, do
   **not** write the compensation carrier again. `Capability::Carrier.flush`
   holds the rule and the flush points; the mapper supplies only the message
   shape it spells a carrier with. Three hand-written copies produced three
   phrasings and one bug.
3. **Write the response reader.** `wire/response.cr`, parse-only, tolerant of
   unknown fields — providers add them constantly and a strict reader breaks on
   every vendor tweak. Only an absent top-level envelope raises. Note which
   arrays are *alternatives* (`choices`, `candidates` — take index 0, we never
   ask for more than one) and which are the reply's own parts (`output`,
   Anthropic's `content` — walk them entire).

   Tool-call arguments are the exception to tolerance. Hand export the value
   the wire carried as JSON text, whatever its type, and never substitute
   `{}` for one that is present: a default here becomes a tool run on
   arguments the model never sent. Only what an *absent* field means is the
   reader's call (Gemini omits empty fields, so absent `args` is none).
4. **Write the export direction.** Response in, MPSH out. This direction carries
   obligations the other does not: normalize roles, mint MPSH IDs and record the
   translation, split fused representations, un-hoist fields into blocks,
   namespace provider data, flag server-executed tools, preserve redacted
   reasoning as a block rather than an omission — and **discard compensation
   scaffolding**, so a synthetic message this client generated is never
   re-imported as though it were real. That last part is
   `Capability::Carrier`'s `carrier?`, `absorb` and `split`; a protocol adds
   only its own precondition, via `eligible`.

   Arguments are read with `Protocol::Arguments.read`, as are an assembler's
   with `Protocol::Arguments.object`: blank is no arguments, anything else that
   is not a JSON object raises `MalformedResponseError`. Four exporters once
   held their own copies, and all four read garbage as `{}`.
5. **Write the request options.** Tool declarations and the output cap, in this
   protocol's spelling. All four differ; see `options.cr` and
   `spec/conformance/options_spec.cr`.

   Then tool choice, which is the easy one and worth doing early for contrast:
   every protocol so far spells `auto` and `none`, means the same by them, and
   accepts both on every model — so it needs no `Profile` axis, no capability
   module and no annotation. (Gemini accepts `NONE` and then disregards it once
   the conversation holds a tool call; see `docs/protocols/GEMINI.md`.) If a fifth protocol breaks that, the value it
   cannot honour is the one that needs the machinery, not the option.

   Where the spelling goes is the rule worth taking from this. `ToolChoice`
   carries `wire_name`, the form three protocols share; Gemini's shouted
   version is a table in its own `capabilities.cr`, beside `REASONING_LEVELS`,
   which does the same for `Reasoning::Effort`. **A canonical type carries what
   protocols agree on; disagreement lives in the protocol that disagrees.** So
   a new protocol spelling these differently adds a table under
   `protocol/<name>/`, and never a method named after itself on the shared
   type. Resist deriving one spelling from another even when it would work:
   `"AUTO"` happens to be `"auto"` uppercased, but `ANY` against `required` is
   not, and a derivation that holds only for the current vocabulary breaks on
   the value that grows it.

   Then reasoning control, which is the awkward one, because protocols disagree
   about the *unit* and not merely the spelling. Declare `reasoning_unit` — and
   declare `Either` honestly if the protocol spells both, rather than picking
   the one today's models happen to want. `Capability::ReasoningControl` decides
   the rendering and the outcome; the mapper only spells it, and any numbers it
   needs are that protocol's own constants, because vendor figures drift exactly
   as capabilities do. See `spec/conformance/reasoning_controls_spec.cr`.

   **Absent must emit nothing.** A request that asks for no reasoning control
   must be byte-identical to one without the option, or every committed
   transcript is re-cut.
6. **Write an `Adapter`.** Path, headers, error-body decoding. This is the only
   place an endpoint is named, which is what keeps `Client` protocol-agnostic.
7. **Run the shared conformance suite.** Same fixtures, every protocol.
8. **Record against a real server.** See *Live specs* below.
9. **Write `docs/protocols/<name>.md`.**

### The conformance gate

An MPSH conversation mapped to a protocol and exported back must reproduce the
original exactly — *except* where the capability matrix declares the mapping
Compensated or Degraded, in which case **the divergence must match what the
matrix predicts.**

"Exactly" means everything a wire can carry, which is not everything MPSH
holds. `Conformance.compare` deliberately skips `Message#ending`, `Provenance`
and `Session#annotations`: none has a request-side field in any of the four
protocols, so comparing them would report a permanent divergence on every
fixture that reads as a mapping bug. They are the archive's to preserve, and
`spec/mpsh/archive_spec.cr` asserts each by hand — which is worth knowing
before adding a field to the envelope, because the archive's own losslessness
gate runs through this same comparison and would not notice the loss.

A failure is one of three things, and naming which is mandatory:

Failure                  |Meaning                                 |Cost                                        
-------------------------|----------------------------------------|--------------------------------------------
Mapping bug              |Implementation error                    |Cheap                                       
Undeclared capability gap|The matrix is wrong                     |Cheap                                       
Genuine MPSH gap         |The format cannot express something real|**Expensive** — touches every implementation

The pair that actually validates the design is one fixture against two
protocols: an image-bearing `tool_result` mapped to a protocol that must fake the
capability, and to one that has it natively. Neither alone proves anything.

## Live specs

`spec/live/` and `spec/end_to_end/` need transcripts; everything else
(`conformance/`, `mpsh/`, `capability/`, `streaming/`, `toolbox_spec.cr`) runs
anywhere. The line is what a spec consumes, not what it is about —
`layer_spec.cr` tests the live layer and needs no network, so it is conformance.

`spec/end_to_end/` also needs transcripts, and is separate from `spec/live/`
because of what it spans rather than what it consumes. A live spec exercises one
protocol against one endpoint. An end-to-end spec drives a whole flow the README
claims — a session answered, written to a file, reloaded and continued somewhere
else — and is the only place a session touches a disk. Everything else holds one
in memory, and `archive_spec.cr` round-trips through a `String`. All of it runs
against a local Ollama, which serves three protocols on one deployment, so a
cross-protocol handoff costs nothing and needs no key. What that cannot prove is
in `docs/servers/OLLAMA.md`: this server accepts more than the endpoints it
imitates, so those runs prove the round trip is consistent, not that a vendor
would take it.

Recording uses `wiretap`, a development-only dependency: the first run hits a
real server and writes `spec/transcripts/<name>.json`, every run after replays
from disk. Transcripts are committed. They are the evidence, and they are what
makes the suite offline for everyone who did not record them.

Credentials are filtered from them; identifiers are not. Response headers keep
the Anthropic organization id, Azure's resource hostname and region, and
request ids. These name an account and a deployment without granting access to
either, so they stay: scrubbing them would cost a filter to maintain, and the
hostname is in the request URL, where scrubbing it would break replay.

**Green is not the same as replayed.** Under `:once` a missing transcript is
recorded rather than failed, so a suite can pass while asserting against a
recording made seconds earlier by the code under test. Two guards, both in
`spec_helper.cr`:
`record_mode` is `:none` when `CI` is set, and `Spec.after_suite` calls
`Wiretap.verify!`, which raises if anything was recorded unless `RECORD` is
set.

So a run that is *meant* to record needs `RECORD=1`:

```
rm spec/transcripts/ollama_tools_handoff.json
RECORD=1 crystal spec spec/live/ollama_spec.cr   # cuts it
crystal spec                                     # proves it replays
```

The second command is the one that matters. It is the first time the new
transcript is exercised as a recording rather than produced as one.

Seven things learned the hard way:

- **Record, never hand-write.** Both times a transcript was guessed at rather
  than captured, the guess was wrong and cost a debugging round.
- **One sanctioned exception: a recorded transcript cut by hand.** No server
  sends a truncated stream on request, so `Ending::Interrupted` could not be
  covered by recording anything. `anthropic_stream_cut` and
  `ollama_chat_stream_cut` are copies of recorded transcripts with their
  trailing frames removed and their requests left verbatim, so the digest still
  matches. The rule above still holds: the frames are recorded and only the
  *cut* is ours, which is why this escapes the objection rather than bending it.
  A fixture whose *frames* were invented would not.
- **A fixture written by the same hand as the code tests the hand, not the
  wire.** Ollama spells the Chat Completions reasoning field `reasoning`; vLLM
  and DeepSeek spell it `reasoning_content`. The reader took only the second, so
  every Ollama reasoning trace was dropped — silently, with hundreds of offline
  examples green, because the fixtures shared the reader's assumption.
- **Share a transcript name when the request is byte-identical**, never merely
  to save a recording. Two examples that send different things get different
  names.
- **Multi-turn transcripts re-cut all their turns.** Turn *n+1* depends on what
  the model said at turn *n*, and a model is not a pure function — so a
  re-record changes every turn after the first even when nothing in the code
  moved.
- **Anything minted at run time breaks matching.** Wiretap matches on a digest
  of the request body, and MPSH call identifiers embed a timestamp, so any
  transcript replaying one could never match. `spec_helper.cr` normalises them
  for matching only; the transcript still stores what went over the wire. Anything else non-deterministic in a request body needs the
  same treatment, and the symptom is a miss reported as *matched method and URL,
  body differed*.
- **Wiretap never opens a socket**, on record or replay, so no transcript can
  show what a call leaves on the connection. `spec/support/loopback.cr` serves
  a local `HTTP::Server` outside `Wiretap.intercept` instead. It needs no
  transcript and no network, so it runs anywhere. Reach for it when the
  behaviour under test is the connection's, or `Client`'s around a reply,
  rather than the wire's; serve a body from a committed transcript
  (`Loopback.recorded_body`) so the reply is still recorded, not written.

Always cap output on a live request: an uncapped local model can stall a run
for minutes, reasoning without reaching an answer.

## Contributing

Contributions are by invitation at this time — see the README. If you are
reading this as an AI contributor: `SCOPE.md` is the worklist, the documents
under `docs/` are the specification, and an item recorded in `SCOPE.md` under
"Explicitly not doing" is a decision, not an oversight to helpfully correct.
