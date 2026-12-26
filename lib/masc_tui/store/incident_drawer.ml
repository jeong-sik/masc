open Masc_tui_core
open Masc_tui_protocol
module Card = Masc_tui_ui.Card
module Json_tree = Masc_tui_ui.Json_tree
module Layout = Masc_tui_ui.Layout

let card (screen : Rect.t) =
  let h = Int.max 0 (screen.h - 2) in
  if screen.w >= 110 then
    let w = Int.min 94 (screen.w * 2 / 3) in
    Rect.make ~x:(Rect.right screen - w - 1) ~y:(screen.y + 1) ~w ~h
  else Rect.centered ~outer:screen ~w:(Int.max 0 (screen.w - 2)) ~h

type inside = {
  bar : Rect.t;
  body : Rect.t;
  pad_x : int;
}

let inside (inner : Rect.t) =
  let pad_x = if inner.w >= 56 then 2 else 1 in
  let bar, body = Rect.split_v inner ~top_h:1 in
  { bar = Card.pad_inner ~pad_x bar; body; pad_x }

type words =
  | Tree of { lead : string option; lines : Json_tree.line list }
  | Prose of string

type detail = {
  heading : Rect.t;
  lead_line : Rect.t;
  text : Rect.t;
  words : words;
}

type t =
  | Nothing
  | Browse of {
      list : Rect.t;
      rule : Rect.t;
      incident : Health.incident;
      detail : detail;
    }
  | Whole of {
      incident : Health.incident;
      detail : detail;
      rule : Rect.t;
      logs : Rect.t;
      related : Wire_infra.system_log_entry list;
    }
  | Raw of { rect : Rect.t; lines : Json_tree.line list }

let status_label = function
  | Health.Resolved -> Say.make ~ko:"해결됨" ~en:"RESOLVED"
  | Health.Retried -> Say.make ~ko:"재시도됨" ~en:"RETRIED"
  | Health.Superseded -> Say.make ~ko:"대체됨" ~en:"SUPERSEDED"
  | Health.Dismissed -> Say.make ~ko:"숨김" ~en:"DISMISSED"

let source_id = function
  | Health.Source_keeper name -> "keeper:" ^ name
  | Health.Source_runtime id -> "runtime:" ^ id
  | Health.Source_sandbox name -> "sandbox:" ^ name
  | Health.Source_client_http -> "client_http"
  | Health.Source_stream -> "sse_stream"

let related_logs (m : Model.t) (incident : Health.incident) =
  match incident.source with
  | Health.Source_keeper name | Health.Source_sandbox name ->
      List.filter
        (fun (e : Wire_infra.system_log_entry) ->
          Option.equal String.equal e.keeper (Some name)
          || String.equal e.module_name name)
        m.infra.logs
  | Health.Source_runtime _ | Health.Source_client_http | Health.Source_stream ->
      m.infra.logs

let words (incident : Health.incident) =
  match Detail_text.extract_embedded_json incident.detail with
  | Some (lead, json) ->
      Tree
        {
          lead = Option.map Chat_secrets.scrub_secrets_in_text lead;
          lines = Json_tree.flatten ~max_depth:4 ~redact_secrets:true json;
        }
  | None -> Prose (Chat_secrets.scrub_secrets_in_text incident.detail)

let raw_lines ~lang (incident : Health.incident) =
  let words text = `String (Chat_secrets.scrub_secrets_in_text text) in
  let detail =
    match Detail_text.extract_embedded_json incident.detail with
    | Some (Some lead, json) -> [ ("detail_prefix", words lead); ("detail", json) ]
    | Some (None, json) -> [ ("detail", json) ]
    | None -> [ ("detail", words incident.detail) ]
  in
  Json_tree.flatten ~max_depth:5 ~redact_secrets:true
    (`Assoc
       ([
          ("id", `Int incident.id);
          ( "occurred_at"
          , `String (Wire_common.format_unix_rfc3339 incident.occurred_at_unix) );
          ("source", `String (source_id incident.source));
          ("status", `String (Say.resolve lang (status_label incident.status)));
          ("summary", `String (Say.resolve lang incident.summary));
        ]
       @ detail))

let detail ~heading (rect : Rect.t) incident =
  let words = words incident in
  let lead_h =
    match words with
    | Tree { lead = Some _; _ } when rect.h >= 2 -> 1
    | Tree { lead = Some _ | None; _ } | Prose _ -> 0
  in
  let lead_line, text = Rect.split_v rect ~top_h:lead_h in
  { heading; lead_line; text; words }

let browse ~pad_x (body : Rect.t) incident =
  let list, below =
    if body.h < 10 then (body, Rect.empty)
    else
      match Layout.split_v ~gap:1 body [ Layout.Ratio 0.45; Layout.Flex 1 ] with
      | [ list; below ] -> (list, below)
      | _ -> (body, Rect.empty)
  in
  let rule =
    if Rect.is_empty below then Rect.empty
    else Rect.make ~x:body.x ~y:(below.y - 1) ~w:body.w ~h:1
  in
  let heading, rest = Rect.split_v (Card.pad_inner ~pad_x below) ~top_h:1 in
  Browse { list; rule; incident; detail = detail ~heading rest incident }

let whole (rect : Rect.t) (m : Model.t) incident =
  let heading, rest = Rect.split_v rect ~top_h:1 in
  let upper, lower = Rect.split_v rest ~top_h:(rest.h / 2) in
  let rule, logs = Rect.split_v lower ~top_h:1 in
  Whole
    {
      incident;
      detail = detail ~heading upper incident;
      rule;
      logs;
      related = related_logs m incident;
    }

let view inner (m : Model.t) =
  let { body; pad_x; _ } = inside inner in
  match Incidents.selected_entry m.incidents with
  | None -> Nothing
  | Some incident ->
      if not m.incidents.zoomed then browse ~pad_x body incident
      else
        let rect = Card.pad_inner ~pad_x body in
        if m.incidents.show_raw_json then
          Raw { rect; lines = raw_lines ~lang:m.lang incident }
        else whole rect m incident

let detail_end ~theme { text; words; _ } =
  match words with
  | Tree { lines; _ } -> Detail_text.rows_max_scroll text (List.length lines)
  | Prose words ->
      Detail_text.markdown_max_scroll ~theme ~width:text.w ~height:text.h words

(* Under the top rail and over the footer, a row each. *)
let on_screen (m : Model.t) =
  let screen =
    Rect.make ~x:0 ~y:1 ~w:m.viewport.cols ~h:(Int.max 0 (m.viewport.rows - 2))
  in
  view (Card.inner_rect (card screen)) m

let list_rows m =
  match on_screen m with
  | Browse { list; _ } -> list.h
  | Nothing | Whole _ | Raw _ -> 0

let max_scroll (m : Model.t) =
  let theme = Theme.of_preset m.theme_preset in
  match on_screen m with
  | Nothing -> 0
  | Browse { detail; _ } -> detail_end ~theme detail
  | Whole { detail; logs; related; _ } ->
      detail_end ~theme detail
      + Detail_text.rows_max_scroll logs (List.length related)
  | Raw { rect; lines } -> Detail_text.rows_max_scroll rect (List.length lines)
