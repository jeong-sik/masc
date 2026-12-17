type t =
  | Reply of string
  | Hand_over of string

let of_text raw =
  let written s = String.is_valid_utf_8 s && String.trim s <> "" in
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error _ -> Error "the channel decision is not JSON"
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "decision", `String "reply"; "text", `String text ] when written text ->
       Ok (Reply (String.trim text))
     | [ "decision", `String "hand_over"; "reason", `String reason ] when written reason ->
       Ok (Hand_over (String.trim reason))
     | _ -> Error "the channel decision has missing or unsupported fields")
  | _ -> Error "the channel decision is not an object"
;;
