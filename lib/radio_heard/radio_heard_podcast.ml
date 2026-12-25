module Json = Addon_records.Json
module Rss = Radio_reports.Rss
module Text = Radio_station.Text

open Result.Syntax

type episode = { guid : string; title : string option; aired_at : int option; sound : string }

let longest_title = 200
let longest_guid = 1024

(* Of two with the same date, the one that stands first. *)
let latest items =
  let later found item = match found, Rss.published item with
    | Some (_, before), Some at when at <= before -> found
    | (Some _ | None), Some at -> Some (item, at)
    | (Some _ | None), None -> found in
  match List.fold_left later None items with
  | Some (item, at) -> Some (item, Some at)
  | None -> Option.map (fun item -> item, None) (List.nth_opt items 0)

let newest text =
  let* () = if String.is_valid_utf_8 text then Ok () else Error "the feed is not UTF-8 text" in
  let* items = Rss.items (Rss.without_mark text) in
  match latest items with
  | None -> Error "the feed has no episode"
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
