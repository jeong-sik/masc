module W = Server_workflow_toml
module Plan = Server_settings_plan
module Apply = Server_settings_apply
module D = Schedule_domain
module P = Schedule_payload_projection
module Patch = Patchbay_toml
module FC = Patchbay_first_class
module Engine = Patchbay_engine
module Name = Settings_bundle.Document_name
open Result.Syntax

type choice =
  { schedule : W.schedule
  ; has_reply : bool
  }

type current =
  { request : D.schedule_request
  ; route : W.schedule
  ; has_reply : bool
  }

let read (request : D.schedule_request) =
  let* kind, view = P.dispatch_view_detailed request |> Result.map_error P.dispatch_rejection_message in
  match kind, request.recurrence with
  | Lane_act, _ | Keeper_wake, One_shot -> Ok None
  | Keeper_wake, (Daily _ | Cron _ | Interval _) ->
    let* keeper = P.body_required_string view "keeper_name" in
    let* route = P.body_keeper_wake_route view in
    let* reply = P.body_result_delivery view in
    let* urgency = P.body_optional_string view "urgency" in
    let current delivery =
      Some { request; route = { W.id = request.schedule_id; keeper; delivery }
           ; has_reply = Option.is_some reply }
    in
    (match Keeper_access.operator_edits_definition ~keeper with
     | Error Keeper_access.Persons_keeper -> Ok None
     | Error (Keeper_access.Authorization_unread as err) ->
       Error (Keeper_access.definition_refusal_to_string ~keeper err)
     | Ok () ->
       match route with
       | P.Queue_route ->
         let+ priority =
           match urgency with
           | None -> Ok None
           | Some raw -> Result.map Option.some (Schedule_supported_kinds.keeper_wake_urgency_of_string raw)
         in
         current (W.Queue priority)
       | P.Patchbay_route -> Ok (current W.Patchbay)
       | P.Receipt_route _ -> Ok None)
;;

let read_current ~config ~keeper_caller =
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
  let* readable = Tool_schedule.readable_schedules ~config ~caller:keeper_caller active in
  let+ rows = Masc_result_list.map read readable in
  List.filter_map Fun.id rows
;;

let export ~config ~keeper_caller =
  let+ rows = read_current ~config ~keeper_caller in
  List.map (fun row -> { schedule = row.route; has_reply = row.has_reply }) rows
;;

(* Compare only this wake's effective inputs. A renamed unrelated cable is
   no reason to reject the edit. A failed scan is not proof of no cables. *)
let active_patches ~config =
  let config_root = Patchbay_patch_store.config_root_of config in
  let scan = Patch.scan_dir ~config_root in
  match scan.refused_patches with
  | _ :: _ -> Error "일부 패치를 읽지 못해 예약 경로를 확인할 수 없습니다."
  | [] -> Ok scan.active_patches
;;

let projected ~config bundle =
  let* current = active_patches ~config in
  match Settings_bundle.find_section bundle Settings_item.Patches with
  | None -> Ok current
  | Some section ->
    let* incoming =
      Masc_result_list.map (fun (doc : Settings_bundle.document) ->
        let id = Name.to_string doc.name |> Filename.remove_extension in
        Patch.parse_stored ~id doc.content |> Result.map_error Patch.parse_error_to_string)
        section.documents
    in
    let replaced (stored : Patch.patch_doc) =
      List.exists (fun (patch : Patch.patch_doc) -> String.equal stored.id patch.id) incoming
    in
    Ok (incoming @ List.filter (fun p -> not (replaced p)) current)
;;

(* Ask the same pure engine that decides a due occurrence. During a
   handoff, require a usable path even with gates shut. A draft with two
   possible timings should not silently choose one at the time of save. *)
let handoff ~has_reply (route : W.schedule) patches =
  let* patches = patches in
  let patches = List.filter (fun (p : Patch.patch_doc) ->
    p.enabled && match p.authority with Owned _ -> false | Shared | Operator_authority -> true)
    patches
  in
  let envelope =
    Patchbay_producer.envelope
      (Schedule_due { schedule_id = route.id; occurrence_id = "workflow-preview"
                    ; keeper_name = route.keeper; message = "" })
  in
  let run gates =
    Engine.step_trigger ~patches ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~eval_gate:(fun ~assuming:_ _ -> gates) envelope
    |> List.find_map (function
      | Engine.Wake_keeper { keeper_name; wake; patch_id; cable_id; also_via; _ }
        when String.equal keeper_name route.keeper ->
        Some (patch_id, cable_id, wake, also_via)
      | Engine.Wake_keeper _ | Withheld_from_keeper _ | Withheld_goal_links_unread _
      | Withheld_delivery_unread _ | Withheld_no_member _ | Withheld_loop _
      | Withheld_quorum_short _ | Withheld_gate_unread _ | Withheld_gate_shut _
      | Passed_on _ | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_panel_deliberate _
      | Trigger_patch_walk _ -> None)
  in
  match run Gate_shuts with
  | None ->
    let from = FC.out_jack_to_string { owner = FC.Mod_schedule route.id; port = FC.Out_schedule_tick } in
    Error (Printf.sprintf "%s → %s · 활성 패치에서 추가 조건 없이 받은함으로 이어지는 선이 필요합니다."
             from route.keeper)
  | Some (_, _, FC.Wake_carry, _) when has_reply ->
    Error "원래 대화에 답할 예약입니다. 즉시 깨움 또는 주기마다 모아서를 고르세요."
  | Some (patch, cable, wake, []) as clear when run Gate_opens = clear ->
    Ok (patch, cable, FC.wake_mode_to_string wake)
  | Some _ -> Error "같은 예약과 받은함을 잇는 선이 여러 개입니다. 전환할 선 하나를 남기세요."
;;

type change =
  { seen : string
  ; standing : Plan.standing
  ; payload : Yojson.Safe.t option
  }

let same_delivery existing requested =
  match existing, requested with
  | W.Patchbay, W.Patchbay | Queue _, Queue None -> true
  | Queue current, Queue priority -> current = priority
  | Queue _, Patchbay | Patchbay, Queue _ -> false
;;

let compare_route ~keeper_caller ~patches current (route : W.schedule) =
  let stored = current.route in
  let request = current.request in
  let* () = Keeper_access.judge_named_keeper ~caller:keeper_caller
      ~scope:Keeper_access_scope.Private_mutate ~allow_unregistered_for_admin:false ~keeper:stored.keeper
    |> Result.map_error Keeper_access.refusal_to_string in
  if not (String.equal stored.keeper route.keeper)
  then Error "예약 담당자가 다릅니다. 현재 예약에서 담당자를 먼저 확인하세요."
  else if same_delivery stored.delivery route.delivery then
    Ok { standing = Plan.Same; seen = Plan.digest request.schedule_instance_id; payload = None }
  else
    let* () =
      match request.status with
      | D.Scheduled | Due -> Ok ()
      | Running -> Error "실행 중인 회차가 끝난 뒤 다시 비교하세요."
      | Cancelled | Expired | Succeeded | Failed -> Error "이미 종료된 예약입니다."
    in
    let* destination, path =
      match route.delivery with
      | W.Queue priority -> Ok (`Queue priority, [])
      | W.Patchbay ->
        let+ patch, cable, wake = handoff ~has_reply:current.has_reply route (Lazy.force patches) in
        `Patchbay, [ patch; cable; wake ]
    in
    let+ payload = P.reroute_recurring_wake request ~destination in
    let label delivery =
      W.delivery_name delivery ^
      Option.fold ~none:"" ~some:(fun u -> " · 긴급도 " ^ u) (W.urgency_name delivery)
    in
    let seen =
      let fields delivery =
        [ W.delivery_name delivery; Option.value ~default:"" (W.urgency_name delivery) ]
      in
      [ request.schedule_instance_id; stored.keeper ] @ fields stored.delivery @ fields route.delivery @ path
      |> List.map (fun field -> `String field)
      |> fun fields -> Plan.digest (Yojson.Safe.to_string (`List fields))
    in
    let diff =
      Printf.sprintf "%s\n- %s\n+ %s%s%s" route.keeper (label stored.delivery)
        (label route.delivery) (if path = [] then "" else " · " ^ String.concat " → " path)
        (if current.has_reply then "\n원래 대화에 답장 유지" else "")
    in
    { standing = Plan.Change { diff }; seen; payload = Some payload }
;;

let find rows id =
  match List.find_opt (fun row -> String.equal row.route.id id) rows with
  | Some current -> Ok current
  | None -> Error "이 계정으로 변경할 수 있는 반복 Keeper 예약을 찾지 못했습니다."
;;

let check_draft ~config ~keeper_caller routes patch =
  let* rows = read_current ~config ~keeper_caller in
  let* stored = active_patches ~config in
  let patches = lazy (Ok (patch :: stored)) in
  Masc_result_list.iter (fun (route : W.schedule) ->
    let eligible =
      let* current = find rows route.id in
      let* change = compare_route ~keeper_caller ~patches current route in
      match change.payload with
      | Some _ -> Ok ()
      | None -> Error "이미 패치베이로 전달하는 예약입니다. 현재 설정을 다시 불러오세요."
    in
    Result.map_error (fun error -> route.id ^ " · " ^ error) eligible) routes
;;

let plan ~config ~keeper_caller (file : W.t) =
  if file.schedules = [] then Ok [] else
  let* rows = read_current ~config ~keeper_caller in
  let patches = lazy (projected ~config file.documents) in
  Masc_result_list.map (fun (route : W.schedule) ->
    let* name = Name.of_string route.id |> Option.to_result ~none:"invalid schedule id" in
    let judgement =
      let* current = find rows route.id in
      compare_route ~keeper_caller ~patches current route
    in
    let standing, seen =
      match judgement with
      | Ok change -> change.standing, Some change.seen
      | Error reason -> Plan.Refused reason, None
    in
    Ok { Plan.item = Settings_item.Schedules; name; standing; seen; changes = []; notes = [] })
    file.schedules
;;

let write ~config current payload =
  let r = current.request in
  let keeper_name = current.route.keeper in
  let saved =
    Keeper_schedule_creation_admission.run config ~keeper_name (fun () ->
      match (Atomic.get Workspace_hooks.schedule_wake_target_registered_fn) config keeper_name with
      | Error reason -> Error (Schedule_service.Creation_rejected reason)
      | Ok false -> Error (Schedule_service.Creation_rejected "예약 대상 Keeper가 등록되지 않았습니다.")
      | Ok true ->
        Schedule_service.update config ~authority:Schedule_store.Operator_authority
          ~now:(Unix.gettimeofday ())
          ~runner_tick_sec:(Env_config_runtime_services.ScheduleRunner.interval_sec_live ())
          ~passes_per_run:(P.runner_passes_per_run P.Keeper_wake)
          ~timing_update:Schedule_store.Keep_timing
          ~expected_instance_id:r.schedule_instance_id
          ~schedule_id:r.schedule_id ~requested_by:r.requested_by ~scheduled_by:r.scheduled_by
          ~due_at:r.due_at ?expires_at:r.expires_at ~payload ~source:r.source
          ~recurrence:r.recurrence ())
  in
  match saved with
  | Ok (_ : D.schedule_request) -> Apply.Written
  | Error err -> Apply.schedule_failure err
;;

let apply ~config ~agent ~keeper_caller routes chosen =
  let rows =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
      (fun () -> read_current ~config ~keeper_caller)
  in
  let one (selection : Apply.chosen) =
    let update current route =
      let patches = lazy (active_patches ~config) in
      match compare_route ~keeper_caller ~patches current route with
      | Error reason -> Apply.Refused reason
      | Ok change ->
        if not (Option.equal String.equal selection.seen (Some change.seen))
        then Apply.Conflict
        else
          match change.payload with
          | None -> Apply.Unchanged
          | Some payload -> write ~config current payload
    in
    let requested () =
      let* route =
        List.find_opt (fun (route : W.schedule) -> String.equal route.id selection.name) routes
        |> Option.to_result ~none:"파일에 이 예약이 없습니다."
      in
      let* rows = rows in
      let* current = find rows route.id in
      match route.delivery with
      | W.Queue _ -> Ok (update current route)
      | W.Patchbay ->
        let config_root = Patchbay_patch_store.config_root_of config in
        Patchbay_patch_files.with_lock ~config_root (fun () -> update current route)
    in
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
  in
  List.map one chosen
;;
