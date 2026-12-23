module Item = Settings_item
module Names = Set.Make (String)

let ( let* ) = Result.bind
let schema_version = 2

module Document_name = struct
  type t = string

  let plain_segment = function
    | "" | "." | ".." -> false
    | segment ->
      String.for_all
        (fun char -> char <> '\\' && Char.code char >= 0x20 && Char.code char <> 0x7f)
        segment

  let of_string text =
    if String.is_valid_utf_8 text && List.for_all plain_segment (String.split_on_char '/' text)
    then Some text
    else None

  let to_string name = name

  let folder name =
    Option.map
      (fun slash ->
        ( String.sub name 0 slash
        , String.sub name (slash + 1) (String.length name - slash - 1) ))
      (String.index_opt name '/')
end

type document =
  { name : Document_name.t
  ; content : string
  ; sha256 : string
  }

type section =
  { item : Item.t
  ; documents : document list
  }

type origin =
  { masc_version : string
  ; base_path : string
  ; config_root : string
  }

type left_out_reason =
  | Persons_own
  | Not_recognized

type left_out =
  { path : string
  ; reason : left_out_reason
  }

type t =
  { origin : origin
  ; sections : section list
  ; left_out : left_out list
  }

type error =
  | Invalid_json of string
  | Invalid_envelope of string
  | Unsupported_version of int
  | Unknown_item of string
  | Duplicate_item of Item.t
  | Invalid_document_name of
      { item : Item.t
      ; name : string
      }
  | Duplicate_document of
      { item : Item.t
      ; name : Document_name.t
      }
  | Not_text of
      { item : Item.t
      ; name : Document_name.t
      }
  | Digest_mismatch of
      { item : Item.t
      ; name : Document_name.t
      }

let error_to_string = function
  | Invalid_json detail -> "the settings file is not JSON: " ^ detail
  | Invalid_envelope detail -> "the settings file is malformed: " ^ detail
  | Unsupported_version version ->
    Printf.sprintf
      "the settings file has version %d and this server reads version %d"
      version
      schema_version
  | Unknown_item name -> Printf.sprintf "this server knows no settings item %S" name
  | Duplicate_item item -> Item.to_string item ^ ": the item is in the file twice"
  | Invalid_document_name { item; name } ->
    Printf.sprintf "%s: %S is not a document name" (Item.to_string item) name
  | Duplicate_document { item; name } ->
    Printf.sprintf "%s/%s: the document is in the file twice" (Item.to_string item) name
  | Not_text { item; name } ->
    Printf.sprintf "%s/%s: the document is not UTF-8 text" (Item.to_string item) name
  | Digest_mismatch { item; name } ->
    Printf.sprintf "%s/%s: the content does not match its digest" (Item.to_string item) name
;;

let digest content = Agent_core_sha256.(digest_string content |> to_hex)

let map_result f items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      let* value = f item in
      loop (value :: acc) rest
  in
  loop [] items
;;

let document ~item ~name ~content ~sha256 =
  match Document_name.of_string name with
  | None -> Error (Invalid_document_name { item; name })
  | Some name ->
    if not (String.is_valid_utf_8 content)
    then Error (Not_text { item; name })
    else if not (String.equal sha256 (digest content))
    then Error (Digest_mismatch { item; name })
    else Ok { name; content; sha256 }
;;

let section item documents =
  let rec check seen = function
    | [] -> Ok { item; documents }
    | { name; _ } :: rest ->
      if Names.mem name seen
      then Error (Duplicate_document { item; name })
      else check (Names.add name seen) rest
  in
  check Names.empty documents
;;

(* Sections follow the write order whatever order the caller or the file has. *)
let assemble ~origin ~left_out sections =
  let sorted = List.stable_sort (fun a b -> Item.compare a.item b.item) sections in
  let rec check = function
    | first :: (second :: _ as rest) ->
      if Item.compare first.item second.item = 0
      then Error (Duplicate_item first.item)
      else check rest
    | [] | [ _ ] -> Ok { origin; sections = sorted; left_out }
  in
  check sorted
;;

let make ~origin ~left_out sections =
  let* sections =
    map_result
      (fun (item, documents) ->
        let* documents =
          map_result
            (fun (name, content) -> document ~item ~name ~content ~sha256:(digest content))
            documents
        in
        section item documents)
      sections
  in
  assemble ~origin ~left_out sections
;;

let find_section bundle item =
  List.find_opt (fun section -> Item.compare section.item item = 0) bundle.sections
;;

let reason_to_string = function
  | Persons_own -> "persons_own"
  | Not_recognized -> "not_recognized"
;;

let reason_of_string = function
  | "persons_own" -> Some Persons_own
  | "not_recognized" -> Some Not_recognized
  | _ -> None
;;

let document_to_yojson { name; content; sha256 } : Yojson.Safe.t =
  `Assoc [ "name", `String name; "content", `String content; "sha256", `String sha256 ]
;;

let section_to_yojson { item; documents } : Yojson.Safe.t =
  `Assoc
    [ "item", `String (Item.to_string item)
    ; "documents", `List (List.map document_to_yojson documents)
    ]
;;

let left_out_to_yojson { path; reason } : Yojson.Safe.t =
  `Assoc [ "path", `String path; "reason", `String (reason_to_string reason) ]
;;

let to_yojson { origin; sections; left_out } : Yojson.Safe.t =
  `Assoc
    [ "schema_version", `Int schema_version
    ; ( "origin"
      , `Assoc
          [ "masc_version", `String origin.masc_version
          ; "base_path", `String origin.base_path
          ; "config_root", `String origin.config_root
          ] )
    ; "items", `List (List.map section_to_yojson sections)
    ; "left_out", `List (List.map left_out_to_yojson left_out)
    ]
;;

let malformed detail = Error (Invalid_envelope detail)

let object_fields ~where ~keys (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    let rec check seen = function
      | [] ->
        (match List.find_opt (fun key -> not (Names.mem key seen)) keys with
         | Some key -> malformed (Printf.sprintf "%s: field %S is missing" where key)
         | None -> Ok fields)
      | (key, _) :: rest ->
        if not (List.mem key keys)
        then malformed (Printf.sprintf "%s: unknown field %S" where key)
        else if Names.mem key seen
        then malformed (Printf.sprintf "%s: field %S is written twice" where key)
        else check (Names.add key seen) rest
    in
    check Names.empty fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    malformed (where ^ ": expected an object")
;;

let field ~where fields key =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> malformed (Printf.sprintf "%s: field %S is missing" where key)
;;

let string_field ~where fields key =
  let* value = field ~where fields key in
  match (value : Yojson.Safe.t) with
  | `String text -> Ok text
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    malformed (Printf.sprintf "%s: field %S is not a string" where key)
;;

let list_field ~where fields key =
  let* value = field ~where fields key in
  match (value : Yojson.Safe.t) with
  | `List rows -> Ok rows
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `String _ ->
    malformed (Printf.sprintf "%s: field %S is not a list" where key)
;;

let document_of_yojson item json =
  let where = Item.to_string item in
  let* fields = object_fields ~where ~keys:[ "name"; "content"; "sha256" ] json in
  let* name = string_field ~where fields "name" in
  let* content = string_field ~where fields "content" in
  let* sha256 = string_field ~where fields "sha256" in
  document ~item ~name ~content ~sha256
;;

let section_of_yojson json =
  let where = "items" in
  let* fields = object_fields ~where ~keys:[ "item"; "documents" ] json in
  let* name = string_field ~where fields "item" in
  match Item.of_string name with
  | None -> Error (Unknown_item name)
  | Some item ->
    let* rows = list_field ~where:name fields "documents" in
    let* documents = map_result (document_of_yojson item) rows in
    section item documents
;;

let left_out_of_yojson json =
  let where = "left_out" in
  let* fields = object_fields ~where ~keys:[ "path"; "reason" ] json in
  let* path = string_field ~where fields "path" in
  let* reason = string_field ~where fields "reason" in
  match reason_of_string reason with
  | Some reason -> Ok { path; reason }
  | None -> malformed (Printf.sprintf "%s: unknown reason %S" where reason)
;;

let version_of_yojson (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "schema_version" fields with
     | Some (`Int version) when version = schema_version -> Ok ()
     | Some (`Int version) -> Error (Unsupported_version version)
     | Some
         (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
     | None -> malformed "schema_version is not a number")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    malformed "expected an object"
;;

let of_yojson json =
  (* The version is read first, so a file of another version is told apart
     from a damaged one. *)
  let* () = version_of_yojson json in
  let where = "settings file" in
  let* fields =
    object_fields ~where ~keys:[ "schema_version"; "origin"; "items"; "left_out" ] json
  in
  let* origin = field ~where fields "origin" in
  let* origin = object_fields ~where:"origin" ~keys:[ "masc_version"; "base_path"; "config_root" ] origin in
  let* masc_version = string_field ~where:"origin" origin "masc_version" in
  let* base_path = string_field ~where:"origin" origin "base_path" in
  let* config_root = string_field ~where:"origin" origin "config_root" in
  let* rows = list_field ~where fields "items" in
  let* sections = map_result section_of_yojson rows in
  let* left_out = list_field ~where fields "left_out" in
  let* left_out = map_result left_out_of_yojson left_out in
  assemble ~origin:{ masc_version; base_path; config_root } ~left_out sections
;;

let to_string bundle = Yojson.Safe.pretty_to_string (to_yojson bundle) ^ "\n"

let of_string text =
  match Yojson.Safe.from_string text with
  | json -> of_yojson json
  | exception Yojson.Json_error detail -> Error (Invalid_json detail)
;;
