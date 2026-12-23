(* See the interface. *)

module Texts = Map.Make (String)

type t = { texts : string Texts.t; bundle_hash : string }

type refusal =
  | Not_json of string
  | Not_an_object
  | Hash_out_of_form of string
  | Duplicate_hash of string
  | Text_not_a_string of string
  | Digest_mismatch of { hash : string; digest : string }

let sha256_hex bytes = Digestif.SHA256.(to_hex (digest_string bytes))
let hash_length = 64
let is_lower_hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let is_hash key =
  String.length key = hash_length && String.for_all is_lower_hex key

(* A key that is not a hash goes into the refusal, so a long one is cut. *)
let shown key =
  if String.length key <= hash_length then key else String.sub key 0 hash_length

let add_entry texts (hash, value) =
  match texts with
  | Error _ as refused -> refused
  | Ok texts -> (
      if not (is_hash hash) then Error (Hash_out_of_form (shown hash))
      else if Texts.mem hash texts then Error (Duplicate_hash hash)
      else
        match value with
        | `String text ->
            let digest = sha256_hex text in
            if String.equal digest hash then Ok (Texts.add hash text texts)
            else Error (Digest_mismatch { hash; digest })
        | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
            Error (Text_not_a_string hash))

let of_file bytes =
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error message -> Error (Not_json message)
  | `Assoc entries ->
      Result.map
        (fun texts -> { texts; bundle_hash = sha256_hex bytes })
        (List.fold_left add_entry (Ok Texts.empty) entries)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      Error Not_an_object

let refusal_to_string = function
  | Not_json message -> "the file is not JSON: " ^ message
  | Not_an_object -> "the file is not a JSON object"
  | Hash_out_of_form key ->
      Printf.sprintf "the key %S is not a SHA-256 in lowercase hex" key
  | Duplicate_hash hash -> Printf.sprintf "the key %s appears twice" hash
  | Text_not_a_string hash ->
      Printf.sprintf "the value of %s is not a string" hash
  | Digest_mismatch { hash; digest } ->
      Printf.sprintf "the text under %s has SHA-256 %s" hash digest

let bundle_hash t = t.bundle_hash
let count t = Texts.cardinal t.texts
let entries t = Texts.bindings t.texts
let app_name = "masc-dashboard"

type unknown = Id_out_of_form | Other_app | Not_in_bundle

(* The three parts of Hive's persistedDocumentHash pattern,
   ^[a-zA-Z0-9_-]{1,64}~[a-zA-Z0-9._-]{1,64}~([A-Za-z]|[0-9]|_){1,128}$. *)
let app_part_max = 64
let version_part_max = 64
let hash_part_max = 128

let is_word_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false

let in_form ~max ~allowed part =
  let length = String.length part in
  length >= 1 && length <= max && String.for_all allowed part

let is_app_char c = is_word_char c || Char.equal c '-'
let is_version_char c = is_app_char c || Char.equal c '.'

let find t id =
  match String.split_on_char '~' id with
  | [ app; version; hash ]
    when in_form ~max:app_part_max ~allowed:is_app_char app
         && in_form ~max:version_part_max ~allowed:is_version_char version
         && in_form ~max:hash_part_max ~allowed:is_word_char hash ->
      if not (String.equal app app_name) then Error Other_app
      else Option.to_result ~none:Not_in_bundle (Texts.find_opt hash t.texts)
  | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | _ :: _ :: _ :: _ :: _ ->
      Error Id_out_of_form

let unknown_to_string = function
  | Id_out_of_form -> "the document id is not <app>~<version>~<hash>"
  | Other_app -> "the document id names another app than " ^ app_name
  | Not_in_bundle -> "the Dashboard bundle of this server has no such document"
