(* See the interface. *)

let encode octets = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet octets

let decode text =
  match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet text with
  | Ok octets -> Ok octets
  | Error (`Msg message) -> Error message
;;
