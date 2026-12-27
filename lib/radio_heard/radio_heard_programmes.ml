module Hints = Voice_transcription_hints
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type programme = {
  id : string;
  title : string;
  publisher : string;
  page : string;
  feed : string;
  hints : Hints.t;
  minutes : int;
}

type t = { keep_hours : int; programmes : programme list }

let file = "heard-programmes.toml"
let most_bytes = 64 * 1024
let longest_name = 160

(* The operator settled on two days at most (RFC, section 8). *)
let most_keep_hours = 48

(* A transcriber has thirty seconds to answer. Ten minutes took it 9 to 16
   seconds on 25 December 2026. *)
let most_minutes = 15
let usual_minutes = 10

let kind = function
  | "podcast" -> Ok ()
  | (_ : string) -> Error "it must be podcast"

let programme index row =
  let* row = Table.table (Printf.sprintf "%s, programme %d" file (index + 1)) row in
  let* () =
    Table.only [ "id"; "kind"; "title"; "publisher"; "page"; "url"; "languages"; "names"; "minutes" ] row in
  let* id = Table.required Text.slug row "id" in
  let* () = Table.required kind row "kind" in
  let* title = Table.required (Text.plain ~most:longest_name) row "title" in
  let* publisher = Table.required (Text.plain ~most:longest_name) row "publisher" in
  let* page = Table.required Text.https_url row "page" in
  let* feed = Table.required Text.https_url row "url" in
  let* languages = Table.texts Result.ok row "languages" in
  let* names = Table.texts Result.ok row "names" in
  let* hints = Result.map_error (Printf.sprintf "%s: %s" row.place) (Hints.make ~languages ~names) in
  let+ minutes = Table.whole ~least:1 ~most:most_minutes ~default:usual_minutes row "minutes" in
  { id; title; publisher; page; feed; hints; minutes }

let of_text text =
  let* document = Result.map_error (Printf.sprintf "%s: %s" file) (Otoml_strings.parse text) in
  let* document = Table.table file document in
  let* () = Table.only [ "keep_hours"; "programme" ] document in
  let* keep_hours = Table.whole ~least:1 ~most:most_keep_hours ~default:most_keep_hours document "keep_hours" in
  let* rows = Table.items document "programme" in
  let* programmes = Masc_result_list.mapi programme rows in
  let twice of_one = Addon_records.Json.repeated (List.map of_one programmes) in
  (* An episode is known by the id of its programme, so a feed under two ids is
     transcribed and paid for twice. *)
  match twice (fun programme -> programme.id), twice (fun programme -> programme.feed) with
  | Some id, _ -> Table.error "two programmes have the id %s" id
  | None, Some feed -> Table.error "two programmes have the url %s" feed
  | None, None -> Ok { keep_hours; programmes }

let read folder =
  let* text = Radio_station.File.read (Filename.concat folder file) ~most:most_bytes in
  Option.fold ~none:(Ok { keep_hours = most_keep_hours; programmes = [] }) ~some:of_text text

let chosen t id = List.exists (fun programme -> String.equal programme.id id) t.programmes
