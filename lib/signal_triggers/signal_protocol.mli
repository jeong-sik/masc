(** The 11 webhook protocols the bridge signs for, as [bridge.py] names them
    in [INBOUND_BRIDGE_PROTOCOLS]: every masc inbound protocol but
    [discord_v1], which masc only sends. The server checks the request in
    [Lane_webhook_wire.authenticate_http]. *)

type t =
  | Masc_v1
  | Standard_v1
  | Github_v1
  | Stripe_v1
  | Slack_v1
  | Linear_v1
  | Vercel_v1
  | Cloudevents_v1
  | Cloudevents_hmac_v1
  | Hmac_sha256_v1
  | Bearer_v1

val all : t list
(** In [INBOUND_BRIDGE_PROTOCOLS] order. *)

val to_webhook : t -> Webhook_protocol.t
(** The masc protocol of the same name. *)

val to_string : t -> string
(** {!Webhook_protocol.to_string} of {!to_webhook}. *)

val of_string : string -> t option
(** [None] for [discord_v1] and for a name masc does not know. *)
