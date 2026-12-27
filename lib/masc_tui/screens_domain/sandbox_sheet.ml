open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

type tone =
  | Plain
  | Toned of Theme.status_token
  | Bold of Theme.status_token

type gauge = { cells : int; ratio : float }

type line =
  | Blank
  | Divider of Say.t
  | Fact of { key : Say.t; value : string; tone : tone; gauge : gauge option }
  | Counts of { key : Say.t; counts : (string * int * Theme.status_token) list }

let fact ?(tone = Plain) ?gauge ~ko ~en value =
  Fact { key = Say.make ~ko ~en; value; tone; gauge }

let say ~lang ~ko ~en = Say.resolve lang (Say.make ~ko ~en)
let marked glyph text = Glyph.to_utf8 glyph ^ " " ^ text
let joined parts = String.concat Typography.sep_dot parts

let count ~lang observed =
  Format_val.format_observed Format_val.Count (Observed.map float_of_int observed) ~lang

let milliseconds ~lang observed =
  Format_val.format_observed Format_val.Milliseconds observed ~lang

(* {1 A virtual machine} *)

let socket ~lang status =
  let glyph, tone, state = Masc_tui_screens_core.Render_util.sandbox_socket ~lang status in
  let detail =
    match status with
    | Wire_infra.Socket_present { path_basename = detail }
    | Wire_infra.Socket_absent { path_basename = detail }
    | Wire_infra.Socket_non_socket { file_kind = detail }
    | Wire_infra.Socket_unreadable { detail } ->
        detail
  in
  fact ~ko:"소켓" ~en:"Socket" ~tone:(Toned tone)
    (marked glyph (joined (state :: Option.to_list detail)))

let shim ~lang parity =
  let glyph, tone, state =
    match parity with
    | Wire_infra.Shim_matched id ->
        (Glyph.Check_mark, Theme.Status_ok, "match " ^ H.short_hash ~len:7 id)
    | Wire_infra.Shim_mismatch { shim_identity; _ } ->
        ( Glyph.Warning_triangle,
          Theme.Status_attention,
          "mismatch " ^ H.short_hash ~len:7 shim_identity )
    | Wire_infra.Shim_undeclared ->
        ( Glyph.Missing_absent,
          Theme.Status_historical,
          say ~lang ~ko:"심 미보고" ~en:"Shim unreported" )
    | Wire_infra.Shim_unavailable reason -> (Glyph.Live_failing, Theme.Status_critical, reason)
  in
  fact ~ko:"심/패리티" ~en:"Shim" ~tone:(Toned tone) (marked glyph state)

let allocation ~lang (guest : Wire_infra.microvm_guest) =
  let unit = if Observed.is_value guest.memory_mib then " MiB" else "" in
  fact ~ko:"네트워크" ~en:"Network"
    (joined
       [
         Sandbox_inspection.network_mode guest.network_mode;
         "CPU " ^ count ~lang guest.cpus;
         "RAM " ^ count ~lang guest.memory_mib ^ unit;
       ])

let volume status =
  let fact = fact ~ko:"볼륨" ~en:"Volume" in
  match status with
  | Wire_infra.Volume_declared name -> fact ~tone:(Toned Theme.Status_historical) name
  | Wire_infra.Volume_invalid reason ->
      fact ~tone:(Bold Theme.Status_attention) (marked Glyph.Warning_triangle reason)

(* {1 A host reached by SSH} *)

let account ~lang (pool : Wire_infra.ssh_pool) =
  let home = if pool.private_home then say ~lang ~ko:" (개인)" ~en:" (priv)" else "" in
  fact ~ko:"계정" ~en:"Account" (joined [ pool.unix_user; pool.remote_root ] ^ home)

let reachability ~lang ~retained answer =
  let tone, value =
    match answer with
    | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
        let rtt = Format_val.format_value Format_val.Milliseconds rtt_ms in
        if retained then
          (Theme.Status_historical, joined [ say ~lang ~ko:"이전 관측" ~en:"previous"; rtt ])
        else
          ( Theme.Status_ok,
            marked Glyph.Live_healthy
              (joined [ say ~lang ~ko:"연결 가능" ~en:"reachable"; rtt ]) )
    | Wire_infra.Ssh_unreachable { detail; _ } ->
        (Theme.Status_critical, marked Glyph.Live_failing detail)
    | Wire_infra.Ssh_probe_pending ->
        ( Theme.Status_active,
          marked Glyph.Transport_reconnecting (say ~lang ~ko:"점검 중" ~en:"probing") )
  in
  fact ~ko:"SSH" ~en:"SSH" ~tone:(Toned tone) value

let sessions_gauge_cells = 10

let sessions ~lang (pool : Wire_infra.ssh_pool) =
  let active = count ~lang pool.active_sessions in
  let fact = fact ~ko:"풀 세션" ~en:"Sessions" in
  match Observed.to_option pool.active_sessions with
  | Some n ->
      let gauge =
        if pool.max_sessions > 0 then
          let ratio = float_of_int n /. float_of_int pool.max_sessions in
          Some { cells = sessions_gauge_cells; ratio }
        else None
      in
      fact ?gauge (Printf.sprintf "%s/%d" active pool.max_sessions)
  | None when pool.max_sessions > 0 ->
      fact (Printf.sprintf "%s (max %d)" active pool.max_sessions)
  | None -> fact active

(* {1 What the server cleaned up} *)

let cleanup_step ~lang (step : Sandboxes_graphql_t.keeper_cleanup_step) =
  match step with
  | Cs_guest_builds -> say ~lang ~ko:"빌드 결과" ~en:"build output"
  | Cs_remote_workspace -> say ~lang ~ko:"원격 작업 폴더" ~en:"remote workspace"

let cleanup_outcome ~lang (result : Sandboxes_graphql_t.keeper_cleanup_result) =
  match result.cr_outcome with
  | Co_reclaimed ->
      let part label n = Printf.sprintf "%s %d" label n in
      let left = match result.cr_not_removed with Some 0 -> None | left -> left in
      Option.to_list (Option.map (part (say ~lang ~ko:"지움" ~en:"removed")) result.cr_removed)
      @ Option.to_list (Option.map (part (say ~lang ~ko:"못 지움" ~en:"not removed")) left)
  | Co_deferred -> [ say ~lang ~ko:"바빠서 미룸" ~en:"deferred, busy" ]
  | Co_not_running -> [ say ~lang ~ko:"게스트가 꺼져 있음" ~en:"guest not running" ]
  | Co_failed -> say ~lang ~ko:"실패" ~en:"failed" :: Option.to_list result.cr_reason

let cleanup ~lang ~now_unix (cleanup : Sandbox_inspection.cleanup) =
  let tone, parts =
    match cleanup with
    | Not_run_yet ->
        ( Theme.Status_historical,
          [ say ~lang ~ko:"서버가 켜진 뒤 정리한 적 없음" ~en:"not run since the server started" ] )
    | Declaration_unread reason ->
        ( Theme.Status_attention,
          [ say ~lang ~ko:"선언을 읽지 못함" ~en:"declaration unread"; reason ] )
    | Still_running ->
        ( Theme.Status_attention,
          [
            say ~lang ~ko:"앞선 정리가 아직 안 끝남" ~en:"the earlier cleanup has not returned";
          ] )
    | Finished result ->
        ( (if result.cr_needs_look then Theme.Status_attention else Theme.Status_historical),
          H.format_age ~now_unix result.cr_finished_at
          :: cleanup_step ~lang result.cr_step
          :: cleanup_outcome ~lang result )
  in
  fact ~ko:"정리" ~en:"Cleanup" ~tone:(Toned tone) (H.sanitize_single_line (joined parts))

(* {1 The tools of the last day} *)

let calls_gauge_cells = 8

let calls ~lang (m : Wire_infra.tool_measurement) =
  let failed =
    Wire_tool_series.failure_percent ~calls:m.calls ~failures:m.failures ~deferred:m.deferred
  in
  let tone =
    if Option.is_none failed then Theme.Status_historical
    else if m.failures = 0 then Theme.Status_ok
    else Theme.Status_attention
  in
  let gauge =
    Option.map (fun percent -> { cells = calls_gauge_cells; ratio = percent /. 100. }) failed
  in
  fact ~ko:"호출 결과" ~en:"Outcomes" ~tone:(Toned tone) ?gauge
    (Sandbox_inspection.calls_label ~lang m)

let latency ~lang (m : Wire_infra.tool_measurement) =
  fact ~ko:"지연시간" ~en:"Latency"
    (joined
       [
         "p50 " ^ milliseconds ~lang m.p50_ms;
         "p95 " ^ milliseconds ~lang m.p95_ms;
         "max " ^ milliseconds ~lang m.max_ms;
       ])

(* {1 The lines} *)

let section_name = function
  | Sandbox_inspection.Resources -> Say.make ~ko:"리소스 · 연결" ~en:"Resources and connection"
  | Sandbox_inspection.Metrics -> Say.make ~ko:"24시간 도구 실행" ~en:"Tool calls in 24 hours"
  | Sandbox_inspection.Events -> Say.make ~ko:"최근 로그 · 이벤트" ~en:"Recent logs and events"

let attention = Toned Theme.Status_attention

let line ~lang ~now_unix ~retained = function
  | Sandbox_inspection.Spacer -> Blank
  | Heading section -> Divider (section_name section)
  | Guest guest ->
      fact ~ko:"호스트/VM" ~en:"Host/VM"
        (Printf.sprintf "%s (%s)" guest.guest_name guest.backend)
  | Socket status -> socket ~lang status
  | Shim parity -> shim ~lang parity
  | Allocation guest -> allocation ~lang guest
  | Volume status -> volume status
  | Pool pool ->
      fact ~ko:"호스트/풀" ~en:"Host/Pool"
        (Printf.sprintf "%s (%s:%d)" pool.pool_name pool.host pool.port)
  | Account pool -> account ~lang pool
  | Reachability answer -> reachability ~lang ~retained answer
  | Sessions pool -> sessions ~lang pool
  | Dispatch record ->
      fact ~ko:"최근 디스패치" ~en:"Dispatch"
        (joined
           (List.map (fun (name, value) -> name ^ "=" ^ value) (H.json_kv_summary record)))
  | Backend name -> fact ~ko:"백엔드" ~en:"Backend" name
  | Binding state -> fact ~ko:"바인딩" ~en:"Binding" ~tone:attention state
  | Endpoint name -> fact ~ko:"엔드포인트" ~en:"Endpoint" name
  | Network mode -> fact ~ko:"네트워크" ~en:"Network" (Sandbox_inspection.network_mode mode)
  | Cleanup result -> cleanup ~lang ~now_unix result
  | Metrics_unavailable why ->
      fact ~ko:"관측 불가" ~en:"Unavailable" ~tone:attention
        (Say.resolve lang (Sandbox_inspection.absence_label why))
  | Attributed_only_note ->
      fact ~ko:"범위" ~en:"Coverage" (Say.resolve lang Sandbox_inspection.coverage_note)
  | Calls m -> calls ~lang m
  | Latency m -> latency ~lang m
  | Failures m ->
      Counts
        {
          key = Say.make ~ko:"오류 분류" ~en:"Failures";
          counts = Tool_failure_display.(rows ~compact:true (of_sandbox m));
        }
