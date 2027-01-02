module Json = Addon_records.Json
module Laws = Radio_web_laws
module Public = Radio_search.Public
module Text = Radio_station.Text

open Result.Syntax

let most_found = 12
let usually_found = 8
let longest_words = 160
let longest_link_text = 1024

type answer = Items of Yojson.Safe.t list | No_answer | Bad_request of string

let find db access ~country ~text ~limit =
  if not (String.is_valid_utf_8 text) then Ok (Bad_request "q is not UTF-8 text")
  else
    (* Strip before either limit. Only a link needs more than the words limit. *)
    let text = Text.beginning ~most:longest_link_text (Json.stripped text) in
    let text = match Radio_station.Track.of_link text with
      | Some _ -> text
      | None -> Text.beginning ~most:longest_words text in
    match Laws.discover usually_found most_found (String.equal text "") (Radio_web_query.count limit) with
    | No_search -> Ok (Items [])
    | Bad_limit -> Ok (Bad_request "Invalid limit")
    | Search_for most ->
      let+ { Public.offers; unanswered } = Public.offers db access ~country ~most text in
      match offers, unanswered with
      | [], _ :: _ -> No_answer
      | _, _ -> Items (List.map Radio_web_song.offer offers)

let protocol = `Assoc [ "radio_discover", `Int 1 ]

let exchange db services line =
  let request = function
    | `List [ `String country; `Bool online; `String text; ((`Null | `String _) as size) ] ->
      let* country = Radio_station.Config.country country in
      let limit = match size with `String value -> Some value | _ -> None in
      let access = if online then Public.Online services else Public.Catalog in
      find db access ~country ~text ~limit
    | _ -> Error "Invalid discovery message" in
  match Result.bind (Json.of_string line) request with
  | Ok (Items items) -> `Assoc [ "items", `List items ]
  | Ok No_answer -> `Assoc [ "unavailable", `String "service" ]
  | Ok (Bad_request reason) -> `Assoc [ "invalid", `String reason ]
  | Error _ -> `Assoc [ "unavailable", `String "reader" ]
