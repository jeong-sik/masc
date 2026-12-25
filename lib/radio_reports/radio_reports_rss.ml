module Document = Markup_document
module Json = Addon_records.Json
module Text = Radio_station.Text

open Result.Syntax

let named ?(namespace = "") name nodes =
  let is node = match node with
    | Document.Element element -> String.equal element.name name && String.equal element.namespace namespace
    | Document.Text _ -> false in
  List.filter is nodes

let children = function
  | Document.Element { children; _ } -> children
  | Document.Text _ -> []

let opening nodes =
  let rec texts = function
    | Document.Text text :: rest -> text :: texts rest
    | Document.Element _ :: _ | [] -> [] in
  String.concat "" (texts nodes)

let field ?namespace name item = match named ?namespace name (children item) with
  | first :: _ -> opening (children first)
  | [] -> ""

let attribute name ~of_ item = match named of_ (children item) with
  | first :: _ -> Document.attribute name first
  | [] -> None

let published item = Radio_reports_date.read (Json.stripped (field "pubDate" item))

(* The parser also takes several roots and text beside them, which are not XML. *)
let root document =
  let blank = function
    | Document.Text text -> Json.is_blank text
    | Document.Element _ -> false in
  match List.filter (fun node -> not (blank node)) document with
  | [ Document.Element _ ] as root -> root
  | [ Document.Text _ ] | [] | _ :: _ :: _ -> []

let without_mark text = Option.value (Text.after "\xEF\xBB\xBF" text) ~default:text

let items text =
  let odd = List.exists (fun sub -> Json.contains text ~sub) [ "\000"; "<!DOCTYPE"; "<!ENTITY" ] in
  if odd then Error "the publisher's answer is not a plain feed"
  else
    let* document = Document.parse_xml text in
    match List.concat_map (fun rss -> named "channel" (children rss)) (named "rss" (root document)) with
    | [] -> Error "the publisher's answer is not a feed"
    | _ :: _ as channels -> Ok (List.concat_map (fun channel -> named "item" (children channel)) channels)
