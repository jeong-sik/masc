type t = { protocol : Signal_protocol.t; key : string }

let protocol secret = secret.protocol
let key secret = secret.key

let strip_one_final_newline value =
  let length = String.length value in
  if length >= 2 && Char.equal value.[length - 2] '\r' && Char.equal value.[length - 1] '\n' then
    String.sub value 0 (length - 2)
  else if length >= 1 && (Char.equal value.[length - 1] '\n' || Char.equal value.[length - 1] '\r') then
    String.sub value 0 (length - 1)
  else value

(* Standard Webhooks 1.0 symmetric keys: 192 to 512 bits. *)
let standard_key_bytes_min = 24
let standard_key_bytes_max = 64

let decode protocol raw =
  match (protocol : Signal_protocol.t) with
  | Masc_v1 -> if raw = "" then Error "empty webhook key" else Ok raw
  | Standard_v1 ->
    (match String.split_on_char '_' (strip_one_final_newline raw) with
     | [ "whsec"; encoded ] ->
       (match Base64.decode encoded with
        | Ok bytes
          when String.length bytes >= standard_key_bytes_min
               && String.length bytes <= standard_key_bytes_max
               && String.equal encoded (Base64.encode_string bytes) -> Ok bytes
        | Ok _ | Error _ -> Error "invalid Standard Webhooks symmetric key")
     | _ -> Error "invalid Standard Webhooks key serialization")
  | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Vercel_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 ->
    let stripped = strip_one_final_newline raw in
    if stripped = "" then Error "empty webhook key" else Ok stripped
  | Bearer_v1 | Cloudevents_v1 ->
    let stripped = strip_one_final_newline raw in
    if stripped = "" then Error "empty webhook key"
    else if not (String.for_all (fun c -> c >= '!' && c <= '~') stripped) then
      Error
        (Signal_protocol.to_string protocol
         ^ " token must contain visible ASCII characters without whitespace or control characters")
    else Ok stripped

let of_string protocol raw = Result.map (fun key -> { protocol; key }) (decode protocol raw)
