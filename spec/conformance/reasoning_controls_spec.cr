require "../spec_helper"

# Reasoning controls, across two units and four spellings.
#
# The half of the request-options work that tool declarations and the output
# cap left behind, and the awkward half: those two are expressed by every
# protocol, so neither needed a declaration. This one is expressed by every
# protocol in units that disagree, and on two of them the unit depends on the
# *model* rather than the protocol — Claude 4.7 rejects a budget, Claude Sonnet
# 4.5 has no effort parameter, and Gemini splits at the 2.5/3 line.
#
# Everything here is structural. What it cannot settle is whether a rung this
# shard serializes is a rung the model behind the endpoint accepts, since
# supported values are model-dependent on both OpenAI protocols too. That waits
# on a recording, as usual.
private def asked : M::Session
  session = M::Session.new("You are terse.")
  session << M::Message.user("Weather in Paris?")
  session
end

private def adapter_for(protocol : Liaison::ProtocolKind) : Liaison::Adapter
  case protocol
  in Liaison::ProtocolKind::ChatCompletions then Liaison::ChatCompletionsAdapter.new
  in Liaison::ProtocolKind::Responses       then Liaison::ResponsesAdapter.new
  in Liaison::ProtocolKind::Anthropic       then Liaison::AnthropicAdapter.new
  in Liaison::ProtocolKind::Gemini          then Liaison::GeminiAdapter.new
  end
end

private def exchange(protocol : Liaison::ProtocolKind, options : Liaison::Options,
                     model : String = "test-model",
                     policy : C::Policy = C::Policy::Lenient) : Liaison::Adapter::Exchange
  adapter_for(protocol).prepare(asked, model, policy,
    C::ReasoningRetention::All, options)
end

private def body(protocol : Liaison::ProtocolKind, options : Liaison::Options,
                 model : String = "test-model") : JSON::Any
  JSON.parse(exchange(protocol, options, model).body)
end

private def effort(level : Liaison::Reasoning::Effort) : Liaison::Options
  Liaison::Options.new(reasoning: level)
end

# The loss recorded *for the reasoning control*, or `nil` where the control cost
# nothing.
#
# Two things it is deliberately not. It is not `report.worst`, which spans every
# axis at once — the fixture below carries a system prompt, which all four
# protocols record as an adaptation, so `worst` would measure that as much as
# the control. And it is not the resolved outcome: `Report#record` files an
# annotation only when something was lost, so Exact and Restructured leave none
# by design. The annotation channel means damage, and stays useful only while it
# does.
#
# So the matrix itself is asserted against `ReasoningControl.resolve`, which
# owns it, and this helper asserts what a caller would actually be told.
private def control_loss(result : Liaison::Adapter::Exchange) : M::Outcome?
  result.report.annotations
    .select { |a| a.detail.starts_with?("reasoning control:") }
    .map(&.outcome)
    .max?
end

private def resolve(request : Liaison::Reasoning::Request, unit : C::ReasoningUnit) : M::Outcome
  C::ReasoningControl.resolve(request, unit).last
end

private ALL = [Liaison::ProtocolKind::ChatCompletions, Liaison::ProtocolKind::Responses,
               Liaison::ProtocolKind::Anthropic, Liaison::ProtocolKind::Gemini]

describe "reasoning controls" do
  # The property that keeps committed transcripts valid. If this fails, live
  # recordings have to be re-cut, so it is asserted before anything else is.
  # Anthropic's own models and Gemini are the exceptions, by design: where a
  # model thinks by default, liaison asks for its reasoning as text
  # (`DEVELOPMENT.md`).
  describe "absence" do
    it "emits nothing at all when the caller asks for nothing" do
      {Liaison::ProtocolKind::ChatCompletions, Liaison::ProtocolKind::Responses}.each do |protocol|
        request = body(protocol, Liaison::Options.new)

        request["reasoning_effort"]?.should be_nil
        request["reasoning"]?.should be_nil
        request["thinking"]?.should be_nil
        request["output_config"]?.should be_nil
        request["generationConfig"]?.should be_nil
      end
    end

    it "emits nothing on Anthropic where thinking is off by default, or on a compatible endpoint" do
      request = body(Liaison::ProtocolKind::Anthropic, Liaison::Options.new, "claude-opus-4-8")
      request["thinking"]?.should be_nil
      request["output_config"]?.should be_nil

      ollama = Liaison::AnthropicAdapter.new("ollama")
      plain = JSON.parse(ollama.prepare(asked, "gemma4:26b", C::Policy::Lenient,
        C::ReasoningRetention::All, Liaison::Options.new).body)
      plain["thinking"]?.should be_nil
    end

    # Gemini thinks by default and returns thought text only when asked; the
    # signatures come regardless.
    it "asks Gemini for thought summaries, and nothing else" do
      request = body(Liaison::ProtocolKind::Gemini, Liaison::Options.new)
      request["generationConfig"].should eq JSON.parse(%({"thinkingConfig":{"includeThoughts":true}}))
    end

    it "emits nothing on Gemini when the caller declines reasoning text" do
      declined = Liaison::Options.new(reasoning_text: Liaison::Reasoning::Text::Omitted)
      body(Liaison::ProtocolKind::Gemini, declined)["generationConfig"]?.should be_nil

      levelled = Liaison::Options.new(reasoning: Liaison::Reasoning::Effort::Low,
        reasoning_text: Liaison::Reasoning::Text::Omitted)
      config = body(Liaison::ProtocolKind::Gemini, levelled)["generationConfig"]["thinkingConfig"]
      config["thinkingLevel"]?.should_not be_nil
      config["includeThoughts"]?.should be_nil
    end

    it "asks Anthropic's thinking-by-default models for their reasoning as text" do
      {"claude-opus-5-5", "claude-fable-5-1", "test-model"}.each do |model|
        request = body(Liaison::ProtocolKind::Anthropic, Liaison::Options.new, model)
        request["thinking"].should eq JSON.parse(%({"type":"adaptive","display":"summarized"}))
        request["output_config"]?.should be_nil
      end
    end

    it "leaves a request with tools and a cap byte-identical to before" do
      armed = Liaison::Options.new(
        tools: [Liaison::Tool.new("get_weather", "Look up the weather")],
        max_output_tokens: 512)

      ALL.each do |protocol|
        plain = exchange(protocol, armed).body
        again = exchange(protocol, armed).body
        again.should eq plain
      end
    end
  end

  # The whole matrix in one place, asserted where it is decided rather than
  # through a mapper. Two of these outcomes leave no annotation, so a mapper is
  # simply the wrong instrument for reading them.
  describe "the matrix" do
    it "classifies every pairing" do
      low = Liaison::Reasoning::Effort::Low
      budget = Liaison::Reasoning::Budget.new(3000)
      off = Liaison::Reasoning::Off.new

      resolve(low, C::ReasoningUnit::Effort).should eq M::Outcome::Exact
      resolve(budget, C::ReasoningUnit::Effort).should eq M::Outcome::Degraded
      resolve(off, C::ReasoningUnit::Effort).should eq M::Outcome::Exact

      resolve(low, C::ReasoningUnit::Budget).should eq M::Outcome::Restructured
      resolve(budget, C::ReasoningUnit::Budget).should eq M::Outcome::Exact
      resolve(off, C::ReasoningUnit::Budget).should eq M::Outcome::Exact

      # No control, and an unresolved `Either` — the second reachable only if a
      # deployment declined both the catalog and the default, where guessing a
      # unit would be a rejected request rather than a recorded loss.
      [C::ReasoningUnit::None, C::ReasoningUnit::Either].each do |unit|
        resolve(low, unit).should eq M::Outcome::Degraded
        resolve(budget, unit).should eq M::Outcome::Degraded
        resolve(off, unit).should eq M::Outcome::Degraded
      end
    end

    it "drops the control where a protocol has none" do
      C::ReasoningControl.resolve(Liaison::Reasoning::Effort::High, C::ReasoningUnit::None)
        .first.should eq C::ReasoningControl::Rendering::Drop
    end
  end

  describe "a named rung" do
    # Recorded on Azure: a summary only when asked, the encrypted payload
    # regardless; OpenAI documents both as opt-in, so both are asked for.
    it "asks Responses for the reasoning's summary and encrypted payload" do
      request = body(Liaison::ProtocolKind::Responses, effort(Liaison::Reasoning::Effort::Medium))
      request["reasoning"].should eq JSON.parse(%({"effort":"medium","summary":"auto"}))
      request["include"].should eq JSON.parse(%(["reasoning.encrypted_content"]))
    end

    it "keeps the encrypted payload on Responses when the caller declines the text" do
      declined = Liaison::Options.new(reasoning: Liaison::Reasoning::Effort::Medium,
        reasoning_text: Liaison::Reasoning::Text::Omitted)
      request = body(Liaison::ProtocolKind::Responses, declined)
      request["reasoning"].should eq JSON.parse(%({"effort":"medium"}))
      request["include"].should eq JSON.parse(%(["reasoning.encrypted_content"]))
    end

    it "asks Responses for neither with reasoning off" do
      request = body(Liaison::ProtocolKind::Responses, Liaison::Options.new(reasoning: Liaison::Reasoning::Off.new))
      request["reasoning"].should eq JSON.parse(%({"effort":"none"}))
      request["include"]?.should be_nil
    end

    it "spells the rung four ways" do
      options = effort(Liaison::Reasoning::Effort::Medium)

      body(Liaison::ProtocolKind::ChatCompletions, options)["reasoning_effort"].as_s
        .should eq "medium"
      body(Liaison::ProtocolKind::Responses, options)["reasoning"]["effort"].as_s
        .should eq "medium"
      # A rung on a current Claude model lands in `output_config`, not in
      # `thinking` — a separate parameter, because effort shapes the whole
      # response rather than only the thinking.
      body(Liaison::ProtocolKind::Anthropic, options)["output_config"]["effort"].as_s
        .should eq "medium"
      body(Liaison::ProtocolKind::Gemini, options)["generationConfig"]["thinkingConfig"]["thinkingLevel"]
        .as_s.should eq "MEDIUM"
    end

    it "carries the two rungs above high on the protocols that spell them" do
      options = effort(Liaison::Reasoning::Effort::XHigh)

      body(Liaison::ProtocolKind::ChatCompletions, options)["reasoning_effort"].as_s
        .should eq "xhigh"
      body(Liaison::ProtocolKind::Anthropic, options)["output_config"]["effort"].as_s
        .should eq "xhigh"
    end

    # Gemini spells three rungs where the caller has five. Clamping is a loss
    # the caller did not ask for, so it is annotated rather than done quietly.
    it "clamps a rung Gemini cannot spell, and says so" do
      result = exchange(Liaison::ProtocolKind::Gemini, effort(Liaison::Reasoning::Effort::Max))

      JSON.parse(result.body)["generationConfig"]["thinkingConfig"]["thinkingLevel"]
        .as_s.should eq "HIGH"
      control_loss(result).should eq M::Outcome::Degraded
      result.report.annotations.any? { |a| a.detail.includes?("clamped") }.should be_true
    end

    # Adaptive, not a budget: on a model where thinking is off by default,
    # effort alone would ask for effort without thinking.
    it "sends a rung on Anthropic with adaptive thinking, not a budget" do
      {"test-model", "claude-opus-4-8", "claude-sonnet-4-6"}.each do |model|
        request = body(Liaison::ProtocolKind::Anthropic, effort(Liaison::Reasoning::Effort::High), model)
        request["thinking"].should eq JSON.parse(%({"type":"adaptive","display":"summarized"}))
        request["output_config"]["effort"].as_s.should eq "high"
      end
    end

    it "sends a budget, and no display, to Opus 4.5, which rejects adaptive" do
      request = body(Liaison::ProtocolKind::Anthropic, effort(Liaison::Reasoning::Effort::High),
        "claude-opus-4-5")
      request["thinking"]["type"].as_s.should eq "enabled"
      request["thinking"]["display"]?.should be_nil
      request["output_config"]?.should be_nil
    end

    it "asks for the reasoning to be omitted when the caller declines its text" do
      declined = Liaison::Options.new(reasoning: Liaison::Reasoning::Effort::High,
        reasoning_text: Liaison::Reasoning::Text::Omitted)
      request = body(Liaison::ProtocolKind::Anthropic, declined)
      request["thinking"].should eq JSON.parse(%({"type":"adaptive","display":"omitted"}))
    end

    it "is Exact where the unit matches, and costs the caller nothing" do
      resolve(Liaison::Reasoning::Effort::Low, C::ReasoningUnit::Effort)
        .should eq M::Outcome::Exact

      # Nothing was lost, so nothing is annotated.
      control_loss(
        exchange(Liaison::ProtocolKind::ChatCompletions, effort(Liaison::Reasoning::Effort::Low)))
        .should be_nil
    end
  end

  describe "a token budget" do
    # The vendor publishes rung -> tokens for its own product, so rendering a
    # rung as a budget adopts an abstraction rather than inventing one:
    # Restructured, not Degraded.
    it "renders a rung as a budget on a budget-only model, and calls it Restructured" do
      result = exchange(Liaison::ProtocolKind::Anthropic,
        effort(Liaison::Reasoning::Effort::Low), "claude-sonnet-4-5")

      request = JSON.parse(result.body)
      request["thinking"]["type"].as_s.should eq "enabled"
      request["thinking"]["budget_tokens"].as_i.should eq 1024
      request["output_config"]?.should be_nil
      resolve(Liaison::Reasoning::Effort::Low, C::ReasoningUnit::Budget)
        .should eq M::Outcome::Restructured
      # Restructured is not damage, so the caller gets no annotation — only a
      # `worst` that has moved off Exact.
      control_loss(result).should be_nil
    end

    it "sends an exact budget where the caller names one" do
      request = body(Liaison::ProtocolKind::Anthropic,
        Liaison::Options.new(max_output_tokens: 8192,
          reasoning: Liaison::Reasoning::Budget.new(2048)),
        "claude-sonnet-4-5")

      request["thinking"]["budget_tokens"].as_i.should eq 2048
    end

    # Nobody publishes budget -> rung, so the ladder is ours and the loss is
    # real: a number cannot be recovered from a name.
    it "buckets a budget to a rung where the unit is a rung, and calls it Degraded" do
      result = exchange(Liaison::ProtocolKind::ChatCompletions,
        Liaison::Options.new(reasoning: Liaison::Reasoning::Budget.new(3000)))

      JSON.parse(result.body)["reasoning_effort"].as_s.should eq "medium"
      control_loss(result).should eq M::Outcome::Degraded
    end

    # The budget must be at least 1,024 and strictly below `max_tokens`.
    it "clamps a budget under the caller's output cap" do
      request = body(Liaison::ProtocolKind::Anthropic,
        Liaison::Options.new(max_output_tokens: 4000,
          reasoning: Liaison::Reasoning::Effort::Max),
        "claude-sonnet-4-5")

      request["thinking"]["budget_tokens"].as_i.should eq 3999
      request["max_tokens"].as_i.should eq 4000
    end

    # Never raise the caller's cap to make a budget fit. A cap was set for a
    # reason, and quietly spending past it is the silent behaviour this whole
    # model exists to prevent.
    it "drops the control rather than raising the cap, and records it" do
      result = exchange(Liaison::ProtocolKind::Anthropic,
        Liaison::Options.new(max_output_tokens: 512,
          reasoning: Liaison::Reasoning::Effort::High),
        "claude-sonnet-4-5")

      request = JSON.parse(result.body)
      request["thinking"]?.should be_nil
      request["max_tokens"].as_i.should eq 512
      control_loss(result).should eq M::Outcome::Degraded
    end

    it "asks Gemini for dynamic thinking rather than inventing a ceiling" do
      body(Liaison::ProtocolKind::Gemini, effort(Liaison::Reasoning::Effort::Max),
        "gemini-2.5-flash")["generationConfig"]["thinkingConfig"]["thinkingBudget"]
        .as_i.should eq -1
    end
  end

  describe "off" do
    it "asks for no thinking in each protocol's own spelling" do
      options = Liaison::Options.new(reasoning: Liaison::Reasoning::Off.new)

      body(Liaison::ProtocolKind::ChatCompletions, options)["reasoning_effort"].as_s
        .should eq "none"
      body(Liaison::ProtocolKind::Responses, options)["reasoning"]["effort"].as_s
        .should eq "none"
      body(Liaison::ProtocolKind::Anthropic, options)["thinking"]["type"].as_s
        .should eq "disabled"
      body(Liaison::ProtocolKind::Gemini, options)["generationConfig"]["thinkingConfig"]["thinkingBudget"]
        .as_i.should eq 0
    end

    it "is Exact everywhere, being a request every protocol can make" do
      [C::ReasoningUnit::Effort, C::ReasoningUnit::Budget].each do |unit|
        resolve(Liaison::Reasoning::Off.new, unit).should eq M::Outcome::Exact
      end

      ALL.each do |protocol|
        control_loss(
          exchange(protocol, Liaison::Options.new(reasoning: Liaison::Reasoning::Off.new)))
          .should be_nil
      end
    end
  end

  # Models whose thinking is always on reject a request to turn it off, so each
  # protocol's `CANNOT_DISABLE_THINKING` sends the lowest rung instead. The
  # caller asked for none and gets some, which is a loss, so the default policy
  # refuses it.
  describe "off, on a model that cannot turn thinking off" do
    off = Liaison::Options.new(reasoning: Liaison::Reasoning::Off.new)

    it "sends the lowest rung on Anthropic, recorded as Degraded" do
      %w(claude-opus-5-5 claude-fable-5 claude-fable-5-1).each do |model|
        request = body(Liaison::ProtocolKind::Anthropic, off, model)
        request["thinking"]["type"].as_s.should eq "adaptive"
        request["output_config"]["effort"].as_s.should eq "low"

        control_loss(exchange(Liaison::ProtocolKind::Anthropic, off, model))
          .should eq M::Outcome::Degraded
      end
    end

    it "sends the lowest rung on Gemini, recorded as Degraded" do
      request = body(Liaison::ProtocolKind::Gemini, off, "gemini-3.1-pro-preview")
      config = request["generationConfig"]["thinkingConfig"]
      config["thinkingBudget"]?.should be_nil
      config["thinkingLevel"].as_s.should eq "LOW"

      control_loss(exchange(Liaison::ProtocolKind::Gemini, off, "gemini-3.1-pro-preview"))
        .should eq M::Outcome::Degraded
    end

    it "matches the Gemini model name without regard to case" do
      request = body(Liaison::ProtocolKind::Gemini, off, "Gemini-3.1-Pro-Preview")

      request["generationConfig"]["thinkingConfig"]["thinkingLevel"].as_s.should eq "LOW"
    end

    it "is refused under the default policy" do
      expect_raises(C::RefusedError) do
        exchange(Liaison::ProtocolKind::Anthropic, off, "claude-opus-5-5", C::Policy::Compensating)
      end
    end

    it "leaves other models of the same generation disabling it" do
      body(Liaison::ProtocolKind::Anthropic, off, "claude-haiku-5-5")["thinking"]["type"].as_s
        .should eq "disabled"
    end
  end

  # The catalog resolves `Either`, and may only ever resolve it — an entry
  # cannot add a capability or overturn a refusal, which is the test any model
  # catalog has to pass to belong here.
  describe "the model catalog" do
    it "declares the ambiguous protocols ambiguous, and the others not" do
      Liaison::Protocol::Anthropic::PROFILE.reasoning_unit.either?.should be_true
      Liaison::Protocol::Gemini::PROFILE.reasoning_unit.either?.should be_true
      Liaison::Protocol::ChatCompletions::PROFILE.reasoning_unit.effort?.should be_true
      Liaison::Protocol::Responses::PROFILE.reasoning_unit.effort?.should be_true
    end

    it "narrows a legacy model to a budget" do
      C::Catalog.reasoning_unit?("claude-sonnet-4-5").should eq C::ReasoningUnit::Budget
      C::Catalog.reasoning_unit?("gemini-2.5-flash").should eq C::ReasoningUnit::Budget
    end

    # The optimistic default, and the reason it is safe: the exception list is
    # closed and shrinking, so an unknown model is far likelier to be new than
    # ancient.
    it "has no opinion about a model it does not know" do
      C::Catalog.reasoning_unit?("some-model-released-next-year").should be_nil

      profile = C::Catalog.narrow(Liaison::Protocol::Anthropic::PROFILE, "whatever-4.9")
      profile.reasoning_unit.effort?.should be_true
    end

    it "matches spellings exactly rather than by pattern" do
      # An Ollama tag, a Bedrock identifier: three naming schemes, and a
      # pattern over them misfires silently. Unlisted falls through.
      C::Catalog.reasoning_unit?("anthropic.claude-sonnet-4-5-v1:0").should be_nil
      C::Catalog.reasoning_unit?("CLAUDE-SONNET-4-5").should eq C::ReasoningUnit::Budget
    end

    it "leaves an unambiguous protocol alone" do
      profile = C::Catalog.narrow(Liaison::Protocol::ChatCompletions::PROFILE,
        "claude-sonnet-4-5")
      profile.reasoning_unit.effort?.should be_true
    end
  end

  describe "narrowing" do
    it "refuses to widen" do
      expect_raises(ArgumentError) do
        Liaison::Protocol::ChatCompletions::PROFILE
          .with_reasoning_unit(C::ReasoningUnit::Budget)
      end
    end

    it "refuses an override the protocol never spelled" do
      expect_raises(ArgumentError) do
        Liaison::Provider.for(Liaison::Server.new("ollama", "http://localhost:11434"),
          Liaison::ProtocolKind::ChatCompletions,
          reasoning_unit: C::ReasoningUnit::Budget)
      end
    end

    # Azure is where the override is most needed, so the guard matters most
    # there: an ignored `Budget` would look accepted.
    it "refuses an override Azure's protocols never spelled" do
      server = Liaison::Server.new("azure", "https://example.openai.azure.com")

      {Liaison::ProtocolKind::ChatCompletions, Liaison::ProtocolKind::Responses}.each do |protocol|
        expect_raises(ArgumentError) do
          Liaison::Provider.for_azure(server, protocol, "2025-04-01-preview",
            reasoning_unit: C::ReasoningUnit::Budget)
        end
      end
    end

    it "encodes the api version in the path" do
      {Liaison::AzureChatCompletionsAdapter, Liaison::AzureResponsesAdapter}.each do |adapter_class|
        adapter_class.new("2025 04&x=1").path("deployment").should end_with("?api-version=2025+04%26x%3D1")
      end
    end

    it "accepts the unit an Azure protocol already spells" do
      server = Liaison::Server.new("azure", "https://example.openai.azure.com")
      provider = Liaison::Provider.for_azure(server, Liaison::ProtocolKind::Responses,
        "2025-04-01-preview", reasoning_unit: C::ReasoningUnit::Effort)

      provider.profile("some-deployment").reasoning_unit.effort?.should be_true
    end

    # The deployment whose model name says nothing about the model — Azure's
    # case, and the reason the override exists at all.
    it "lets an explicit unit overrule the catalog" do
      adapter = Liaison::AnthropicAdapter.new(nil, C::ReasoningUnit::Budget)
      adapter.narrowed("some-deployment-name").reasoning_unit.budget?.should be_true
    end

    it "lets an explicit unit overrule a catalogued unit" do
      adapter = Liaison::AnthropicAdapter.new(nil, C::ReasoningUnit::Effort)
      adapter.narrowed("claude-sonnet-4-5").reasoning_unit.effort?.should be_true
    end

    # The override answers one axis. Without this, an unsigned foreign tool
    # call maps `Exact` to a Gemini 3 model and draws the 400 the entry
    # exists to prevent.
    it "still applies the catalog's other axes under an explicit unit" do
      adapter = Liaison::GeminiAdapter.new(nil, C::ReasoningUnit::Effort)
      profile = adapter.narrowed("gemini-3.5-flash")

      profile.reasoning_unit.effort?.should be_true
      profile.tool_call_signature_required?.should be_true
    end

    it "keeps the metadata-key narrowing it already did" do
      adapter = Liaison::AnthropicAdapter.new("ollama")
      profile = adapter.narrowed("test-model")

      profile.metadata_key.should eq "ollama"
      profile.reasoning_unit.effort?.should be_true
    end
  end

  # Policy governs history fidelity, and now request fidelity too. Deliberate,
  # and the one part of this worth revisiting if it reads badly: a caller who
  # says "no silent loss" and asks for something the request cannot carry
  # should hear about it.
  describe "policy" do
    it "refuses under strict where the request loses what was asked for" do
      expect_raises(C::RefusedError) do
        exchange(Liaison::ProtocolKind::ChatCompletions,
          Liaison::Options.new(reasoning: Liaison::Reasoning::Budget.new(3000)),
          policy: C::Policy::Strict)
      end
    end

    it "permits a rung rendered as a budget under strict, being Restructured" do
      # The assertion is that this does not raise: Strict permits Restructured,
      # and a rung rendered as a budget is exactly that.
      result = exchange(Liaison::ProtocolKind::Anthropic, effort(Liaison::Reasoning::Effort::Low),
        "claude-sonnet-4-5", policy: C::Policy::Strict)

      JSON.parse(result.body)["thinking"]["budget_tokens"].as_i.should eq 1024
    end
  end

  # Options are a request concern. Two requests differing only in how hard the
  # model was asked to think must describe the same conversation.
  describe "separation from history" do
    it "does not alter the conversation" do
      plain = body(Liaison::ProtocolKind::ChatCompletions, Liaison::Options.new)
      thinking = body(Liaison::ProtocolKind::ChatCompletions,
        effort(Liaison::Reasoning::Effort::High))

      thinking["messages"].to_json.should eq plain["messages"].to_json
    end

    it "refuses a budget of zero or less, which means Off rather than a budget" do
      expect_raises(ArgumentError) { Liaison::Reasoning::Budget.new(0) }
    end
  end
end
