(** What one streamed answer has said so far, for the providers that do not
    number its content blocks: OpenAI-compatible Chat, Ollama, Gemini and OpenAI
    Responses.

    {!t} is a value. A codec reads a chunk as a function from one {!t} to the
    next, and {!advance} keeps the result. A chunk that is refused, or that
    raises, leaves the stream where it was.

    The module is private to the library. Callers use
    {!Streaming.create_openai_stream_state}. *)

open Types

(** When the reasoning channel spoke, for its duration in the telemetry. *)
type thinking =
  | Not_thinking
  | Thinking_since of float
  | Thinking_done

(** Whether a Chat stream may still open with a [MessageStart]. *)
type prelude =
  | Awaiting_reported_metadata
  | Reported_prelude_published
  | Output_without_prelude

type t =
  { blocks : Block_events.t
  ; thinking : thinking
  ; refusal_seen : bool
  ; prelude : prelude  (** Chat *)
  ; gemini_model : Model_id.t option
  ; response_id : string option  (** Responses *)
  ; response_items : Responses_item.t Map.Make(Int).t
      (** Responses: by the place the provider gave the item in its output *)
  }

val with_blocks : (Block_events.t -> Block_events.t) -> t -> t
val emit : sse_event -> t -> t

(** Reads one after the other, up to the first that is refused. *)
val each : ('a -> t -> (t, sse_event) result) -> 'a list -> t -> (t, sse_event) result

(** {1 The reasoning clock} *)

(** The first reasoning of the answer. Later calls change nothing. *)
val start_thinking : t -> t

(** Reasoning that goes on, or comes back after it was over. *)
val resume_thinking : t -> t

val stop_thinking : t -> t

(** {1 The stream} *)

(** Where a stream stands. One sequential decoder owns it; it is never shared
    between fibers or domains. *)
type openai_stream_state

(** The arguments are documented on {!Streaming.create_openai_stream_state}. *)
val create_openai_stream_state
  :  ?provider:string
  -> ?model:string
  -> ?inline_reasoning:bool
  -> ?preserve_inline_content:bool
  -> unit
  -> openai_stream_state

(** Reads a chunk and gives the events it caused. A refused chunk gives the
    refusal and nothing else. *)
val advance
  :  openai_stream_state
  -> (t -> (t, sse_event) result)
  -> sse_event list * Telemetry_event.t option
