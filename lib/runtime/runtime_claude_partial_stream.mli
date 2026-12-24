(** Turns partial message frames into stream events, and completes the text they left short. *)

type partial_phase = Streaming | Wire_stopped | Envelope_complete | Content_closed

type partial_block =
  { identity : Runtime_claude_stream_event.content_block
  ; message_id : string
  ; index : int
  ; channel : Runtime_claude_stream_event.content_channel
  ; buffer : Buffer.t
  ; mutable phase : partial_phase
  }

type partial_stream =
  { mutable message_id : string option
  ; mutable blocks : partial_block list
  ; completed_envelopes : ((string * int), (Runtime_claude_stream_event.content_channel * string)) Hashtbl.t
  }

val partial_stream_event :
  expected_session_id:string -> stream_started:bool ref -> response_emitted:bool ref ->
  on_stream_event:(Runtime_claude_stream_event.stream_event -> unit) option ->
  partial_stream -> (string * Yojson.Safe.t) list -> (unit, Runtime_claude_error.error) result

val partial_stream_scope :
  (string * Yojson.Safe.t) list ->
  (Runtime_claude_frame.assistant_scope, Runtime_claude_error.error) result

val child_partial_stream_event :
  expected_session_id:string -> (string * Yojson.Safe.t) list ->
  (unit, Runtime_claude_error.error) result

val complete_partial_text :
  partial_stream ->
  on_stream_event:(Runtime_claude_stream_event.stream_event -> unit) option ->
  response_emitted:bool ref -> channel:Runtime_claude_stream_event.content_channel ->
  message_id:string option -> uuid:string -> ordinal:int -> string ->
  (unit, Runtime_claude_error.error) result

type input_observer =
  { input_state : Runtime_claude_input_attribution.t
  ; on_input_observation : (Runtime_claude_input_attribution.observation -> unit) option
  }

val emit_input_observation :
  input_observer -> Runtime_claude_input_attribution.observation -> unit

val observe_input :
  input_observer -> session_id:string -> frame:Runtime_claude_input_attribution.frame ->
  (string * Yojson.Safe.t) list -> unit

val observe_partial_input :
  input_observer -> session_id:string -> (string * Yojson.Safe.t) list -> unit
