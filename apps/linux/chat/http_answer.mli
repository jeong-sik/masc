(** How the app takes the masc server's HTTP answers to chat/stream and to
    the operation lookup, as Chat_operation inputs. A port of the Swift
    client's HTTPAnswer (ChatServer.swift) and ChatServer.lookUp
    (ChatServerReads.swift). *)

type t =
  | Success
  | Unauthorized  (** 401: the token was refused. *)
  | Unavailable  (** 408, 429 or 5xx: the same request may get through later. *)
  | Refused  (** Any other status: the same request gets the same answer. *)

val of_status : int -> t

val event_stream_type : string
(** [text/event-stream]. *)

val stream_input : status:int -> content_type:string option -> Chat_operation.input option
(** What a chat/stream answer's head says; [None] for an event stream to
    read. A 2xx that is not an event stream comes from another kind of
    server, so it is refused. *)

val confirms_absence : keeper:string -> request_id:string -> string -> bool
(** keeper_chat_operation_read.ml [confirms_absence], the rule the TUI reads
    a lookup 404 with (wire_chat_operations.ml [is_absent_operation_error]): the server's error envelope, the
    unknown_operation code, and [absent_operation] naming this Keeper and
    this operation. The envelope has no type in keeper_chat_wire.atd yet
    (RFC stage 2), so it is read here. *)

val lookup : keeper:string -> request_id:string -> status:int -> body:string -> Chat_operation.lookup
(** The answer to [GET /api/v1/keepers/:k/chat/operations/:id]. A 404 is an
    unknown operation only when the body confirms that absence for this
    Keeper and operation; the server also answers 404 while the operation's
    owner starts or stops, and that one is asked again. *)
