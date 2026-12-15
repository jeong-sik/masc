(** CloudEvents 1.0 single-event HTTP binding. The host authenticates the
    request before decoding. Context is data, never an installation,
    principal, navigation target or source of permissions. *)
type mode = Structured | Binary
type t

val decode :
  allow_binary:bool -> headers:(string * string) list -> body:string ->
  (t * Yojson.Safe.t, string) result
(** The decoded payload is the complete JSON event in either mode. Opaque
    bytes use [data_base64]. No batch negotiation or remote schema reads. *)

val mode : t -> mode
val source : t -> string
val id : t -> string
val event_type : t -> string
val occurred_at : t -> float option
val delivery_id : t -> string
(** Digest of the exact source and ID pair, before installation scoping. *)

val storage : t -> string
val restore : string -> (t, string) result
val payload : t -> body:string -> (Yojson.Safe.t, string) result
(** Reconstruct the event from authenticated context and exact body bytes.
    For structured mode, the body must agree with its original context. *)
