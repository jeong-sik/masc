module Date = Radio_reports.Date
module Json = Addon_records.Json
module Rss = Radio_reports.Rss
module Text = Radio_station.Text

open Result.Syntax

type episode = { guid : string; title : string option; aired_at : int option; sound : string }

let longest_title = 200
let longest_guid = 1024
let longest_date = 100

let out ~now item = match Rss.date item with
  | "" -> Ok (Some (item, None))
  | date ->
    (match Date.read_universal date with
     | Some at -> Ok (if at <= now then Some (item, Some at) else None)
     | None ->
       let shown = Result.fold (Text.plain ~most:longest_date date) ~ok:(( ^ ) ": ") ~error:(fun _ -> "") in
       Error ("the feed has a date that cannot be read" ^ shown))

(* Of two with the same date, the one that stands first. *)
let later found (item, at) = match found, at with
  | Some (_, Some before), Some at when at <= before -> found
  | Some _, None -> found
  | (Some _ | None), (Some _ | None) -> Some (item, at)

let newest ~now text =
  let* () = if String.is_valid_utf_8 text then Ok () else Error "the feed is not UTF-8 text" in
  let* items = Rss.items (Rss.without_mark text) in
  let* episodes = Masc_result_list.map (out ~now) items in
  match List.fold_left later None (List.filter_map Fun.id episodes) with
  | None -> Error "the feed has no episode that is out"
  | Some (item, aired_at) ->
    let guid = Json.stripped (Rss.field "guid" item) in
    let* () =
      if guid = "" || String.length guid > longest_guid then Error "the newest episode of the feed has no usable guid"
      else Ok () in
    let* sound = match Rss.attribute "url" ~of_:"enclosure" item with
      | Some address -> Text.https_url (Json.stripped address)
      | None -> Error "the newest episode of the feed has no recording" in
    let title = Result.to_option (Text.plain ~most:longest_title (Rss.field "title" item)) in
    Ok { guid; title; aired_at; sound }
