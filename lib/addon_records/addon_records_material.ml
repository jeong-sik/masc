module Field = Addon_records_field
module Pin = Addon_records_pin

type at = Int of int | Float of float | Text of string | Absent

type t = {
  pin : Pin.t;
  source_id : string;
  sha256 : string;
  author : string option;
  at : at;
  title : string;
  text : string;
}

let ( let* ) = Result.bind
let kind record = Pin.kind record.pin

let at_json = function
  | Int n -> `Int n
  | Float x -> `Float x
  | Text text -> `String text
  | Absent -> `Null

let to_json record =
  `Assoc [ "kind", `String (Pin.Kind.to_string (kind record)); "source_id", `String record.source_id;
           "pin", `String (Pin.to_text record.pin); "sha256", `String record.sha256;
           "author", (match record.author with Some author -> `String author | None -> `Null);
           "at", at_json record.at; "title", `String record.title; "text", `String record.text ]

let string value key =
  match value with
  | `String text -> Ok text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (`Log_error ("material." ^ key ^ " must be a string"))

let of_json value =
  let* fields =
    Field.exact value [ "kind"; "source_id"; "pin"; "sha256"; "author"; "at"; "title"; "text" ] "material" in
  let get key = string (Field.get fields key) key in
  let* kind = get "kind" in
  let* pin = get "pin" in
  let* pin = Pin.parse_named kind pin in
  let* source_id = get "source_id" in
  let* sha256 = get "sha256" in
  let* author = match Field.get fields "author" with
    | `Null -> Ok None
    | (`String _ | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _) as value ->
      Result.map Option.some (string value "author") in
  let* at = match Field.get fields "at" with
    | `Int n -> Ok (Int n)
    | `Float x -> Ok (Float x)
    | `String text -> Ok (Text text)
    | `Null -> Ok Absent
    | `Assoc _ | `Bool _ | `Intlit _ | `List _ -> Error (`Log_error "material.at must be a time or null") in
  let* title = get "title" in
  let* text = get "text" in
  Ok { pin; source_id; sha256; author; at; title; text }

let cited_record ~kind:cited_kind ~source_id ~pin records =
  List.find_opt (fun record ->
    String.equal (Pin.Kind.to_string (kind record)) cited_kind
    && String.equal record.source_id source_id
    && String.equal (Pin.to_text record.pin) pin) records

let holds_quote record quote =
  Addon_records_json.contains record.text ~sub:quote || Addon_records_json.contains record.title ~sub:quote
