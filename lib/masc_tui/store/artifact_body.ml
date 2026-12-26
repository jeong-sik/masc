open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_ui

type row =
  | Html of Html_doc.rendered_line
  | Markdown of Markdown.rendered_line
  | Plain of { gutter : string; continues : bool; text : string }

type plain = Json | Source

type reading = Page | Prose | Unstyled of plain

let reading view (artifact : Wire_artifacts.artifact_entry) =
  match view, Wire_artifacts.artifact_format_of_entry artifact with
  | `Raw_source, (`Html | `Markdown) -> Unstyled Source
  | `Document, `Html -> Page
  | `Document, `Markdown ->
      if Knowledge_documents_store.is_json_artifact artifact then Unstyled Json
      else Prose

let indented_json source =
  match Yojson.Safe.from_string source with
  | json -> Yojson.Safe.pretty_to_string json
  | exception Yojson.Json_error _ -> source

let min_number_width = 4

(* A line is cut at the edge and not between words: every character of a source
   counts. *)
let wrapped ~width ~number ~blank lines =
  let width = Int.max 1 (width - String.length blank) in
  let rows_of_line index line =
    match Grapheme.wrap_line ~width (Text_util.sanitize_literal_line line) with
    | [] -> []
    | first :: rest ->
        Plain { gutter = number (index + 1); continues = false; text = first }
        :: List.map (fun text -> Plain { gutter = blank; continues = true; text }) rest
  in
  List.concat (List.mapi rows_of_line lines)

let json_rows ~width source =
  String.split_on_char '\n' (indented_json source)
  |> wrapped ~width ~number:(fun _ -> "") ~blank:""

let source_rows ~width source =
  let lines = String.split_on_char '\n' source in
  let digits = String.length (Int.to_string (List.length lines)) in
  let number_width = Int.max min_number_width digits in
  wrapped lines ~width
    ~number:(Printf.sprintf "%*d " number_width)
    ~blank:(String.make (number_width + 1) ' ')

(* A frame asks for these rows to draw them, to search them and to measure
   their scroll, and a body can be a whole file. Two are kept because a frame
   draws the Artifacts tab and the media viewer over it, which differ in width.
   Pages and prose are kept by their own renderers. *)
let max_kept_unstyled = 2
let kept_unstyled = Atomic.make []

let unstyled ~width kind source =
  let kept = Atomic.get kept_unstyled in
  let is_asked_for (kind', width', source', _) =
    kind = kind' && Int.equal width width' && String.equal source source'
  in
  match List.find_opt is_asked_for kept with
  | Some (_, _, _, rows) -> rows
  | None ->
      let rows =
        match kind with
        | Json -> json_rows ~width source
        | Source -> source_rows ~width source
      in
      Atomic.set kept_unstyled
        (List.take max_kept_unstyled ((kind, width, source, rows) :: kept));
      rows

let is_blank =
  String.for_all (function
    | ' ' | '\t' | '\n' | '\r' | '\012' -> true
    | _ -> false)

let rows ~theme ~lang ~width (k : Knowledge_state.t) entry =
  let width = Int.max 1 width in
  match Knowledge_documents_store.artifact_detail_for_entry entry k with
  | Some { artifact; content; _ } when not (is_blank content) -> (
      match reading k.artifact_view_mode artifact with
      | Page ->
          Html_doc.render_lines ~theme ~width ~lang content
          |> List.map (fun line -> Html line)
      | Prose ->
          Markdown.render_lines ~theme ~width content
          |> List.map (fun line -> Markdown line)
      | Unstyled kind -> unstyled ~width kind content)
  | Some _ | None -> []

type history_row = Heading of string | Entry of string

let short_sha = Text_util.short_hash ~len:8

let revision_row ~shown (r : Wire_artifacts.artifact_revision_summary) =
  Printf.sprintf "%sr%d · %s · %s · %s"
    (if Int.equal r.revision shown then "● " else "  ")
    r.revision r.title r.author (short_sha r.sha256)

let published_row ~id (a : Wire_artifacts.artifact_entry) =
  Printf.sprintf "%sr%d · %s · %s"
    (if String.equal a.id id then "● " else "  ")
    a.revision
    (if String.equal (String.trim a.title) "" then a.id else a.title)
    (short_sha a.body.sha256)

let history ~lang ~published (k : Knowledge_state.t)
    (entry : Wire_artifacts.artifact_entry) =
  let under heading rows =
    Heading (Say.resolve lang heading) :: List.map (fun row -> Entry row) rows
  in
  match Knowledge_documents_store.artifact_detail_for_entry entry k with
  | Some { artifact; revisions = (_ :: _ as revisions); _ } ->
      List.map (revision_row ~shown:artifact.revision) revisions
      |> under (Say.make ~ko:"리비전 이력 (< / >)" ~en:"Revision History (< / >)")
  | Some { revisions = []; _ } -> (
      match Observed.to_option k.artifacts with
      | Some (_ :: _ :: _ as artifacts) when published ->
          List.map (published_row ~id:entry.id) artifacts
          |> under (Say.make ~ko:"발행 산출물 목록" ~en:"Published Artifacts")
      | Some _ | None -> [])
  | None -> []

let total_rows body history =
  match body, history with
  | [], rows -> List.length rows
  | rows, [] -> List.length rows
  | rows, history -> List.length rows + 1 + List.length history

let text = function
  | Html { image_part = Some _; _ } -> ""
  | Html { text; image_part = None; _ } -> text
  | Markdown line ->
      String.concat ""
        (List.map (fun (span : Markdown.styled_span) -> span.text) line.spans)
  | Plain { text; _ } -> text

(* The first [bytes] of what continues the row before [rows]. *)
let rec continuation ~bytes rows =
  match rows with
  | Plain { continues = true; text; _ } :: rest when bytes > 0 ->
      let length = String.length text in
      if length >= bytes then String.sub text 0 bytes
      else text ^ continuation ~bytes:(bytes - length) rest
  | [] | (Plain _ | Html _ | Markdown _) :: _ -> ""

(* A cut line can hold a match across two rows. The part of it past the first
   row is shorter than the query, so looking that far finds each match in the
   row it starts in and in no other. *)
let matches ~query rows =
  let needle = String.trim query in
  let rec from index found = function
    | [] -> List.rev found
    | row :: rest ->
        let seen = text row ^ continuation ~bytes:(String.length needle - 1) rest in
        from (index + 1)
          (if Text_util.contains_ci ~needle seen then index :: found else found)
          rest
  in
  if String.equal needle "" then [] else from 0 [] rows

type search = {
  query : string;
  found : int list;
  position : int;
  row : int option;
}

let search ~query ~position rows =
  let query = String.trim query in
  if String.equal query "" then None
  else
    let found = matches ~query rows in
    let position = Int.max 0 (Int.min (List.length found - 1) position) in
    Some { query; found; position; row = List.nth_opt found position }
