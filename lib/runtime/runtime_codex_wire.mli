(** The JSON-RPC lines to and from the app-server: reading one, sending a request, and awaiting its response. *)

type context_submission_method =
  | Thread_start
  | Thread_resume
  | Thread_inject_items
  | Turn_start
  | Dynamic_tool_response
(** Every context-bearing frame MASC writes to Codex stdin. The send site names
    the frame; the method is never re-read from the serialized JSON. A
    [Dynamic_tool_response] answers the app-server's [item/tool/call] with the
    tool's content items. Control traffic (initialize, account and model reads,
    notifications, refusals, elicitation cancels) is not reported. *)

val context_submission_method_label : context_submission_method -> string
(** The JSON-RPC method of a request, or for [Dynamic_tool_response] the
    method of the app-server request it answers. *)

val client_version : string

type wire_message =
  | Response of
      { id : int
      ; result : Yojson.Safe.t
      }
  | Response_error of
      { id : int
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Notification of
      { method_ : string
      ; params : Yojson.Safe.t
      }
  | Server_request of
      { id : Yojson.Safe.t
      ; method_ : string
      ; params : Yojson.Safe.t
      }

val parse_wire_line : string -> (wire_message, Runtime_codex_error.error) result

type context_request = Start_thread | Resume_thread | Inject_items | Start_turn

val context_request_method : context_request -> context_submission_method

(** What [send] writes. A {!context_request} is not one of them: it goes through
    [send_context], which asks first. *)
type outbound_frame =
  | Control
  | Tool_response  (** The answer to the app-server's [item/tool/call]. *)

type io =
  { send : ?on_response_sent:(unit -> unit) -> outbound_frame -> Yojson.Safe.t -> unit
      (** Encodes the frame, then writes it. *)
  ; send_context :
      ?on_write_start:(unit -> unit)
      -> context_request
      -> Yojson.Safe.t
      -> (unit, Runtime_codex_error.error) result
      (** Encodes a request that carries the input, which can wait for a
          worker, asks whether it may still be written, then writes it. A
          refusal is the [Error]. [on_write_start] runs right before the write:
          a failure before it wrote nothing, and after it the delivery is
          unknown. *)
  ; receive : unit -> (wire_message, Runtime_codex_error.error) result
  ; set_receive_phase : Runtime_codex_config.receive_phase -> unit
  }

val send_control_request : io -> id:int -> method_:string -> params:Yojson.Safe.t -> unit

val send_context_request :
  ?on_write_start:(unit -> unit) ->
  io ->
  context_request ->
  id:int ->
  params:Yojson.Safe.t ->
  (unit, Runtime_codex_error.error) result

val send_notification : io -> string -> unit

val reject_server_request : io -> Yojson.Safe.t -> unit

val await_response : io -> id:int -> method_:string -> (Yojson.Safe.t, Runtime_codex_error.error) result

val parse_initialize : Yojson.Safe.t -> (string option, Runtime_codex_error.error) result

val initialize_protocol : io -> (string option, Runtime_codex_error.error) result
