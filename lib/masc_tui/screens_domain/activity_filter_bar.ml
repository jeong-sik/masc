open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let pill ?(active = true) ?glyph tone label : H.pill =
  { label; active; tone = Some tone; glyph }

let shows_logs = function
  | Infra_store.Source_all | Infra_store.Source_logs -> true
  | Infra_store.Source_events -> false

let level_text level = fst (Timeline_text.level_badge level)

(* A narrow bar has room for the chosen source and level only. *)
let chosen ~lang ~logs ~events (infra : Infra_store.t) =
  let source, count =
    match infra.source_filter with
    | Infra_store.Source_all -> (Say.make ~ko:"전체" ~en:"All", logs + events)
    | Infra_store.Source_logs -> (Say.make ~ko:"로그" ~en:"Logs", logs)
    | Infra_store.Source_events -> (Say.make ~ko:"이벤트" ~en:"Events", events)
  in
  let level =
    if not (shows_logs infra.source_filter) then ""
    else
      " · "
      ^ Option.fold (Infra_store.log_level infra) ~some:level_text
          ~none:(Say.resolve lang (Say.make ~ko:"전체" ~en:"ALL"))
  in
  pill ~glyph:Glyph.Live_healthy Theme.Status_active
    (Printf.sprintf "%s: %s(%d)%s [s/Space]"
       (Say.resolve lang (Say.make ~ko:"필터" ~en:"Filter"))
       (Say.resolve lang source) count level)

let sources ~lang ~logs ~events (infra : Infra_store.t) =
  let all, only_logs, only_events =
    match infra.source_filter with
    | Infra_store.Source_all -> (true, false, false)
    | Infra_store.Source_logs -> (false, true, false)
    | Infra_store.Source_events -> (false, false, true)
  in
  let counted ~ko ~en n =
    Printf.sprintf "%s (%d)" (Say.resolve lang (Say.make ~ko ~en)) n
  in
  [
    pill ~active:all ~glyph:Glyph.Live_healthy Theme.Status_active
      (counted ~ko:"전체" ~en:"All" (logs + events));
    pill ~active:only_logs Theme.Status_ok
      (counted ~ko:"서버 로그" ~en:"Server Logs" logs);
    pill ~active:only_events Theme.Status_ai
      (counted ~ko:"MASC 이벤트" ~en:"MASC Events" events);
  ]

let levels (infra : Infra_store.t) =
  if not (shows_logs infra.source_filter) then []
  else
    List.map
      (fun level ->
        let text, tone = Timeline_text.level_badge level in
        pill tone text
          ~active:
            (Option.exists (Wire_infra.equal_log_level level)
               (Infra_store.log_level infra)))
      Wire_infra.[ Log_error; Log_warn; Log_info; Log_debug ]

let stream_gap (infra : Infra_store.t) =
  if infra.stream_gap_count > 0 then
    [
      pill ~glyph:Glyph.Warning_triangle Theme.Status_attention
        (Printf.sprintf "Stream_gap: %d dropped" infra.stream_gap_count);
    ]
  else []

let narrowed_to (infra : Infra_store.t) =
  let query = Infra_store.log_filter_text infra in
  Option.to_list
    (Option.map (fun keeper -> pill Theme.Status_active ("@" ^ keeper))
       infra.log_keeper_filter)
  @ if String.equal query "" then [] else [ pill Theme.Status_active ("/" ^ query) ]

let acting ~lang (infra : Infra_store.t) n =
  pill ~active:infra.acting_rail_open ~glyph:Glyph.Live_working
    (if n > 0 then Theme.Status_ok else Theme.Status_historical)
    (Printf.sprintf "[a] %s (%d)"
       (Say.resolve lang (Say.make ~ko:"활동" ~en:"Acting"))
       n)

let draw ~(model : Model.t) ~grid ~(rect : Rect.t) ~theme ~logs ~events ~acting:n =
  let lang = model.lang and infra = model.infra in
  let gap = stream_gap infra and narrowed = narrowed_to infra in
  let pills =
    if rect.w < 115 then (chosen ~lang ~logs ~events infra :: gap) @ narrowed
    else sources ~lang ~logs ~events infra @ gap @ levels infra @ narrowed
  in
  let right_hint =
    if rect.w >= 120 then Some "logs/stream + observer SSE · [s] · [a] Acting"
    else if rect.w >= 96 && infra.stream_gap_count = 0 then
      Some "[s] src · [a] act"
    else None
  in
  ignore
    (H.draw_pills ~grid ~rect ~theme ?right_hint (pills @ [ acting ~lang infra n ]))
