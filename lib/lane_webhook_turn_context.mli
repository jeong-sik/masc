(** An inbound connection's explicit choice of structured Keeper input. *)
type t

val parse :
  protocol:Webhook_protocol.t -> installation:bool ->
  deliver_when:Lane_webhook_condition.t -> Yojson.Safe.t -> (t, string) result
(** Distinct JSON Pointers or an installation-owned public PR receipt.
    Only the explicit lookup mode requests a current observation. *)

val to_json : t -> Yojson.Safe.t

type projection = private
  | Local of Yojson.Safe.t
  | Observe_pull of Lane_webhook_public_pull.request

val project :
  t -> event:Lane_webhook_github_event.t option -> payload:Yojson.Safe.t -> projection
(** Pure selection. Receipt-only mode, missing or unsupported fields and
    an invalid source stay local even if a batch already has an answer. *)

val observed :
  Lane_webhook_public_pull.request -> Lane_webhook_public_pull.observation -> Yojson.Safe.t
(** Present the public observation alongside this delivery's own facts. *)
