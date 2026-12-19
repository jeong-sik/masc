(** The 11 webhook protocols the bridge signs for, as [bridge.py] names them
    in [INBOUND_BRIDGE_PROTOCOLS]. Each is the name of a masc inbound
    webhook protocol; the server checks the request in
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

val to_string : t -> string
val of_string : string -> t option
