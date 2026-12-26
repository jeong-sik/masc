module File = Radio_station.File
module Json = Addon_records.Json
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax
let most_bytes = 8192

type apple = { token : string; origin : string }

(* A signed token has three parts with dots between them. *)
let shortest_part = 8

let is_token text = match String.split_on_char '.' text with
  | [ _; _; _ ] as parts ->
    List.for_all (fun part -> String.length part >= shortest_part && String.for_all Text.key_character part) parts
  | _ -> false

let apple_token ~file =
  let* text = File.secret file ~most:most_bytes in
  match Option.map Json.stripped text with
  | None -> Ok None
  | Some token when is_token token -> Ok (Some token)
  | Some _ -> Error (file ^ " has no Apple Music token")

let apple ~file ~origin =
  let+ found = apple_token ~file in
  Option.map (fun token -> { token; origin }) found

type spotify = { client : string; secret : string }

let longest_word = 256
let is_visible text = text <> "" && String.for_all (function '!' .. '~' -> true | _ -> false) text

let word text =
  if is_visible text && String.length text <= longest_word then Ok text
  else Error "must be one word of at most 256 letters, digits and signs"

let client text =
  let* text = word text in
  if String.contains text ':' then Error "must have no colon" else Ok text

(* A password can stand where a key should be, so no unknown key is named. *)
let only keys table =
  Result.map_error (fun _ -> "it has more than a client_id and a client_secret") (Table.only keys table)

let read_spotify text =
  (* What the parser says may quote the file. *)
  let* document = Result.map_error (fun _ -> "it is not TOML") (Otoml_strings.parse text) in
  let* document = Table.table "the file" document in
  let* () = only [ "spotify" ] document in
  let* login = Table.inside document "spotify" in
  let* () = only [ "client_id"; "client_secret" ] login in
  let* client = Table.required client login "client_id" in
  let* secret = Table.required word login "client_secret" in
  Ok { client; secret }

let spotify ~file =
  let* text = File.secret file ~most:most_bytes in
  match Option.map read_spotify text with
  | None -> Ok None
  | Some (Ok login) -> Ok (Some login)
  | Some (Error reason) -> Error (Printf.sprintf "%s cannot be used: %s" file reason)

let same a b = String.equal a.client b.client && String.equal a.secret b.secret
