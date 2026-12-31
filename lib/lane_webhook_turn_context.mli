(** An inbound connection's explicit choice of structured Keeper input. *)
type t

val parse :
  protocol:Webhook_protocol.t -> installation:bool ->
  deliver_when:Lane_webhook_condition.t -> Yojson.Safe.t -> (t, string) result
(** A list of distinct JSON Pointers, or an operator-owned public PR lookup.
    Arbitrary external strings and containers do not enter the turn. *)

val to_json : t -> Yojson.Safe.t

type get = Github_http.public_get
type batch
val batch : ?get:get -> unit -> batch

val describe :
  batch -> t -> after_read:(unit -> unit) ->
  event:Lane_webhook_github_event.t option -> payload:Yojson.Safe.t -> Yojson.Safe.t
(** No raw fallback. Missing or unsupported fields are marked explicitly. *)
