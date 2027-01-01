(** An inbound connection's explicit choice of structured Keeper input. *)
type t

val parse :
  protocol:Webhook_protocol.t -> installation:bool ->
  deliver_when:Lane_webhook_condition.t -> Yojson.Safe.t -> (t, string) result
(** A list of distinct JSON Pointers, or an operator-owned public PR lookup.
    Arbitrary external strings and containers do not enter the turn. *)

val to_json : t -> Yojson.Safe.t

type projection = private
  | Local of Yojson.Safe.t
  | Observe_pull of Lane_webhook_public_pull.request

val project :
  t -> event:Lane_webhook_github_event.t option -> payload:Yojson.Safe.t -> projection
(** Pure selection. Missing or unsupported fields and an invalid source
    are local answers. They cannot request a network or cached read. *)

val observed :
  Lane_webhook_public_pull.request -> Lane_webhook_public_pull.observation -> Yojson.Safe.t
(** Present the public observation alongside this delivery's own facts. *)
