require "./adapter"
require "../protocol/responses/mapper"
require "../protocol/responses/export"
require "../protocol/responses/stream"

module Liaison
  class ResponsesAdapter < Adapter
    # Whether the provider keeps each request and reply; see
    # `Protocol::Responses::Mapper`.
    getter? store : Bool

    def initialize(vendor : String? = nil, reasoning_unit : Capability::ReasoningUnit? = nil,
                   @store : Bool = false)
      super(vendor, reasoning_unit)
    end

    def profile : Capability::Profile
      Protocol::Responses::PROFILE
    end

    def path(model : String) : String
      "/v1/responses"
    end

    def headers(credential : String?) : HTTP::Headers
      bearer(credential)
    end

    def error_detail(body : String) : String?
      nested_error(body)
    end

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
        Protocol::Responses::Assembler.new(exporter))
    end

    # Maps once for both paths, so the exporter is built from this mapper's
    # `CallIdTable`.
    private def build(session : MPSH::Session, model : String, policy : Capability::Policy,
                      retention : Capability::ReasoningRetention,
                      options : Options)
      mapper = Protocol::Responses::Mapper.new(narrowed(model), store: @store)
      request, report = mapper.map(session, model, policy, retention, options)
      {request, report, Protocol::Responses::Exporter.new(mapper.calls, mapper.profile.metadata_key)}
    end
  end
end
