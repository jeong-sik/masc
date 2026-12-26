(** Why Codex says a turn failed. *)

type t

(** [message] is the message of the error whose fields these are. *)
val of_error : message:string -> (string * Yojson.Safe.t) list -> t

(** The failure of a turn whose status is [failed]. A turn that carries no error,
    or an error without a message, still failed. *)
val of_turn : (string * Yojson.Safe.t) list -> t

val to_error
  :  tool_effect_attempted:bool
  -> response_emitted:bool
  -> t
  -> Runtime_codex_error.error

(** The HTTP status (400 to 599) that the fields of an error report. *)
val http_status : (string * Yojson.Safe.t) list -> int option
