require "../../capability/profile"
require "../../reasoning"

module Liaison::Protocol::Anthropic
  METADATA_KEY = "anthropic"
  NAME         = "anthropic"

  # Required by the protocol, with no default. Overridable per request.
  DEFAULT_MAX_TOKENS = 4096

  # Sent as `anthropic-version` on every request, which the endpoint requires.
  # Pinned, since a new version can change the response shapes these readers
  # expect.
  API_VERSION = "2023-06-01"

  # The API rejects a smaller budget outright.
  MIN_THINKING_BUDGET = 1024

  # Models that take adaptive thinking but do not think unless asked, per
  # Anthropic's per-model thinking table: with no `thinking` field, thinking is
  # off here and adaptive on every Claude 5 model. So reasoning requested by
  # effort is sent with `thinking: {type: adaptive}`, and with no reasoning
  # requested nothing is, rather than switch thinking on uninvited. A list of
  # the past, so it only shrinks. Budget-only models are in
  # `Capability::Catalog::BUDGET_ONLY`.
  THINKING_OFF_BY_DEFAULT = Set{
    "claude-opus-4-6",
    "claude-opus-4-7",
    "claude-opus-4-8",
    "claude-sonnet-4-6",
  }

  # Models that reject `thinking: {type: "disabled"}` (`"thinking.type.disabled"
  # is not supported for this model`, recorded in `spec/live/anthropic_spec.cr`),
  # their thinking being always on. `Reasoning::Off` becomes the lowest rung,
  # recorded as `Degraded`. Exact names, added only on a live rejection, as
  # Gemini's list of the same name.
  CANNOT_DISABLE_THINKING = Set{
    "claude-opus-5-5",
    "claude-fable-5",
    "claude-fable-5-1",
  }

  # A named rung rendered as a token budget, for deployments that take only a
  # budget. `Restructured` rather than `Degraded`: Anthropic presents these
  # rungs itself, and the figures follow its budget guidance (start near the
  # 1,024 floor; 16,000 or more for complex work; batch processing beyond
  # 32,000).
  #
  # `Max` has no fixed number: it resolves to one under the request's output
  # cap, since a budget must leave room for the answer.
  REASONING_BUDGETS = {
    Reasoning::Effort::Low    => 1024,
    Reasoning::Effort::Medium => 4096,
    Reasoning::Effort::High   => 16_000,
    Reasoning::Effort::XHigh  => 32_000,
    Reasoning::Effort::Max    => Int32::MAX,
  }

  # The most capable target and the strictest validator. Tool results take
  # nested blocks, so a tool returning a screenshot is native here. No audio:
  # a voice note degrades to its transcript, or is refused without one.
  PROFILE = Capability::Profile.new(
    provider: NAME,
    accepted_media: {
      MPSH::BlockKind::Image    => Set{"image/png", "image/jpeg", "image/gif", "image/webp"},
      MPSH::BlockKind::Document => Set{"application/pdf"},
    },
    binary_form: Capability::BinaryForm::Native,
    # Which unit depends on the model: `thinking.budget_tokens` is the only
    # mode up to Claude Sonnet and Haiku 4.5, deprecated on 4.6 and rejected
    # from 4.7, where `output_config.effort` replaces it. `Catalog` resolves
    # it per model.
    reasoning_unit: Capability::ReasoningUnit::Either,
    tool_calls: Capability::ToolCallForm::Block,
    tool_results: Capability::ToolResultForm::Blocks,
    server_executed: true,
    refusal_channel: false,
    can_synthesize_user_message: true,
    # A `thinking` block without `signature` fails the request schema,
    # wherever it came from (recorded in `spec/live/anthropic_spec.cr`).
    reasoning_signature_required: true,
    # With thinking on, Anthropic documents that the thinking block of the
    # turn awaiting a tool result must be sent back with it.
    tool_loop_reasoning_required: true
  )
end
