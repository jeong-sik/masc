module D = Schedule_domain
module P = Schedule_payload_projection
module W = Server_workflow_toml
module Ownership = Lane_addon_installation_keeper
module Timing = Server_workflow_timing
module Apply = Server_settings_apply
module Plan = Server_settings_plan

open Result.Syntax

let read ~owner_of ~config (request : D.schedule_request) =
  let* target = P.lane_act_installation_id_result request in
  match target with
  | None -> Ok None
  | Some installation_id ->
    let* owner = owner_of ~config ~installation_id in
    let* shared =
      match owner with
      | None -> Ok true
      | Some keeper ->
        (match Keeper_access.operator_edits_definition ~keeper with
         | Ok () -> Ok true
         | Error Persons_keeper -> Ok false
         | Error (Authorization_unread as err) ->
           Error (Keeper_access.definition_refusal_to_string ~keeper err))
    in
    Ok (if shared then
          Some { W.schedule_id = request.schedule_id; installation_id; rule = request.recurrence }
        else None)
;;

let export ~config rows =
  let+ entries = Masc_result_list.map (read ~config ~owner_of:Ownership.installation_keeper_owner_now) rows in
  List.filter_map Fun.id entries
;;

let refusal = function
  | Tool_schedule.Refusal detail | Authorization_unread detail | Policy_refusal detail -> detail
  | Typed_refusal { message; _ } -> message
;;

let check ~config ~keeper_caller rows (target : W.action) =
  let* request =
    List.find_opt (fun (row : D.schedule_request) -> String.equal row.schedule_id target.schedule_id) rows
    |> Option.to_result ~none:"이 계정으로 변경할 수 있는 반복 예약이 없습니다."
  in
  let* current = read ~config ~owner_of:Ownership.installation_keeper_owner request in
  let* () =
    match current with
    | None -> Error "공유 Add-on 실행 예약만 편집할 수 있습니다."
    | Some row when not (String.equal row.installation_id target.installation_id) ->
      Error "저장된 예약의 Add-on이 다릅니다. 현재 설정을 다시 불러오세요."
    | Some _ -> Ok ()
  in
  let* () =
    Tool_schedule.authorize_schedule_row_keeper ~config ~caller:keeper_caller
      ~scope:Keeper_access_scope.Private_mutate ~allow_unregistered_for_admin:false request
    |> Result.map_error refusal
  in
  let* () =
    Tool_schedule.authorize_lane_act_as ~config ~access:Lane_addon_sources.Operator_configuration
      ~keeper_caller ~stored:(Some request) ~installation_id:target.installation_id
    |> Result.map_error refusal
  in
  let* timing = Timing.plan ~now:(Unix.gettimeofday ()) P.Lane_act request (Some target.rule) in
  let* () =
    if not (Timing.changes timing) || D.modify_allowed request.status then Ok ()
    else Error "회차가 실행 중이거나 종료됐습니다. 다시 비교하세요."
  in
  let seen =
    `List [ `String request.schedule_instance_id; `String target.installation_id; Timing.compared timing ]
    |> Yojson.Safe.to_string |> Plan.digest
  in
  Ok (request, timing, seen)
;;

let plan ~config ~keeper_caller actions =
  if actions = [] then Ok [] else
  let* rows = Timing.active ~config ~keeper_caller in
  Masc_result_list.map (fun (target : W.action) ->
    let* name = Settings_bundle.Document_name.of_string target.schedule_id
        |> Option.to_result ~none:"invalid schedule id" in
    let standing, seen =
      match check ~config ~keeper_caller rows target with
      | Error reason -> Plan.Refused reason, None
      | Ok (request, timing, seen) ->
        let standing =
          if Timing.changes timing then
            Plan.Change { diff = "Add-on · " ^ target.installation_id ^ Timing.diff request timing }
          else Plan.Same
        in
        standing, Some seen
    in
    Ok { Plan.item = Settings_item.Schedules; name; standing; seen; changes = []; notes = [] })
    actions
;;

let apply ~config ~agent ~keeper_caller actions chosen =
  if chosen = [] then [] else
  let current = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
      (fun () -> Timing.active ~config ~keeper_caller) in
  List.map (fun (row : Apply.chosen) ->
    Timing.recorded ~config ~agent row (fun () ->
      let* target = List.find_opt (fun (a : W.action) -> String.equal a.schedule_id row.name) actions
          |> Option.to_result ~none:"파일에 이 Add-on 예약이 없습니다." in
      let* rows = current in
      let+ request, timing, seen = check ~config ~keeper_caller rows target in
      if not (Option.equal String.equal (Some seen) row.seen) then Apply.Conflict
      else if not (Timing.changes timing) then Apply.Unchanged
      else
        match Timing.update ~config P.Lane_act request timing ~payload:(D.payload_to_yojson request.payload) with
        | Ok (_ : D.schedule_request) -> Apply.Written
        | Error err -> Apply.schedule_failure err)) chosen
;;
