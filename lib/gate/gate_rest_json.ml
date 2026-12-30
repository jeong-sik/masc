type t = Yojson.Safe.t

module Keys = Set.Make (String)

(* Walks the whole document, not just its top level: a repeated key nested in
   [user.profile] reaches a reader through [object_field] exactly like one at
   the root, so both have to be rejected at the same point. Slack's
   [emoji.list] has one key per emoji, so an object can hold thousands. *)
let rec first_repeated_key (json : Yojson.Safe.t) : string option =
  match json with
  | `Assoc fields ->
    let rec scan seen = function
      | [] -> None
      | (key, value) :: rest ->
        if Keys.mem key seen
        then Some key
        else (
          match first_repeated_key value with
          | Some _ as repeated -> repeated
          | None -> scan (Keys.add key seen) rest)
    in
    scan Keys.empty fields
  | `List items -> List.find_map first_repeated_key items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> None
;;

let of_yojson ~context json =
  match first_repeated_key json with
  | Some _ -> Error (context ^ ": response repeats an object key")
  | None -> Ok json
;;

let parse ~context body =
  match Safe_ops.parse_json_safe ~context body with
  | Error _ -> Error (context ^ ": malformed JSON response")
  | Ok json -> of_yojson ~context json
;;

(* [List.assoc_opt] returns the first binding for a key. That is the whole
   reason this module exists, and it is safe here only because [parse] has
   already rejected every document in which a key has more than one. *)
let field name (json : t) =
  match json with
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    None
;;

let bool_field name json =
  match field name json with
  | Some (`Bool value) -> Some value
  | Some _ | None -> None
;;

let string_field name json =
  match field name json with
  | Some (`String value) -> Some value
  | Some _ | None -> None
;;

let int_field name json =
  match field name json with
  | Some (`Int value) -> Some value
  | Some _ | None -> None
;;

let object_field name json =
  match field name json with
  | Some (`Assoc _ as value) -> Some value
  | Some _ | None -> None
;;

let list_field name json =
  match field name json with
  | Some (`List items) -> Some items
  | Some _ | None -> None
;;

let string_list_field name json =
  match list_field name json with
  | Some items ->
    List.fold_right
      (fun item acc ->
         match item, acc with
         | `String line, Some lines -> Some (line :: lines)
         | `String _, None -> None
         | ( ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ )
           , (Some _ | None) ) -> None)
      items (Some [])
  | None -> None
;;

let to_yojson json = json
