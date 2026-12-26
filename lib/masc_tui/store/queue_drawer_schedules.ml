open Masc_tui_core
open Masc_tui_protocol
module Grapheme = Masc_tui_term.Grapheme
module Page = Queue_drawer_page

let nothing (m : Model.t) =
  let tone, words =
    match m.work.schedules with
    | Observed.Loading _ ->
        (Page.Quiet, Say.make ~ko:"예약 불러오는 중…" ~en:"Loading schedules…")
    | Observed.Failed { reason; _ } ->
        ( Page.Status Theme.Status_critical,
          Say.make ~ko:("예약 조회 실패: " ^ reason) ~en:("Schedules fetch failed: " ^ reason)
        )
    | Observed.Absent | Observed.Unreported ->
        ( Page.Quiet,
          Say.make ~ko:"예약을 아직 불러오지 않았습니다." ~en:"Schedules not read yet." )
    | Observed.Value _ ->
        (Page.Quiet, Say.make ~ko:"등록된 예약이 없습니다." ~en:"No schedules registered.")
  in
  Page.Text (tone, Say.resolve m.lang words)

let rows (m : Model.t) ~keeper =
  let wakes_keeper (row : Wire_schedules.schedule_row) =
    Option.equal String.equal row.payload_keeper_name (Some keeper)
  in
  let by_due =
    List.stable_sort (fun (a : Wire_schedules.schedule_row) (b : Wire_schedules.schedule_row) ->
        Float.compare a.due_at_unix b.due_at_unix)
  in
  match List.partition wakes_keeper (Work_store.schedules_list m.work) with
  | [], [] -> [ nothing m ]
  | own, others ->
      List.map (fun row -> Page.Schedule row) (by_due own @ by_due others)

let column ~width text =
  let text = Grapheme.truncate_to_width ~max_width:width text in
  text ^ String.make (Int.max 0 (width - Grapheme.display_width text)) ' '

let status : Wire_schedules.schedule_status -> Glyph.t * Page.tone = function
  | Sched_running -> (Glyph.Live_working, Accent)
  | Sched_due -> (Glyph.Action_required, Status Theme.Status_attention)
  | Sched_scheduled -> (Glyph.Live_healthy, Status Theme.Status_ok)
  | Sched_succeeded -> (Glyph.Check_mark, Status Theme.Status_ok)
  | Sched_failed -> (Glyph.Live_failing, Status Theme.Status_critical)
  | Sched_cancelled | Sched_expired -> (Glyph.Live_idle, Quiet)

let last_wake : Wire_schedules.wake_disposition -> string = function
  | Wake_succeeded -> Glyph.to_utf8 Glyph.Check_mark ^ " ok"
  | Wake_failed (Some reason) -> Glyph.to_utf8 Glyph.Live_failing ^ " fail: " ^ reason
  | Wake_failed None -> Glyph.to_utf8 Glyph.Live_failing ^ " fail"
  | Wake_running -> Glyph.to_utf8 Glyph.Live_working ^ " running"
  | Wake_never -> Glyph.to_utf8 Glyph.Missing_absent

let line (row : Wire_schedules.schedule_row) =
  let glyph, tone = status row.status in
  let target =
    match row.payload_keeper_name with
    | Some keeper -> "@" ^ keeper
    | None -> Option.value row.payload_target ~default:row.source
  in
  ( tone,
    Printf.sprintf "%s %s %s %s · %s" (Glyph.to_utf8 glyph) (column ~width:14 target)
      (column ~width:12 row.recurrence_summary)
      (last_wake row.last_disposition)
      (Option.value row.payload_summary ~default:row.schedule_id) )
