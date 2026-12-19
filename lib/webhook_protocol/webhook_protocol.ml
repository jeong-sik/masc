type t =
  | Masc_v1
  | Standard_v1
  | Github_v1
  | Stripe_v1
  | Slack_v1
  | Discord_v1
  | Linear_v1
  | Hmac_sha256_v1
  | Vercel_v1
  | Bearer_v1
  | Cloudevents_v1
  | Cloudevents_hmac_v1
[@@deriving enumerate]

let to_string = function
  | Masc_v1 -> "masc_v1"
  | Standard_v1 -> "standard_v1"
  | Github_v1 -> "github_v1"
  | Stripe_v1 -> "stripe_v1"
  | Slack_v1 -> "slack_v1"
  | Discord_v1 -> "discord_v1"
  | Linear_v1 -> "linear_v1"
  | Hmac_sha256_v1 -> "hmac_sha256_v1"
  | Vercel_v1 -> "vercel_v1"
  | Bearer_v1 -> "bearer_v1"
  | Cloudevents_v1 -> "cloudevents_v1"
  | Cloudevents_hmac_v1 -> "cloudevents_hmac_v1"

let of_string raw =
  List.find_opt (fun protocol -> String.equal (to_string protocol) raw) all
  |> Option.to_result ~none:"unknown webhook protocol"

(* Standard Webhooks 1.0 symmetric keys: 192–512 bits. *)
let standard_key_bytes_min = 24
let standard_key_bytes_max = 64

let decode_key protocol key = match protocol with
  | Masc_v1 -> if key="" then Error "empty webhook key" else Ok key
  | Standard_v1 ->
      (match String.split_on_char '_' (Secret_text.strip_one_final_newline key) with
       | ["whsec";encoded] ->
           (match Base64.decode encoded with
            | Ok bytes when String.length bytes >= standard_key_bytes_min
                && String.length bytes <= standard_key_bytes_max
                && String.equal encoded (Base64.encode_string bytes) -> Ok bytes
            | Ok _ | Error _ -> Error "invalid Standard Webhooks symmetric key")
       | _ -> Error "invalid Standard Webhooks key serialization")
  | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 ->
      let stripped = Secret_text.strip_one_final_newline key in
      if stripped="" then Error "empty webhook key" else Ok stripped
  | Bearer_v1 | Cloudevents_v1 ->
      let stripped = Secret_text.strip_one_final_newline key in
      if stripped="" then Error "empty webhook key"
      else if not (String.for_all (fun c -> c >= '!' && c <= '~') stripped) then
        Error (to_string protocol ^ " token must contain visible ASCII characters without whitespace or control characters")
      else Ok stripped
