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

let to_string = function
  | Masc_v1 -> "masc_v1"
  | Standard_v1 -> "standard_v1"
  | Github_v1 -> "github_v1"
  | Stripe_v1 -> "stripe_v1"
  | Slack_v1 -> "slack_v1"
  | Linear_v1 -> "linear_v1"
  | Vercel_v1 -> "vercel_v1"
  | Cloudevents_v1 -> "cloudevents_v1"
  | Cloudevents_hmac_v1 -> "cloudevents_hmac_v1"
  | Hmac_sha256_v1 -> "hmac_sha256_v1"
  | Bearer_v1 -> "bearer_v1"

let of_string name = List.find_opt (fun protocol -> String.equal (to_string protocol) name) all
