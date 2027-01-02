module Authority = Keeper_machine_controller_authority
module Pad = Machine_pad_laws

let refusal (why : Pad.refusal) =
  Lane_addon_call_context.Host_refusal
    (match why with
     | Unnamed -> Rejected "DOS controller calls require a verified named host principal"
     | Caller_left -> Rejected "DOS input after disconnect; reconnect the play session first"
     | Recipient_misnamed message -> Rejected message
     | Recipient_absent name -> Rejected (Printf.sprintf
         "%s is not at the DOS machine: pass to a Keeper, a person or an invited player" name)
     | Not_known detail -> Unavailable detail)

let pass_target arguments =
  Machine_controller_contract.pass_target arguments
    ~parse:(fun name -> Validation.Id_shape.parse name |> Result.map (fun _ -> name))

(* The Play seat lock is held from the first fact read until the worker has
   answered, so a seat cannot leave in between. *)
let mediation ~config ~principal ~participation ~arguments ~handoff ~release_controller:_ ~snapshot ~invoke =
  let caller = match principal with
    | Lane_addon_call_context.Operator | Anonymous -> None
    | Keeper who | Authenticated_agent who | Host_actor who -> Some who in
  let ask = if handoff then Machine_controller_contract.asked_pass (pass_target arguments) else Pad.Play in
  let look () = match snapshot () with
    | Ok holder -> Pad.Seen holder
    | Error detail -> Pad.Unseen detail in
  let admitted = Play_participation.with_lock ~base_path:config.Workspace.base_path (fun lock ->
    match Pad.check (Authority.eyes ~lock ~config) participation caller ask look with
    | Pad.Refuse why -> Error (refusal why)
    | Pad.Send word -> invoke (Some (Lane_addon_call_context.Controller word))) in
  match admitted with
  | Ok result -> result
  | Error detail -> Error (refusal (Pad.Not_known detail))

let dos_event_batch ~author = Machine_addon_events.create ~author ~relay:Machine_dos_host_events.relay

let event_batch ~principal ~name =
  let author = match principal with
    | Lane_addon_call_context.Keeper name | Authenticated_agent name | Host_actor name -> name
    | Operator | Anonymous -> Lane_addon_call_context.actor_label principal in
  match Option.map Lane_addon_sources.activity_of_misc_operation
      (Tool_schemas_misc.misc_operation_of_tool_name name) with
  | Some (Lane_addon_sources.Machine_changed Machine_lane.Dos) -> Some (dos_event_batch ~author)
  | Some (Lane_addon_sources.Machine_changed Machine_lane.Msx) ->
      Some (Machine_addon_events.create ~author ~relay:Machine_msx_host_events.relay)
  | Some (Lane_addon_sources.Tool_completed) | None | Some (Lane_addon_sources.Browser_changed) -> None

let notify_activity ~config ~worker_tool =
  Option.iter (fun operation ->
    Lane_addon_instance.notify_activity ~config
      ~activity:(Lane_addon_sources.activity_of_misc_operation operation))
    (Tool_schemas_misc.misc_operation_of_tool_name worker_tool)

(* The machine that must be switched on for the call. *)
let execution_machine operation arguments =
  match operation with
  | Some (Tool_schemas_misc.Misc_msx tool) ->
      (match tool with
       | Msx_tool.(Load | Restore | Change_disk | Press | Step | Step_until_change) ->
           Some Machine_lane.Msx
       | Msx_tool.(Eject | Export_disk | Save | Delete | Screen | Meta | Checkpoint_info | Peek
                 | Ram_diff) ->
           None)
  | Some ((Tool_schemas_misc.Misc_dos_load | Misc_dos_restore) as operation) ->
      (* One that only lists runs nothing. *)
      (match Tool_schemas_misc.dos_controller_need operation arguments with
       | No_controller -> None
       | Takes_controller | Hands_controller -> Some Machine_lane.Dos)
  | Some (Tool_schemas_misc.Misc_dos_step
      | Misc_dos_press | Misc_dos_click | Misc_dos_type) -> Some Machine_lane.Dos
  | Some Tool_schemas_misc.Misc_dos_pass ->
      (match pass_target arguments with Ok None -> None | Ok (Some _) | Error _ -> Some Machine_lane.Dos)
  | Some (Tool_schemas_misc.Misc_lane_declaration_read) | None
  | Some (Tool_schemas_misc.Misc_lane_declaration_save) | Some (Tool_schemas_misc.Misc_lane_updates)
  | Some (Tool_schemas_misc.Misc_lane_attach) | Some (Tool_schemas_misc.Misc_lane_inspect)
  | Some (Tool_schemas_misc.Misc_lane_observe) | Some (Tool_schemas_misc.Misc_lane_slice)
  | Some (Tool_schemas_misc.Misc_lane_detach) | Some (Tool_schemas_misc.Misc_lane_evidence)
  | Some (Tool_schemas_misc.Misc_lane_act) | Some (Tool_schemas_misc.Misc_lane_action_status)
  | Some (Tool_schemas_misc.Misc_ask) | Some (Tool_schemas_misc.Misc_ask_status)
  | Some (Tool_schemas_misc.Misc_ask_withdraw) | Some (Tool_schemas_misc.Misc_config)
  | Some (Tool_schemas_misc.Misc_dashboard) | Some (Tool_schemas_misc.Misc_gc)
  | Some (Tool_schemas_misc.Misc_sandbox_volume_gc)
  | Some (Tool_schemas_misc.Misc_sandbox_volume_choose_again)
  | Some (Tool_schemas_misc.Misc_sandbox_old_volumes)
  | Some (Tool_schemas_misc.Misc_keeper_waiting_inventory) | Some (Tool_schemas_misc.Misc_tool_help)
  | Some (Tool_schemas_misc.Misc_web_fetch) | Some (Tool_schemas_misc.Misc_web_search)
  | Some (Tool_schemas_misc.Misc_browser_tabs) | Some (Tool_schemas_misc.Misc_browser_read)
  | Some (Tool_schemas_misc.Misc_browser_goto)
  | Some (Tool_schemas_misc.Misc_browser_act) | Some (Tool_schemas_misc.Misc_browser_interact)
  | Some (Tool_schemas_misc.Misc_candle_balance) | Some (Tool_schemas_misc.Misc_candle_catalog)
  | Some (Tool_schemas_misc.Misc_candle_purchase) | Some (Tool_schemas_misc.Misc_candle_equip)
  | Some (Tool_schemas_misc.Misc_candle_gift) | Some (Tool_schemas_misc.Misc_dos_meta)
  | Some (Tool_schemas_misc.Misc_dos_inventory) | Some (Tool_schemas_misc.Misc_dos_eject)
  | Some (Tool_schemas_misc.Misc_dos_screen) | Some (Tool_schemas_misc.Misc_dos_peek)
  | Some (Tool_schemas_misc.Misc_play_room) | Some (Tool_schemas_misc.Misc_dos_save | Tool_schemas_misc.Misc_dos_delete)
  | Some (Tool_schemas_misc.Misc_pull_requests) -> None

let require_activity machine =
  match Runtime.machine_configuration () with
  | None -> Error (Lane_addon_call_context.Host_refusal (Activity_unobserved "Machine activity configuration is unavailable"))
  | Some configuration ->
      let enabled = match machine with
        | Machine_lane.Msx -> configuration.Machine_configuration.msx_enabled
        | Machine_lane.Dos -> configuration.Machine_configuration.dos_enabled in
      if enabled then Ok ()
      else Error (Lane_addon_call_context.Host_refusal (Activity_disabled
        ("machines." ^ Machine_lane.to_wire machine ^ " is off; enable it before new machine work")))

let call_with_participation ~webhook_check ~principal ~model ~config ~participation ~access ~reserved ~(export : Lane_addon_tool_export.t) ~arguments =
  let name = export.tool.name in
  let operation = Tool_schemas_misc.misc_operation_of_tool_name name in
  let authorize = match operation with
    | Some operation ->
        (match Tool_schemas_misc.dos_controller_need operation arguments with
         | Takes_controller ->
             Some (mediation ~config ~principal ~participation ~arguments ~handoff:false)
         | Hands_controller ->
             Some (mediation ~config ~principal ~participation ~arguments ~handoff:true)
         | No_controller -> None)
    | None -> None in
  let authorize = match execution_machine operation arguments with
    | None -> authorize
    | Some machine -> Some (fun ~release_controller ~snapshot ~invoke ->
        let guarded controller = Result.bind (require_activity machine) (fun () -> invoke controller) in
        match authorize with
        | None -> guarded None
        | Some authorize -> authorize ~release_controller ~snapshot ~invoke:guarded) in
  let open Result.Syntax in
  let module Call = Lane_addon_call_context in
  let require_recipient () =
    Lane_webhook_ingress_store.recipient_delivery ~config ~principal
      ~input_schema:export.tool.input_schema ~arguments in
  let refused () = Call.Rejected "checked delivery requires the original webhook recipient" in
  let host result = Result.map_error (fun why -> Lane_addon_exports.Host_refusal why) result in
  let mediate verified ~release_controller:_ ~snapshot:_ ~invoke = invoke (Some verified) in
  let* dispatch = match authorize, webhook_check with
    | Some authorize, None -> Ok (`Ordinary (Some authorize))
    | Some _, Some _ -> Error (Lane_addon_exports.Host_refusal (refused ()))
    | None, None ->
        let* admission = host (Lane_webhook_ingress_store.recipient_admission ~config ~principal
          ~input_schema:export.tool.input_schema ~arguments) in
        Ok (`Ordinary (Option.map mediate admission))
    | None, Some ((route : Lane_addon_tool_export.webhook_route),verify) ->
        let recipient () =
          let* found = require_recipient () in
          match found, principal, access with
          | Some row, Call.Keeper caller, Lane_addon_sources.Keeper reader
            when String.equal caller reader
              && String.equal row.origin.run_id route.webhook_run
              && String.equal row.origin.installation_id route.webhook_installation ->
            Ok row.event_id
          | None, _, _
          | Some _, (Call.Authenticated_agent _ | Host_actor _ | Operator | Anonymous), _
          | Some _, Call.Keeper _, (Lane_addon_sources.Keeper _ | Operator_configuration | Unauthenticated) ->
            Error (refused ()) in
        let* event_id = host (recipient ()) in
        let recheck () =
          let* id = recipient () in
          if not (String.equal event_id id) then Error (refused ())
          else
            let* () = verify () in
            (* Local inventory only. Never call another worker while
               holding its RPC mutex. *)
            let inventory = Lane_addon_exports.webhook_exports ~config ~access ~reserved ~route in
            if List.exists (fun candidate -> candidate == export) inventory.exports
            then Ok () else Error (Call.Unavailable "webhook worker was replaced") in
        Ok (`Directed (route,mediate (Call.Checked_webhook_recipient {event_id;recheck}))) in
  let events = event_batch ~principal ~name in
  let on_result result = Option.iter (fun batch -> Machine_addon_events.record batch result) events in
  let on_complete () = Option.iter Machine_addon_events.ready events in
  let result = match dispatch with
    | `Ordinary authorize ->
        Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete ~on_result ~authorize
          ~principal:(Some principal) ~model ~config ~access ~reserved ~export ~arguments
    | `Directed (route,authorize) ->
        Lane_addon_tool_call.call_checked_webhook ~route ~on_complete ~on_result ~authorize
          ~principal ~config ~access ~reserved ~export ~arguments in
  Machine_addon_events.drain ();
  result

let call = call_with_participation ~webhook_check:None ~participation:Pad.Named_only
let call_checked_webhook ~route ~recheck =
  call_with_participation ~webhook_check:(Some (route,recheck)) ~model:None ~participation:Pad.Named_only

(* Every host tool name: an Add-on export under one of them is never served. *)
let host_tool_names () = Machine_tools.names
  @ List.map (fun (schema : Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas

let call_shared_with_participation ~principal ~config ~participation ~name ~arguments =
  let access = Lane_addon_sources.Unauthenticated in
  let reserved = host_tool_names () in
  let reading = Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved in
  match List.find_opt (fun (conflict : Lane_addon_tool_export.conflict) ->
    String.equal conflict.name name) reading.conflicts with
  | Some conflict -> Error (Lane_addon_exports.Unavailable (Lane_addon_tool_export.conflict_to_string conflict))
  | None ->
      match List.find_opt (fun (export : Lane_addon_tool_export.t) ->
        String.equal export.tool.name name) reading.exports with
      | None -> Error (Lane_addon_exports.Unavailable
          (match Lane_addon_unready.summary (Lane_addon_unready.declaring ~name reading.unready) with
           | Some reason -> reason
           | None -> "No attached shared Add-on provides " ^ name))
      | Some export ->
          call_with_participation ~webhook_check:None ~principal ~model:None ~config ~participation
            ~access ~reserved ~export ~arguments

let call_shared =
  call_shared_with_participation ~participation:Pad.Named_only

let call_shared_for_account_seat ~config ~who ~name ~arguments =
  call_shared_with_participation ~principal:(Lane_addon_call_context.Host_actor who)
    ~config ~participation:Pad.Checked_seat ~name ~arguments

let shared_skill_owner ~config ~name =
  let snapshot = Lane_addon_exports.tool_execution_snapshot ~config
    ~access:Lane_addon_sources.Unauthenticated ~reserved:(host_tool_names ()) in
  List.find_map (fun (serving : Lane_addon_exports.tool_execution) ->
    if String.equal serving.export.tool.name name
    then Some (Lane_addon_exports.tool_execution_skill_owner serving) else None) snapshot.serving

let release_shared_controller ~events ~config ~holder ~by ~reason =
  let access = Lane_addon_sources.Unauthenticated in
  let reserved = host_tool_names () in
  let name = Machine_controller_contract.(dos_tool_name Dos_pass) in
  let reading = Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved in
  match List.find_opt (fun (conflict : Lane_addon_tool_export.conflict) ->
    String.equal conflict.name name) reading.conflicts with
  | Some conflict -> Error (Lane_addon_exports.Unavailable (Lane_addon_tool_export.conflict_to_string conflict))
  | None ->
      match List.find_opt (fun (export : Lane_addon_tool_export.t) ->
        String.equal export.tool.name name) reading.exports with
      | None ->
          (* An installation that declares the controller but cannot serve may
             still hold it in its state, so nothing was released. *)
          (match Lane_addon_unready.summary (Lane_addon_unready.declaring ~name reading.unready) with
           | Some reason -> Error (Lane_addon_exports.Unavailable reason)
           | None -> Ok None)
      | Some export ->
          let authorize ~release_controller ~snapshot:_ ~invoke:_ = release_controller ~holder ~reason in
          Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete:(fun () -> ())
            ~on_result:(Machine_addon_events.record events)
            ~authorize:(Some authorize)
            ~principal:(Some (Lane_addon_call_context.Host_actor by)) ~model:None
            ~config ~access ~reserved ~export ~arguments:(`Assoc [])
          |> Result.map Option.some
