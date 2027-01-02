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

type publication = Published of string | Missing | Invalid | Ambiguous
type preview = { summary : string; published : publication }

let property head name =
  let content (node, recovered) =
    if List.mem "property" recovered || List.mem "content" recovered
       || Document.attribute "property" node <> Some name
    then None
    else Some (one_line (Option.value (Document.attribute "content" node) ~default:"")) in
  match List.sort_uniq String.compare (List.filter_map content head) with
  | [ said ] -> Ok said
  | [] -> Error ("the page has no " ^ name)
  | _ :: _ :: _ -> Error ("the page has more than one " ^ name)

(* Ptime accepts leap seconds and arbitrary fractional precision. The
   station's civil times have ordinary seconds and at most microseconds. *)
let publication_time =
  let syntax = Re.Perl.re
      {|[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-5][0-9](\.[0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})|} in
  let complete = Re.compile (Re.seq [ Re.bos; Re.no_group syntax; Re.eos ]) in
  fun content ->
    let value = Json.stripped content in
    if not (Re.execp complete value) then None
    else match Ptime.of_rfc3339 ~strict:true value with
      | Ok (instant, Some offset, _) ->
        let (year, _, _), _ = Ptime.to_date_time ~tz_offset_s:offset instant in
        if year = 0 then None else Some (instant, value)
      | Ok (_, None, _) | Error _ -> None

let publication head =
  (* A later invalid stamp matters even after two different instants. *)
  let rec collect seen = function
    | [] ->
      (match seen with
       | `Absent -> Missing
       | `One (_, first) -> Published first
       | `Conflict -> Ambiguous)
    | (node, _) :: more when Document.attribute "property" node <> Some "article:published_time" ->
      collect seen more
    | (_, _ :: _) :: _ -> Invalid
    | (node, []) :: more ->
      (match Option.bind (Document.attribute "content" node) publication_time with
       | None -> Invalid
       | Some (instant, value) ->
         match seen with
         | `Absent -> collect (`One (instant, value)) more
         | `One (known, _) when Ptime.equal instant known -> collect seen more
         | `One _ | `Conflict -> collect `Conflict more) in
  collect `Absent head

let preview publisher ~address ~headline page =
  let* page = utf_8 page in
  let* head =
    Document.html_head_meta_text ~limits:Feeds.preview_limits page
    |> Result.map_error (fun _ -> "the article exceeded the HTML reader limits") in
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
    else Ok { summary; published = publication head }

let summary publisher ~address ~headline page =
  let+ article = preview publisher ~address ~headline page in
  article.summary
