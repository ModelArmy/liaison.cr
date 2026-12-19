require "./adapter"
require "../protocol/anthropic/mapper"
require "../protocol/anthropic/export"
require "../protocol/anthropic/stream"

module Liaison
  class AnthropicAdapter < Adapter
    def profile : Capability::Profile
      Protocol::Anthropic::PROFILE
    end

    def path(model : String) : String
      "/v1/messages"
    end

    def headers(credential : String?) : HTTP::Headers
      headers = HTTP::Headers{
        "content-type"      => "application/json",
        "anthropic-version" => Protocol::Anthropic::API_VERSION,
      }
      credential.try { |value| headers["x-api-key"] = value }
      headers
    end

    def error_detail(body : String) : String?
      nested_error(body)
    end

    # This protocol requires an output cap: `options.max_output_tokens`, or
    # `Protocol::Anthropic::DEFAULT_MAX_TOKENS` where it is unset.
    def prepare(session : MPSH::Session, model : String, policy : Capability::Policy,
                retention : Capability::ReasoningRetention,
                options : Options = Options.new) : Exchange
      request, report, exporter = build(session, model, policy, retention, options)

      Exchange.new(request.to_json, report, ->(body : String) { exporter.export_reply(body) })
    end

    def prepare_stream(session : MPSH::Session, model : String, policy : Capability::Policy,
                       retention : Capability::ReasoningRetention,
                       options : Options = Options.new) : StreamExchange?
      request, report, exporter = build(session, model, policy, retention, options)

      StreamExchange.new(request.with_stream(true).to_json, report,
        Protocol::Anthropic::Assembler.new(exporter))
    end

    # Maps once for both paths, so the exporter is built from this mapper's
    # `CallIdTable`.
    private def build(session : MPSH::Session, model : String, policy : Capability::Policy,
                      retention : Capability::ReasoningRetention,
                      options : Options)
      mapper = Protocol::Anthropic::Mapper.new(narrowed(model))
      request, report = mapper.map(session, model, policy, retention, options: options)
      {request, report, Protocol::Anthropic::Exporter.new(mapper.calls, mapper.profile.metadata_key)}
    end
  end
end
