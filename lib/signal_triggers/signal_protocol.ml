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

let all =
  [ Masc_v1; Standard_v1; Github_v1; Stripe_v1; Slack_v1; Linear_v1; Vercel_v1; Cloudevents_v1;
    Cloudevents_hmac_v1; Hmac_sha256_v1; Bearer_v1 ]

let to_webhook : t -> Webhook_protocol.t = function
  | Masc_v1 -> Masc_v1
  | Standard_v1 -> Standard_v1
  | Github_v1 -> Github_v1
  | Stripe_v1 -> Stripe_v1
  | Slack_v1 -> Slack_v1
  | Linear_v1 -> Linear_v1
  | Vercel_v1 -> Vercel_v1
  | Cloudevents_v1 -> Cloudevents_v1
  | Cloudevents_hmac_v1 -> Cloudevents_hmac_v1
  | Hmac_sha256_v1 -> Hmac_sha256_v1
  | Bearer_v1 -> Bearer_v1

let of_webhook : Webhook_protocol.t -> t option = function
  | Masc_v1 -> Some Masc_v1
  | Standard_v1 -> Some Standard_v1
  | Github_v1 -> Some Github_v1
  | Stripe_v1 -> Some Stripe_v1
  | Slack_v1 -> Some Slack_v1
  | Discord_v1 -> None
  | Linear_v1 -> Some Linear_v1
  | Hmac_sha256_v1 -> Some Hmac_sha256_v1
  | Vercel_v1 -> Some Vercel_v1
  | Bearer_v1 -> Some Bearer_v1
  | Cloudevents_v1 -> Some Cloudevents_v1
  | Cloudevents_hmac_v1 -> Some Cloudevents_hmac_v1

let to_string protocol = Webhook_protocol.to_string (to_webhook protocol)

let of_string name = Result.fold ~ok:of_webhook ~error:(fun _ -> None) (Webhook_protocol.of_string name)
