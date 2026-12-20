require "json"

module Liaison::Protocol::Responses
  # The request half of the Responses wire form: one flat `input` array of
  # items, where a message, a tool call, its output and a reasoning trace are
  # each an item.
  module Wire
    abstract struct Part
      abstract def to_json(json : JSON::Builder)
    end

    struct TextPart < Part
      getter text : String
      # Input and output text are distinct types on this protocol.
      getter role : String

      def initialize(@text : String, @role : String = "user")
      end

      def type : String
        @role == "assistant" ? "output_text" : "input_text"
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", type
          json.field "text", @text
        end
      end
    end

    struct ImagePart < Part
      getter url : String

      def initialize(media_type : String, base64 : String)
        @url = "data:#{media_type};base64,#{base64}"
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "input_image"
          json.field "image_url", @url
        end
      end
    end

    struct AudioPart < Part
      getter base64 : String
      getter format : String

      def initialize(@base64 : String, @format : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "input_audio"
          json.field "input_audio" do
            json.object do
              json.field "data", @base64
              json.field "format", @format
            end
          end
        end
      end
    end

    struct FilePart < Part
      getter base64 : String
      getter name : String

      def initialize(@base64 : String, @name : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "input_file"
          json.field "filename", @name
          json.field "file_data", @base64
        end
      end
    end

    # An entry in `input`.
    abstract struct Item
      abstract def to_json(json : JSON::Builder)

      # Marks scaffolding invented to make a request legal. Never serialized;
      # export discards it. Export reading JSON from a server recognises it
      # by its markers instead.
      def synthetic? : Bool
        false
      end
    end

    struct MessageItem < Item
      getter role : String
      getter content : Array(Part)
      getter? synthetic : Bool

      def initialize(@role : String, @content : Array(Part), @synthetic : Bool = false)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "message"
          json.field "role", @role
          json.field("content") { json.array { @content.each(&.to_json(json)) } }
        end
      end
    end

    struct FunctionCallItem < Item
      getter call_id : String
      getter name : String
      getter arguments : String

      def initialize(@call_id : String, @name : String, @arguments : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "function_call"
          json.field "call_id", @call_id
          json.field "name", @name
          json.field "arguments", @arguments
        end
      end
    end

    # `output` is a string, so non-text tool results need compensation, as on
    # Chat Completions.
    struct FunctionCallOutputItem < Item
      getter call_id : String
      getter output : String

      def initialize(@call_id : String, @output : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "function_call_output"
          json.field "call_id", @call_id
          json.field "output", @output
        end
      end
    end

    # A reasoning trace. `encrypted_content` is opaque and must be replayed
    # unmodified.
    struct ReasoningItem < Item
      getter id : String?
      getter summary : Array(String)
      getter encrypted_content : String?

      def initialize(@summary : Array(String) = [] of String,
                     @id : String? = nil,
                     @encrypted_content : String? = nil)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "reasoning"
          if value = @id
            json.field "id", value
          end
          json.field("summary") do
            json.array do
              @summary.each do |text|
                json.object do
                  json.field "type", "summary_text"
                  json.field "text", text
                end
              end
            end
          end
          if value = @encrypted_content
            json.field "encrypted_content", value
          end
        end
      end
    end

    struct RefusalItem < Item
      getter reason : String

      def initialize(@reason : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "message"
          json.field "role", "assistant"
          json.field("content") do
            json.array do
              json.object do
                json.field "type", "refusal"
                json.field "refusal", @reason
              end
            end
          end
        end
      end
    end

    # Flat, unlike Chat Completions' nested `function` object.
    struct ToolDeclaration
      getter name : String
      getter description : String?
      getter parameters : String

      def initialize(@name : String, @description : String?, @parameters : String)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "type", "function"
          json.field "name", @name
          @description.try { |text| json.field "description", text }
          json.field("parameters") { json.raw @parameters }
        end
      end
    end

    struct Request
      getter model : String
      getter instructions : String?
      getter input : Array(Item)
      getter tools : Array(ToolDeclaration)
      getter max_output_tokens : Int32?
      # Sent nested under a `reasoning` object.
      getter reasoning_effort : String?
      # Beside the effort: asks for a readable summary of the reasoning, which
      # is otherwise withheld.
      getter reasoning_summary : String?
      # Asks for each reasoning item's encrypted payload, which a stateless
      # caller replays to continue on the same model. Azure has returned it
      # unasked; OpenAI documents it as opt-in.
      getter? include_encrypted_reasoning : Bool
      # A bare string at the top level, as on Chat Completions.
      getter tool_choice : String?
      # Whether the provider keeps the request and its reply. Always sent, since
      # OpenAI's default is to keep them.
      getter? store : Bool
      # Asks for a frame stream. Set by the adapter through `with_stream`, not
      # by the mapper: streaming is about the call, not the session.
      getter? stream : Bool

      def initialize(@model : String, @input : Array(Item), @instructions : String? = nil,
                     @tools : Array(ToolDeclaration) = [] of ToolDeclaration,
                     @max_output_tokens : Int32? = nil,
                     @reasoning_effort : String? = nil,
                     @tool_choice : String? = nil,
                     @stream : Bool = false,
                     @reasoning_summary : String? = nil,
                     @include_encrypted_reasoning : Bool = false,
                     @store : Bool = false)
      end

      # The same request, streamed. A copy rather than a setter, since a setter
      # on a struct edits whichever copy the caller holds.
      def with_stream(value : Bool) : Request
        Request.new(@model, @input, @instructions, @tools,
          @max_output_tokens, @reasoning_effort, @tool_choice, value,
          @reasoning_summary, @include_encrypted_reasoning, @store)
      end

      def to_json(json : JSON::Builder)
        json.object do
          json.field "model", @model
          json.field "store", @store
          if text = @instructions
            json.field "instructions", text
          end
          json.field("input") { json.array { @input.each(&.to_json(json)) } }
          unless @tools.empty?
            json.field("tools") { json.array { @tools.each(&.to_json(json)) } }
          end
          @tool_choice.try { |value| json.field "tool_choice", value }
          @max_output_tokens.try { |value| json.field "max_output_tokens", value }
          @reasoning_effort.try do |value|
            json.field("reasoning") do
              json.object do
                json.field "effort", value
                @reasoning_summary.try { |summary| json.field "summary", summary }
              end
            end
          end
          if @include_encrypted_reasoning
            json.field("include") { json.array { json.string "reasoning.encrypted_content" } }
          end
          # Emitted only when true, so unstreamed bodies match their recorded
          # transcripts.
          json.field "stream", true if @stream
        end
      end

      def to_json : String
        String.build { |io| JSON.build(io) { |json| to_json(json) } }
      end
    end
  end
end
