open Masc_tui_core
open Masc_tui_protocol
module Json_tree = Masc_tui_ui.Json_tree

type row =
  | Message of string
  | Field of Say.t * string
  | Blank
  | Section of Say.t
  | Attribute of Json_tree.line
  | Folded of int
  | Detail of string

let level_badge = function
  | Wire_infra.Log_error -> ("ERR", Theme.Status_critical)
  | Wire_infra.Log_warn -> ("WRN", Theme.Status_attention)
  | Wire_infra.Log_info -> ("INF", Theme.Status_ok)
  | Wire_infra.Log_debug -> ("DBG", Theme.Status_historical)

(* [HH:MM:SS] after the date, or the start of a text without one. *)
let written_time text =
  let first_bytes s n = String.sub s 0 (Text_util.clamp_utf8_cursor s n) in
  let after mark =
    match String.index_opt text mark with
    | Some at when at + 9 <= String.length text ->
        Some (String.sub text (at + 1) (String.length text - at - 1))
    | Some _ | None -> None
  in
  match after 'T', after ' ' with
  | Some time, _ | None, Some time -> first_bytes time 8
  | None, None -> first_bytes text 8

let time_of_day ~tz_offset_sec at =
  match Wire_common.parse_rfc3339_unix at with
  | Error _ -> written_time at
  | Ok unix ->
      written_time (Wire_common.format_unix_rfc3339 (unix +. Float.of_int tz_offset_sec))

let message = function
  | Infra_store.Entry_log e -> Chat_secrets.scrub_secrets_in_text e.message
  | Infra_store.Entry_event ev -> Chat_secrets.scrub_secrets_in_text ev.summary

let event_detail (ev : Infra_store.activity_row) =
  match ev.detail with
  | Some text when not (String.equal (String.trim text) "") ->
      Some (Chat_secrets.scrub_secrets_in_text text)
  | Some _ | None -> None

let copied entry =
  match entry with
  | Infra_store.Entry_log _ -> message entry
  | Infra_store.Entry_event ev ->
      String.concat "\n" (message entry :: Option.to_list (event_detail ev))

let keeper_handle entry =
  let keeper =
    match entry with
    | Infra_store.Entry_log e -> e.keeper
    | Infra_store.Entry_event ev -> ev.keeper
  in
  match keeper with
  | Some name -> "@" ^ name
  | None -> Glyph.to_utf8 Glyph.Missing_absent

let attribute_rows ~fold details =
  let lines = Json_tree.flatten ~max_depth:5 ~redact_secrets:true details in
  let shown, folded = Inspector_lines.log_detail_visible_tree_lines ~fold lines in
  let label =
    if folded > 0 then
      Say.make
        ~ko:(Printf.sprintf "속성 트리 (%d줄 접힘 · [Space])" folded)
        ~en:(Printf.sprintf "Attributes (%d folded · [Space])" folded)
    else if List.length lines > Inspector_lines.log_detail_fold_above then
      Say.make ~ko:"속성 트리 ([Space] 접기)" ~en:"Attributes ([Space] fold)"
    else Say.make ~ko:"속성 트리" ~en:"Attributes"
  in
  (Section label :: List.map (fun line -> Attribute line) shown)
  @ if folded > 0 then [ Folded folded ] else []

let rows ~width ~fold entry =
  let wrapped = Chat_tool_output.wrap_plain_lines ~width:(Int.max 1 (width - 2)) in
  List.map (fun line -> Message line) (wrapped (message entry))
  @
  match entry with
  | Infra_store.Entry_log e -> Blank :: attribute_rows ~fold e.details
  | Infra_store.Entry_event ev ->
      Field (Say.make ~ko:"소스" ~en:"Origin", "MASC Observer SSE")
      :: Field (Say.make ~ko:"Keeper" ~en:"Keeper", keeper_handle entry)
      :: Blank
      :: Section (Say.make ~ko:"이벤트 상세" ~en:"Event Detail")
      :: List.concat_map
           (fun text -> List.map (fun line -> Detail line) (wrapped text))
           (Option.to_list (event_detail ev))
