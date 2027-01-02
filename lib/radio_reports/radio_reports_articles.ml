module Document = Markup_document
module Feeds = Radio_reports_feeds
module Json = Addon_records.Json
module Rss = Radio_reports_rss
module Text = Radio_station.Text

open Result.Syntax

type t = {
  address : string;
  headline : string;
  published_at : float;
  expires_at : float;
}

let longest_headline = 140
let longest_summary = 1200

(* The most bytes of a feed or a page. *)
let longest_answer = 2 * 1024 * 1024
let one_line text = String.concat " " (Json.words text)

let utf_8 text =
  if String.length text > longest_answer then Error "the publisher's answer is too long"
  else if String.is_valid_utf_8 text then Ok (Rss.without_mark text)
  else Error "the publisher's answer is not UTF-8 text"

(* -- Feeds. -- *)

let published publisher item = match Feeds.date_field publisher with
  | Dc_date ->
    let date = Rss.field ~namespace:"http://purl.org/dc/elements/1.1/" "date" item in
    (match Ptime.of_rfc3339 (Json.stripped date) with
     | Ok (instant, _, _) -> Some (Ptime.to_float_s instant)
     | Error _ -> None)
  | Pub_date -> Option.map float_of_int (Radio_reports_date.read (Rss.date item))

let marked_up text = String.exists (function '<' | '>' -> true | _ -> false) text

let article (feed : Feeds.t) item =
  let link = Json.stripped (Rss.field "link" item) in
  let address = Option.value (Filename.chop_suffix_opt ~suffix:feed.campaign link) ~default:link in
  if not (Feeds.is_article feed.publisher address) then None
  else match published feed.publisher item, Text.plain ~most:longest_headline (Rss.field "title" item) with
    | Some published_at, Ok headline when not (marked_up headline) ->
      Some { address; headline; published_at; expires_at = published_at +. float_of_int feed.lifetime }
    | (Some _ | None), (Ok _ | Error _) -> None

module Editions = Set.Make (struct
  type t = string * float * string
  let compare = Stdlib.compare
end)

let read feed text =
  let* text = utf_8 text in
  let* items = Rss.items text in
  (* The set records identity only. Preserve the first spelling and the
     publisher's order among different headlines issued at the same time. *)
  let keep ((seen, kept) as previous) item =
    match article feed item with
    | None -> previous
    | Some row ->
      let key = row.address, row.published_at, one_line row.headline in
      if Editions.mem key seen then previous else Editions.add key seen, row :: kept in
  let _, reversed = List.fold_left keep (Editions.empty, []) items in
  Ok (List.stable_sort (fun a b -> Float.compare b.published_at a.published_at) (List.rev reversed))

(* -- Pages. -- *)

let property head name =
  let content node = match node with
    | Document.Element { name = "meta"; _ } when Document.attribute "property" node = Some name ->
      Some (one_line (Option.value (Document.attribute "content" node) ~default:""))
    | Document.Element _ | Document.Text _ -> None in
  match List.sort_uniq String.compare (List.filter_map content head) with
  | [ said ] -> Ok said
  | [] -> Error ("the page has no " ^ name)
  | _ :: _ :: _ -> Error ("the page has more than one " ^ name)

let summary publisher ~address ~headline page =
  let* page = utf_8 page in
  let head = Document.html_head page in
  let headline = one_line headline in
  let* its_address = property head "og:url" in
  let* its_title = property head "og:title" in
  let* its_headline = Text.plain ~most:longest_headline (Feeds.page_title publisher its_title) in
  if not (String.equal its_address address && String.equal its_headline headline) then
    Error "the article has changed"
  else
    let* its_summary = property head "og:description" in
    let* summary = Text.plain ~most:longest_summary its_summary in
    if String.equal summary headline || marked_up summary
       || not (List.exists Text.letter_or_number (Text.scalars summary))
    then Error "the publisher wrote no summary"
    else Ok summary
