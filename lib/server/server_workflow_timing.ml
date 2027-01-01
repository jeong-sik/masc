module D = Schedule_domain
module P = Schedule_payload_projection
open Result.Syntax

type first = After_interval of int | On_calendar of float

type t =
  | Keep
  | Change of { rule : D.recurrence; first : first; expected_due_at : float }

let active ~config ~keeper_caller =
  let* state, source =
    Schedule_store.read_state_observed config |> Result.map_error Schedule_store.read_error_to_string
  in
  let* () =
    match source with
    | Primary_ledger | Uninitialized -> Ok ()
    | Recovery_mirror _ -> Error "예약 원본을 읽을 수 없습니다. 복구 사본으로 경로를 변경하지 않습니다."
  in
  let active =
    List.filter (fun (r : D.schedule_request) ->
      not (D.is_terminal r.status) &&
      match r.recurrence with
      | One_shot -> false
      | Daily _ | Cron _ | Interval _ -> true) state.schedules
  in
  Tool_schedule.readable_schedules ~config ~caller:keeper_caller active
;;

let read table =
  let* fields =
    match table with
    | Otoml.TomlTable entries | Otoml.TomlInlineTable entries -> Ok entries
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
    | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
    | Otoml.TomlTableArray _ -> Error "recurrence must be a table"
  in
  let* json = Masc_result_list.map (fun (key, value) ->
    match value with
    | Otoml.TomlString text -> Ok (key, `String text)
    | Otoml.TomlInteger n -> Ok (key, `Int n)
    | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
    | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlTable _
    | Otoml.TomlInlineTable _ -> Error ("expected text or an integer for recurrence." ^ key)) fields
  in
  let* rule = D.recurrence_of_yojson (`Assoc json) in
  (* The ledger decoder reads earlier formats. Editors also refuse keys
     belonging to another kind or written with the wrong scalar type. *)
  let* () =
    Masc_result_list.iter (fun (key, value) ->
      match Yojson.Safe.Util.member key (D.recurrence_to_yojson rule), value with
      | `Int _, `Int _ | `String _, `String _ -> Ok ()
      | _ -> Error ("unexpected recurrence field or type: " ^ key)) json
  in
  match rule with
  | One_shot -> Error "일회성 예약으로 바꿀 수 없습니다."
  | Interval _ | Cron _ | Daily _ -> Ok rule
;;

let render rule =
  let quote = Otoml_strings.quote in
  let kind = D.recurrence_kind_to_string rule in
  let fields =
    match rule with
    | D.One_shot -> ""
    | Interval { interval_sec } -> Printf.sprintf ", interval_sec = %d" interval_sec
    | Daily { hour; minute; second; timezone } ->
      Printf.sprintf ", hour = %d, minute = %d, second = %d, timezone = %s"
        hour minute second (quote timezone)
    | Cron { expression; timezone } ->
      Printf.sprintf ", expression = %s, timezone = %s" (quote expression) (quote timezone)
  in
  Printf.sprintf "recurrence = { kind = %s%s }\n" (quote kind) fields
;;

let due ~now = function
  | On_calendar due_at -> due_at
  | After_interval seconds -> now +. float_of_int seconds
;;

let plan ~now kind (request : D.schedule_request) = function
  | None -> Ok Keep
  | Some rule when rule = request.recurrence -> Ok Keep
  | Some rule ->
    let* () =
      match (D.mark_due ~now request).status with
      | Scheduled -> Ok ()
      | Due -> Error "아직 전달되지 않은 회차가 있습니다. 그 회차가 처리된 뒤 다시 비교하세요."
      | Running -> Error "실행 중인 회차가 끝난 뒤 다시 비교하세요."
      | Expired | Cancelled | Succeeded | Failed -> Error "이미 종료된 예약입니다."
    in
    let* rule = D.validate_recurrence rule in
    let* first =
      match rule with
      | One_shot -> Error "반복 예약만 바꿀 수 있습니다."
      | Interval { interval_sec } -> Ok (After_interval interval_sec)
      | Daily _ | Cron _ ->
        D.first_due_after ~now rule |> Option.map (fun at -> On_calendar at)
        |> Option.to_result ~none:"지정한 시간대에 다음 실행 시각이 없습니다."
    in
    let due_at = due ~now first in
    let* () = D.validate_new_timing { request with recurrence = rule; due_at } in
    let runner_tick_sec = Env_config_runtime_services.ScheduleRunner.interval_sec_live () in
    let* () =
      D.interval_fires_as_declared ~runner_tick_sec ~passes_per_run:(P.runner_passes_per_run kind) rule
      |> Result.map_error (fun (limit : D.interval_below_runner_tick) ->
        Printf.sprintf "이 작업의 실행 간격은 %g초 이상이어야 합니다." limit.minimum_interval_sec)
    in
    let+ () =
      D.expiry_reaches_first_due ~runner_tick_sec ~due_at ~expires_at:request.expires_at
      |> Result.map_error (fun (_ : D.expiry_before_reachable_due) ->
        "만료 전에 첫 회차를 실행할 수 없습니다.")
    in
    Change { rule; first; expected_due_at = request.due_at }
;;

let changes = function Keep -> false | Change _ -> true

let compared = function
  | Keep -> `Null
  | Change { rule; first; expected_due_at } ->
    let at = match first with After_interval _ -> `Null | On_calendar time -> `Float time in
    `List [ `Float expected_due_at; D.recurrence_to_yojson rule; at ]
;;

let diff (r : D.schedule_request) = function
  | Keep -> ""
  | Change { rule; first; _ } ->
    let next = match first with
      | After_interval _ -> "저장 후 한 주기가 지나면 처음 실행"
      | On_calendar at -> "다음 실행 (UTC) " ^ Time_codec.rfc3339_of_unix at
    in
    Printf.sprintf "\n- %s\n+ %s\n%s" (D.recurrence_summary r.recurrence) (D.recurrence_summary rule) next
;;

let update ~config kind (r : D.schedule_request) timing ~payload =
  let now = Unix.gettimeofday () in
  let timing_update, recurrence, due_at =
    match timing with
    | Keep -> Schedule_store.Keep_timing, r.recurrence, r.due_at
    | Change { rule; first; expected_due_at } ->
      Schedule_store.Replace_upcoming { expected_due_at; clock = Unix.gettimeofday },
      rule, due ~now first
  in
  Schedule_service.update config ~authority:Schedule_store.Operator_authority ~now
    ~runner_tick_sec:(Env_config_runtime_services.ScheduleRunner.interval_sec_live ())
    ~passes_per_run:(P.runner_passes_per_run kind)
    ~timing_update ~expected_instance_id:r.schedule_instance_id
    ~may_have_begun:(Schedule_lane_act.may_have_begun config)
    ~schedule_id:r.schedule_id ~requested_at:r.requested_at ~requested_by:r.requested_by
    ~scheduled_by:r.scheduled_by ~due_at ?expires_at:r.expires_at ~payload ~source:r.source
    ~recurrence ()
;;

let recorded ~config ~agent (selection : Server_settings_apply.chosen) requested =
  let module Apply = Server_settings_apply in
  Eio.Cancel.protect (fun () ->
    let outcome =
      match requested () with
      | Ok outcome -> outcome
      | Error reason -> Apply.Refused reason
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn -> Apply.Unconfirmed (Printexc.to_string exn)
    in
    Apply.record ~config ~agent ~item:(Settings_item.to_string Settings_item.Schedules)
      ~name:selection.name outcome;
    { Apply.chosen = selection; outcome })
;;
