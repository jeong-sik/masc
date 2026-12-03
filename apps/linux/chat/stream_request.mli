(** The chat/stream request of one message, and the body of each POST of
    its operation. A port of the Swift client's StreamRequest. *)

type t = Keeper_chat_wire_t.keeper_chat_stream_request

val make : keeper:string -> request_id:string -> message:string -> t
(** A new message to [keeper], with nothing else set. *)

val body : t -> since_seq:int option -> string
(** The request written with since_seq set. A resume sends the first
    request again with only since_seq changed, so the admission the server
    compares (keeper_chat_operation.ml admission_digest) matches. *)

val of_body : string -> (t, string) result
(** A saved record's body read back: exactly one JSON value of the
    request's shape, or the reader's words. *)
