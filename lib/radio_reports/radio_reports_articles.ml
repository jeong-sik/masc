module Document = Markup_document
module Feeds = Radio_reports_feeds
module Json = Addon_records.Json
module Text = Radio_station.Text

let ( let* ) = Result.bind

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

(* The byte order mark that a file may start with. *)
let without_mark text = Option.value (Text.after "\xEF\xBB\xBF" text) ~default:text

let utf_8 text =
  if String.length text > longest_answer then Error "the publisher's answer is too long"
  else if String.is_valid_utf_8 text then Ok (without_mark text)
  else Error "the publisher's answer is not UTF-8 text"

(* -- Feeds. -- *)

let named ?(namespace = "") name nodes =
  let is node = match node with
    | Document.Element element -> String.equal element.name name && String.equal element.namespace namespace
    | Document.Text _ -> false in
  List.filter is nodes

let children = function
  | Document.Element { children; _ } -> children
  | Document.Text _ -> []

(* A field is the text before any element in it. *)
let opening nodes =
  let rec texts = function
    | Document.Text text :: rest -> text :: texts rest
    | Document.Element _ :: _ | [] -> [] in
  String.concat "" (texts nodes)

let field ?namespace name item = match named ?namespace name (children item) with
  | first :: _ -> opening (children first)
  | [] -> ""

let published (publisher : Feeds.publisher) item = match publisher with
  | Khan ->
    let date = field ~namespace:"http://purl.org/dc/elements/1.1/" "date" item in
    (match Ptime.of_rfc3339 (Json.stripped date) with
     | Ok (instant, _, _) -> Some (Ptime.to_float_s instant)
     | Error _ -> None)
  | Seoul | Yonhap | Donga -> Option.map float_of_int (Radio_reports_date.read (Json.stripped (field "pubDate" item)))

(* The parser also takes several roots and text beside them, which are not XML. *)
let root document =
  let blank = function
    | Document.Text text -> Json.is_blank text
    | Document.Element _ -> false in
  match List.filter (fun node -> not (blank node)) document with
  | [ Document.Element _ ] as root -> root
  | [ Document.Text _ ] | [] | _ :: _ :: _ -> []

let marked_up text = String.exists (function '<' | '>' -> true | _ -> false) text

let article (feed : Feeds.t) item =
  let link = Json.stripped (field "link" item) in
  let address = Option.value (Filename.chop_suffix_opt ~suffix:feed.campaign link) ~default:link in
  if not (Feeds.is_article feed.publisher address) then None
  else match published feed.publisher item, Text.plain ~most:longest_headline (field "title" item) with
    | Some published_at, Ok headline when not (marked_up headline) ->
      Some { address; headline; published_at; expires_at = published_at +. float_of_int feed.lifetime }
    | (Some _ | None), (Ok _ | Error _) -> None

let same a b =
  String.equal a.address b.address && Float.equal a.published_at b.published_at
  && String.equal (one_line a.headline) (one_line b.headline)

let read feed text =
  let* text = utf_8 text in
  let odd = List.exists (fun sub -> Json.contains text ~sub) [ "\000"; "<!DOCTYPE"; "<!ENTITY" ] in
  if odd then Error "the publisher's answer is not a plain feed"
  else
    let* document = Document.parse_xml text in
    match List.concat_map (fun rss -> named "channel" (children rss)) (named "rss" (root document)) with
    | [] -> Error "the publisher's answer is not a feed"
    | _ :: _ as channels ->
      let items = List.concat_map (fun channel -> named "item" (children channel)) channels in
      let keep kept article = if List.exists (same article) kept then kept else article :: kept in
      let articles = List.rev (List.fold_left keep [] (List.filter_map (article feed) items)) in
      Ok (List.stable_sort (fun a b -> Float.compare b.published_at a.published_at) articles)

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
