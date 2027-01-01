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

(** The app-server repeats inline images in user message notifications. *)
module Reader : sig
  type t
  type line

  val of_flow : max_size:int -> _ Eio.Flow.source -> t
  (** The bound includes the end of a line. *)

  val after_turn_start : t -> thread_id:string -> image_urls:string list -> t
  (** Switch once, after the complete turn request was written. Use only the
      returned reader from then on. Its extra space covers one copy of each
      submitted URL in order, only in this thread's user message. *)

  val next : t -> line
  (** Read within the caller's deadline, retaining any following lines. *)

  val decode : line -> (wire_message, Runtime_codex_error.error) result
  (** Parse and check the image echo outside the read deadline. *)
end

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
  ; turn_dispatched : thread_id:string -> image_urls:string list -> unit
      (** Ends the admission deadline and registers the inline URLs from
          the completed write for the two user message notifications. *)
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
