type t = { protocol : Signal_protocol.t; key : string }

let protocol secret = secret.protocol
let key secret = secret.key

let of_string protocol raw =
  Result.map (fun key -> { protocol; key }) (Webhook_protocol.decode_key (Signal_protocol.to_webhook protocol) raw)
