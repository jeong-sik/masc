module Field = Addon_records_field
module Pin = Addon_records_pin

type t = { source_id : string; pin : Pin.t; quote : string; sha256 : string }

let ( let* ) = Result.bind
let kind source = Pin.kind source.pin

let to_json source =
  `Assoc [ "kind", `String (Pin.Kind.to_string (kind source)); "source_id", `String source.source_id;
           "pin", `String (Pin.to_text source.pin); "quote", `String source.quote;
           "sha256", `String source.sha256 ]

let of_json value =
  let* fields = Field.exact value [ "kind"; "source_id"; "pin"; "quote"; "sha256" ] "source" in
  let get = Field.get fields in
  let* kind = Field.text (get "kind") "source.kind" in
  let* pin = Field.text (get "pin") "source.pin" in
  let* pin = Pin.parse_named kind pin in
  (* Kept byte for byte, spacing included, but whitespace alone cites nothing. *)
  let* quote = match get "quote" with
    | `String quote when not (Addon_records_json.is_blank quote) -> Ok quote
    | `String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
      Error (`Log_error "source.quote must hold more than whitespace") in
  let* source_id = Field.text (get "source_id") "source.source_id" in
  let* sha256 = Field.text (get "sha256") "source.sha256" in
  Ok { source_id; pin; quote; sha256 }
