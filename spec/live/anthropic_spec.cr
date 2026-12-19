require "../spec_helper"

# Live specs against the real Anthropic Messages API — the first paid
# endpoint, and the first that can *validate* rather than merely accept. Every
# claim recorded here is one Ollama's Anthropic-compatible port could not
# settle: it ignores thinking signatures and rung/budget spellings alike, so a
# green run there proves acceptance and nothing about correctness. See
# `docs/servers/OLLAMA.md`.
#
# **Recording.** Needs `ANTHROPIC_API_KEY` in the environment and `RECORD=1`
# to cut a transcript. Once committed it replays offline like every other live
# spec — nobody after the first recording needs a key. See *Live specs* in
# `DEVELOPMENT.md` for the two-step recording procedure; the run after the
# recording is the one that proves anything.
#
# **Model.** Pinned to a Haiku throughout. This suite is about protocol
# fidelity, not model capability, so the cheapest current model that exercises
# the path in question is the right one. Flagged per-example if a path turns
# out to need a different model.
private MODEL = "claude-haiku-4-5"

# Models whose documentation lists thinking as always on, appearing only in
# the catalog probes below.
private MODEL_OPUS    = "claude-opus-5-5"
private MODEL_FABLE   = "claude-fable-5"
private MODEL_FABLE_1 = "claude-fable-5-1"

# Off by default: thinks only when `thinking: {type: adaptive}` is sent.
private MODEL_SONNET_46 = "claude-sonnet-4-6"

# Claude 5 models that think adaptively by default, beside `MODEL_OPUS`.
private MODEL_SONNET_55 = "claude-sonnet-5-5"
private MODEL_HAIKU_55  = "claude-haiku-5-5"

# A question too involved to answer in a few visible lines, so adaptive
# thinking declining is not a likely explanation for none.
private PELL = "List every pair of positive integers (x, y) with x < 1000 and " \
               "x^2 - 7y^2 = 1. Give only the pairs."

# What `Client` sends a model the catalog does not list, addressed to `model`.
#
# Mapped under a model name no list holds, then readdressed, so the entry a
# probe argues for, once added, leaves its transcript matching: mapping under
# the real name would send the substitute the entry exists to make.
private def unlisted_body(session : M::Session, model : String, options : Liaison::Options) : String
  adapter = Liaison::AnthropicAdapter.new
  capped = Liaison::Options.new(options.tools, options.max_output_tokens || 256,
    options.reasoning, options.tool_choice, options.reasoning_text)
  request, _ = P::Anthropic::Mapper.new(adapter.narrowed("unlisted"))
    .map(session, "unlisted", options: capped)
  body = request.to_json
  raise "model field not found" unless body.includes?(%("model":"unlisted"))
  body.sub(%("model":"unlisted"), %("model":"#{model}"))
end

# Sends `Reasoning::Off` to `model` as an unlisted model would, expecting a
# rejection, and returns it.
private def thinking_off_rejected(model : String) : Liaison::TransportError
  session = M::Session.new("Answer in one short sentence.")
  session << M::Message.user("What is 12 times 14?")
  body = unlisted_body(session, model,
    Liaison::Options.new(reasoning: Liaison::Reasoning::Off.new))
  JSON.parse(body)["thinking"]["type"].should eq "disabled"

  adapter = Liaison::AnthropicAdapter.new
  expect_raises(Liaison::TransportError) do
    anthropic.post(adapter.path(model), adapter.headers(anthropic.credential), body,
      ->adapter.error_detail(String))
  end
end

# A request for `question` at `effort` on `model` with no `thinking` field, and
# the same with `thinking: {type: adaptive}`. Built from the mapper's body with
# its own `thinking` removed, so the pair records the API and not the mapper.
private def effort_pair(question : String, effort : Liaison::Reasoning::Effort,
                        model : String = MODEL_FABLE_1) : {String, String}
  session = M::Session.new
  session << M::Message.user(question)
  mapped = JSON.parse(unlisted_body(session, model,
    Liaison::Options.new(reasoning: effort, max_output_tokens: 2048))).as_h
  mapped.delete("thinking")
  effort_only = mapped.to_json

  adaptive = mapped.dup
  adaptive["thinking"] = JSON.parse(%({"type":"adaptive"}))
  {effort_only, adaptive.to_json}
end

# Posts `body` to `model` and returns the thinking tokens it reports spending.
# Raises where nothing was thought on a model that then omits the field, as
# Sonnet 4.6 does.
private def thinking_tokens(body : String, model : String = MODEL_FABLE_1) : Int64
  posted(body, model).dig("usage", "output_tokens_details", "thinking_tokens").as_i64
end

# Posts `body` to `model` and counts the thinking blocks in its reply.
private def thinking_blocks(body : String, model : String) : Int32
  posted(body, model)["content"].as_a.count { |block| block["type"] == "thinking" }
end

private def posted(body : String, model : String) : JSON::Any
  adapter = Liaison::AnthropicAdapter.new
  JSON.parse(anthropic.post(adapter.path(model),
    adapter.headers(anthropic.credential), body, ->adapter.error_detail(String)))
end

private def anthropic : Liaison::Server
  Liaison::Server.new("anthropic", "https://api.anthropic.com", ENV["ANTHROPIC_API_KEY"]?)
end

private def client(policy : Liaison::Capability::Policy = Liaison::Capability::Policy::Compensating) : Liaison::Client
  Liaison::Client.new(Liaison::Provider.for(anthropic, Liaison::ProtocolKind::Anthropic), policy)
end

private def weather_tool : Liaison::Tool
  Liaison::Tool.new("get_weather", "Look up the current weather in a city",
    %({"type":"object","properties":{"city":{"type":"string","description":"City name"}},"required":["city"]}))
end

# One completed `get_weather` call for Paris. The call is built by hand, which
# this protocol accepts: it does not sign tool calls.
private def paris_exchange : M::Session
  call = M::ToolCallBlock.new("mc_live_weather", "get_weather",
    M::Object{"city" => "Paris"})
  session = M::Session.new("Use the supplied tools when they apply.")
  session << M::Message.user("What is the weather in Paris?")
  session << M::Message.new(M::Role::Assistant, [call.as(M::Block)])
  session << M::Message.new(M::Role::User,
    [M::ToolResultBlock.new(call.call_id,
      [M::TextBlock.new("18C, light rain").as(M::Block)]).as(M::Block)])
  session
end

# The signature waiver Anthropic's profile refuses, built by hand.
#
# **A configuration this library forbids.** `Profile`'s `with_*` helpers only
# narrow, and none can switch `reasoning_signature_required` off. This exists
# solely to produce the request the shard refuses to send, so that the 400 the
# requirement rests on is recorded rather than remembered. Everything else is
# the profile `Client` would map with for `MODEL`.
private def unsigned_thinking_profile(adapter : Liaison::AnthropicAdapter) : C::Profile
  base = adapter.narrowed(MODEL)
  C::Profile.new(base.provider,
    metadata_key: base.metadata_key,
    accepted_media: base.accepted_media,
    binary_form: base.binary_form,
    tool_calls: base.tool_calls,
    tool_results: base.tool_results,
    reasoning: base.reasoning,
    reasoning_unit: base.reasoning_unit,
    server_executed: base.server_executed?,
    refusal_channel: base.refusal_channel?,
    can_synthesize_user_message: base.can_synthesize_user_message?,
    reasoning_signature_required: false,
    tool_call_signature_required: base.tool_call_signature_required?,
    tool_loop_reasoning_required: base.tool_loop_reasoning_required?)
end

describe "Anthropic" do
  # The evidence behind `Profile#reasoning_signature_required?`, true for this
  # protocol alone. `spec/conformance/anthropic_spec.cr` guards the behaviour;
  # this records why. A replay asserts Anthropic's schema, not this shard, so
  # it cannot go red for any change here.
  #
  # `Client#send` cannot produce this request under any policy: `Compensating`
  # refuses the block and `Lenient` drops it. The body comes from the mapper
  # under the waived profile above and goes out through `Server#post`.
  #
  # Same session as `gemini_spec.cr`'s unsigned thought, which Gemini accepts.
  describe "a thinking block with no signature" do
    it "is rejected by the schema as a missing field" do
      Wiretap.intercept("anthropic_thinking_no_signature") do
        session = M::Session.new("You are terse.")
        session << M::Message.user("What is the tallest mountain on Earth?")
        session << M::Message.new(M::Role::Assistant, [
          M::ReasoningBlock.new(
            "The user is asking about the tallest mountain. It's Everest.").as(M::Block),
          M::TextBlock.new("The tallest mountain on Earth is Mount Everest.").as(M::Block),
        ])
        session << M::Message.user("And the deepest ocean trench?")

        adapter = Liaison::AnthropicAdapter.new
        request, report = P::Anthropic::Mapper.new(unsigned_thinking_profile(adapter))
          .map(session, MODEL, options: Liaison::Options.new(max_output_tokens: 256))
        body = request.to_json

        # Checked before sending: if the block were dropped, this would be a
        # valid, billed request proving nothing.
        report.annotations.map(&.outcome).should_not contain(M::Outcome::Degraded)
        thinking = JSON.parse(body)["messages"][1]["content"][0]
        thinking["type"].should eq "thinking"
        thinking["signature"]?.should be_nil

        error = expect_raises(Liaison::TransportError, /thinking\.signature: Field required/) do
          anthropic.post(adapter.path(MODEL), adapter.headers(anthropic.credential), body,
            ->adapter.error_detail(String))
        end
        error.status.should eq 400
      end
    end
  end

  # Whether `output_config.effort` alone enables thinking, or needs
  # `thinking: {type: adaptive}` beside it, as the 400s for `thinking:
  # disabled` suggested. It does not: effort alone thinks, adaptively. Measured
  # by `thinking_tokens`, since Fable withholds its thinking text.
  describe "effort without a thinking field" do
    # Fable accepts `adaptive`, and at medium effort declines to think either
    # way on a question it can work through in its answer.
    it "is accepted with adaptive thinking, which may still decline" do
      Wiretap.intercept("anthropic_adaptive_thinking_medium") do
        effort_only, adaptive = effort_pair(
          "How many integers from 1 to 1000 are divisible by 3 or 5 but not by 15? " \
          "Give only the number.", Liaison::Reasoning::Effort::Medium)

        thinking_tokens(effort_only).should eq 0
        thinking_tokens(adaptive).should eq 0
      end
    end

    # The thinking block arrives with empty text and a signature: withheld,
    # not absent.
    it "thinks on effort alone when the question warrants it" do
      Wiretap.intercept("anthropic_adaptive_thinking_high") do
        effort_only, _ = effort_pair(
          "What is the smallest positive integer n for which n^2 + n + 41 is composite? " \
          "Give only the number.", Liaison::Reasoning::Effort::High)

        thinking_tokens(effort_only).should be > 0
      end
    end

    # The generation before Claude 5: thinking off until asked for, which is
    # why the mapper sends `adaptive` with an effort on these models. Measured
    # by thinking blocks, since `usage` has no `output_tokens_details` at all
    # when nothing was thought.
    it "does not think on Sonnet 4.6 without adaptive thinking" do
      Wiretap.intercept("anthropic_adaptive_thinking_sonnet46") do
        effort_only, adaptive = effort_pair(PELL, Liaison::Reasoning::Effort::High,
          MODEL_SONNET_46)

        thinking_blocks(effort_only, MODEL_SONNET_46).should eq 0
        thinking_blocks(adaptive, MODEL_SONNET_46).should be > 0
      end
    end
  end

  # Fable withholds reasoning text by default; the mapper asks for it.
  describe "reasoning text on Fable" do
    it "comes back as a summary, as liaison asks by default" do
      Wiretap.intercept("anthropic_reasoning_text_summarized") do
        session = M::Session.new
        session << M::Message.user(PELL)

        reply, _ = client.send(session, MODEL_FABLE_1,
          options: Liaison::Options.new(reasoning: Liaison::Reasoning::Effort::High,
            max_output_tokens: 4096))

        reasoning = reply.content.select(M::ReasoningBlock)
        reasoning.should_not be_empty
        reasoning.first.text.to_s.should_not be_empty
      end
    end
  end

  # Anthropic documents Fable's thinking as tied to Fable and ignored by other
  # models. Adaptive thinking is not repeatable, so Fable's turn is taken from
  # the recording in which it thought: a genuine signature, with the text
  # withheld, as Fable's `display` default returns it. Opus is expected to
  # accept the block and answer, and the report to note it as ignored. Whether
  # Opus ignored it cannot be seen in a reply.
  describe "Fable's reasoning handed to Opus" do
    it "is accepted, and noted as ignored" do
      Wiretap.intercept("anthropic_model_bound_reasoning_handoff") do
        recorded = JSON.parse(File.read("spec/transcripts/anthropic_adaptive_thinking_high.json"))
        reply = JSON.parse(recorded["interactions"][0]["response"]["body"].as_s)
        thought = reply["content"].as_a.find! { |block| block["type"] == "thinking" }

        reasoning = M::ReasoningBlock.new(thought["thinking"].as_s)
        reasoning.put_meta("anthropic", "signature", thought["signature"].as_s)
        session = M::Session.new
        session << M::Message.user(
          "What is the smallest positive integer n for which n^2 + n + 41 is composite? " \
          "Give only the number.")
        session << M::Message.new(M::Role::Assistant,
          [reasoning.as(M::Block), M::TextBlock.new("40").as(M::Block)],
          M::Provenance.new("anthropic", MODEL_FABLE_1))
        session << M::Message.user("Why that number? One sentence.")

        reply, report = client.send(session, MODEL_OPUS,
          options: Liaison::Options.new(max_output_tokens: 1024))

        note = report.annotations.find! { |a| a.block_kind == M::BlockKind::Reasoning }
        note.outcome.should eq M::Outcome::Restructured
        reply.content.select(M::TextBlock).should_not be_empty
      end
    end
  end

  # Catalog probes: whether a model needs a `CANNOT_DISABLE_THINKING` entry.
  # Each sends `Reasoning::Off`, spelled `thinking: disabled`, as an unlisted
  # model gets it. All three rejected it and are on the list.
  describe "catalog probes" do
    it "claude-opus-5-5 rejects thinking disabled" do
      Wiretap.intercept("anthropic_catalog_reasoning_off_opus55") do
        error = thinking_off_rejected(MODEL_OPUS)
        error.status.should eq 400
        error.message.to_s.should match /thinking/i
      end
    end

    it "claude-fable-5 rejects thinking disabled" do
      Wiretap.intercept("anthropic_catalog_reasoning_off_fable5") do
        error = thinking_off_rejected(MODEL_FABLE)
        error.status.should eq 400
        error.message.to_s.should match /thinking/i
      end
    end

    it "claude-fable-5-1 rejects thinking disabled" do
      Wiretap.intercept("anthropic_catalog_reasoning_off_fable51") do
        error = thinking_off_rejected(MODEL_FABLE_1)
        error.status.should eq 400
        error.message.to_s.should match /thinking/i
      end
    end
  end

  # `claude-haiku-4-5` is in `Catalog::BUDGET_ONLY`, so `Effort::Low` resolves
  # to `thinking.budget_tokens: 1024` — the floor, and the cheapest way to
  # exercise both the clamp and the budget spelling in one call. `cap: 1536`
  # leaves room above the 1024 floor for an actual answer, since thinking and
  # answer tokens share one ceiling (`mapper.cr`'s `clamped_budget`).
  describe "a real signed thinking block" do
    it "is requested, accepted, and replays clean on the next turn" do
      Wiretap.intercept("anthropic_thinking_signature_replay") do
        session = M::Session.new("You are terse.")
        session << M::Message.user("What is the tallest mountain on Earth?")

        first, first_report = client.send(session, MODEL,
          options: Liaison::Options.new(
            reasoning: Liaison::Reasoning::Effort::Low,
            max_output_tokens: 1536))
        session << first

        # Restructured, not Exact — two independent reasons, both by design.
        # `REASONING_BUDGETS` renders a rung as a token count
        # (`reasoning_control.cr`: `Effort → AsBudget` is Restructured even
        # for the vendor's own rung), and separately, `MoveSystemPrompt` is
        # unconditionally Restructured whenever a system prompt exists here —
        # `structural.cr`'s `outcome` does not check whether the destination's
        # own native placement is exactly where it's going. Either alone caps
        # this turn below Exact; nothing here says the budget path failed.
        first_report.worst.should eq M::Outcome::Restructured
        reasoning = first.content.select(M::ReasoningBlock).first?
        reasoning.should_not be_nil
        reasoning.not_nil!.meta?("anthropic", "signature").should_not be_nil

        session << M::Message.user("And the deepest ocean trench?")

        # The point of the second call: not a fresh request, a *replay* of the
        # signature Anthropic itself just issued. Own-vendor, default policy.
        #
        # `report.worst` cannot be the check here — this turn's `system` field
        # alone already caps it at Restructured, same as turn one, and for the
        # same unconditional `MoveSystemPrompt` reason, nothing to do with
        # reasoning. What actually proves the replay: no Degraded or Refused
        # annotation anywhere in this turn. If `replayable?` had rejected the
        # signature, dropping the block would be exactly that.
        second, second_report = client.send(session, MODEL)

        second_report.annotations.map(&.outcome).should_not contain(M::Outcome::Degraded)
        second_report.annotations.map(&.outcome).should_not contain(M::Outcome::Refused)
        second.content.select(M::TextBlock).should_not be_empty
      end
    end
  end

  # Tool history with no tools declared. Widely reported as a 400 (`Requests
  # which include tool_use or tool_result blocks must define tools`), and
  # accepted here: the model answers from the history and cannot call. So no
  # guard exists for it. Asserted as observed: a replay cannot notice the rule
  # returning, but a re-recording that disagrees goes red.
  describe "tool history with no tools declared" do
    it "is accepted, and answered from the history" do
      Wiretap.intercept("anthropic_tool_history_no_tools") do
        session = paris_exchange
        options = Liaison::Options.new(max_output_tokens: 256)

        # The shape under test, checked from the same mapping `Client` uses.
        exchange = Liaison::AnthropicAdapter.new.prepare(session, MODEL,
          C::Policy::Compensating, C::ReasoningRetention::All, options)
        body = JSON.parse(exchange.body)
        body["tools"]?.should be_nil
        body["messages"][1]["content"][0]["type"].should eq "tool_use"

        reply, report = client.send(session, MODEL, options: options)

        report.annotations.map(&.outcome).should_not contain(M::Outcome::Refused)
        reply.content.select(M::ToolCallBlock).should be_empty
        reply.content.select(M::TextBlock).should_not be_empty
      end
    end
  end

  # Whether `Profile#tool_loop_reasoning_required?` is true of this protocol.
  # Anthropic documents that, with thinking on, the turn awaiting a tool
  # result must start with its thinking block. A dropped block and one that
  # never existed look the same on the wire, so each probe sends a loop begun
  # with no reasoning at all, as a handoff from a non-reasoning protocol would,
  # after checking from the mapped body that thinking is on.
  #
  # `claude-haiku-4-5`, with a budget, accepted it. The Claude 5 models get
  # adaptive thinking by default and are probed in their own right. Each is
  # skipped until recorded: `RECORD=1` cuts it, one call per model.
  describe "a tool loop continued with thinking on" do
    {
      {MODEL, "anthropic_tool_loop_without_thinking",
       Liaison::Options.new(tools: [weather_tool], max_output_tokens: 2048,
         reasoning: Liaison::Reasoning::Budget.new(1024))},
      {MODEL_OPUS, "anthropic_tool_loop_without_thinking_opus55",
       Liaison::Options.new(tools: [weather_tool], max_output_tokens: 1024)},
      {MODEL_SONNET_55, "anthropic_tool_loop_without_thinking_sonnet55",
       Liaison::Options.new(tools: [weather_tool], max_output_tokens: 1024)},
      {MODEL_HAIKU_55, "anthropic_tool_loop_without_thinking_haiku55",
       Liaison::Options.new(tools: [weather_tool], max_output_tokens: 1024)},
    }.each do |model, transcript, options|
      it "is accepted on #{model} without the awaiting turn's thinking block" do
        unless ENV["RECORD"]? || File.exists?("spec/transcripts/#{transcript}.json")
          pending!("needs a recording")
        end

        exchange = Liaison::AnthropicAdapter.new("anthropic").prepare(paris_exchange, model,
          C::Policy::Compensating, C::ReasoningRetention::All, options)
        JSON.parse(exchange.body)["thinking"]["type"].as_s.should_not eq "disabled"

        Wiretap.intercept(transcript) do
          reply, _ = client.send(paris_exchange, model, options: options)
          reply.content.should_not be_empty
        end
      end
    end
  end

  # Ending a tool loop, on the protocol where nothing else can.
  #
  # These are the examples the option was built for, and the only ones that can
  # falsify anything. Ollama's ports accept the field and prove the shape; they
  # cannot show the model withheld a call it would otherwise have made, because
  # they accept more than they enforce.
  #
  # Both keep the tools declared. Withdrawing them also prevents a call (see
  # the example above), at the cost of the prefix cache, since the definitions
  # render ahead of everything else.
  describe "a turn that may not call a tool" do
    # The falsifying one, and deliberately the harshest arrangement available:
    # a completed exchange for one city, then a question about a second city
    # with the tool still on the table. Under `Auto` that is a tool call. It
    # is not one here.
    #
    # It also answers a question the shape of the option cannot: **`None`
    # guarantees no call, not an answer.** Asked something it could only have
    # resolved by calling, and forbidden from calling, the model returned an
    # empty turn — `content: []`, `stop_reason: end_turn` — rather than
    # explaining itself. So a caller who ends a loop with a question the
    # history cannot answer gets nothing, and archives an empty assistant
    # message. Survivable: `normalize` drops empty messages on the next
    # request and records `DropEmptyMessage`. Still a loss, and cheaper to
    # avoid than to absorb — see the example below for the shape that does.
    it "withholds the call where a call is the obvious move" do
      Wiretap.intercept("anthropic_tool_choice_none") do
        session = paris_exchange
        session << M::Message.user("And in Berlin?")

        reply, report = client.send(session, MODEL,
          options: Liaison::Options.new(tools: [weather_tool],
            max_output_tokens: 512,
            tool_choice: Liaison::ToolChoice::None))

        # The claim, stated directly, and the whole of it.
        reply.content.select(M::ToolCallBlock).should be_empty
        report.annotations.map(&.outcome).should_not contain(M::Outcome::Refused)
      end
    end

    # What a bounded host actually sends: the history ends with a tool result,
    # nothing further is asked, and the turn exists to say what was found.
    # Answerable without calling anything, which is the difference from the
    # example above — and the reason that one returns nothing and this one
    # returns prose.
    it "answers from what the history already holds" do
      Wiretap.intercept("anthropic_tool_choice_none_summary") do
        session = paris_exchange

        reply, report = client.send(session, MODEL,
          options: Liaison::Options.new(tools: [weather_tool],
            max_output_tokens: 512,
            tool_choice: Liaison::ToolChoice::None))

        reply.content.select(M::ToolCallBlock).should be_empty
        reply.content.select(M::TextBlock).should_not be_empty
        report.annotations.map(&.outcome).should_not contain(M::Outcome::Refused)
      end
    end
  end
end
