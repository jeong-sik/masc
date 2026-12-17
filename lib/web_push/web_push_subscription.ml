(* See the interface. *)

type endpoint =
  { text : string
  ; audience : Web_push_vapid.audience
  }

let endpoint_of_string text =
  Result.map
    (fun audience -> { text; audience })
    (Web_push_vapid.audience_of_endpoint (Uri.of_string text))
;;

let endpoint_to_string endpoint = endpoint.text
let endpoint_audience endpoint = endpoint.audience
let endpoint_digest endpoint = Digestif.SHA256.(to_hex (digest_string endpoint.text))

type t =
  { id : string
  ; endpoint : endpoint
  ; keys : Web_push_encryption.subscription_keys
  ; account : string
  ; key_id : string
  ; saved_at : float
  }
