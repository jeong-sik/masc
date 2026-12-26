open Result.Syntax
module Config = Lane_addon_config

type error = Invalid_query | Unavailable | Unreadable

(* Visibility propagates through the inputs of a declaration. A label in
   the rack does not give the caller access to a Keeper's private wiring. *)
let authorized ~access ~caller (snapshot : Config.snapshot) =
  let check (decl : Config.declaration) =
    match Lane_addon_binding_visibility.declaration_desired_visibility
            snapshot.declarations [] decl with
    | Error _ -> None
    | Ok visibility ->
        if Lane_addon_visibility.can_read access visibility
           && Result.is_ok (Lane_addon_visibility.require_visibility_for_caller
               ~access ~keeper_caller:caller ~scope:Keeper_access_scope.Private_read visibility)
        then Some decl else None
  in
  List.filter_map check snapshot.declarations

(* Check only matching rows with the schedule reader. Its authorization
   consults the current installation owner on the Eio domain. *)
let schedules ~config ~caller ~installation_id =
  let read () =
    match Schedule_store.read_state_observed config with
    | Error _ | Ok (_, Schedule_store.Recovery_mirror _) -> [], false
    | Ok (state, (Primary_ledger | Uninitialized)) ->
        List.fold_left (fun (rows, complete) (row : Schedule_domain.schedule_request) ->
          if Schedule_domain.is_terminal row.status then rows, complete else
          match Schedule_payload_projection.lane_act_installation_id_result row with
          | Ok (Some target) when String.equal installation_id target -> row :: rows, complete
          | Ok (Some _ | None) -> rows, complete
          | Error _ -> rows, false) ([], true) state.schedules
  in
  let rows, complete = Systhread_host.run ~label:__FUNCTION__ read in
  List.fold_left (fun (ids, complete) (row : Schedule_domain.schedule_request) ->
    if Tool_schedule.schedule_readable_by ~config ~caller row then
      row.schedule_id :: ids, complete
    else ids, false) ([], complete) rows

let subscriptions ~config ~(context : Server_auth_context.caller_context)
    (d : Config.declaration) =
  match Lane_addon_subscription.configured ~config with
  | Error _ -> [], false
  | Ok rows ->
      let visible (s : Lane_addon_subscription.subscription) =
        String.equal s.installation_id d.id && String.equal s.run_id d.run_id
        && Server_auth_context.can_read_keeper_private ~state:context.state
             context.caller ~keeper:s.keeper_name
      in
      List.filter visible rows, true

(* A page is a worker observation. A previous incarnation, a worker still
   running the old settings or a failed read cannot supply today's URL. *)
let observation ~config ~access ~caller (d : Config.declaration) =
  let page (r : Lane_addon_presentation.reading) = r.format = Url in
  if not (d.enabled && List.exists page d.package.presentation.readings) then None
  else
    let current = Eio_context.run_on_owner_domain (fun () ->
      let ready = (Lane_addon_exports.current_reading ~config ~access).ready in
      List.filter_map (fun ((worker : Lane_addon_instance.entry), _) ->
        match worker.configuration with
        | Some owner when String.equal owner.id d.id && String.equal owner.revision d.revision
                          && String.equal worker.run_id d.run_id && not worker.observation_failed ->
            Some (worker.visibility, worker.instance_id, worker.output)
        | Some _ | None -> None) ready)
    in
    match current with
    | [visibility, id, output] when Result.is_ok
        (Lane_addon_visibility.require_visibility_for_caller
           ~access ~keeper_caller:caller ~scope:Keeper_access_scope.Private_read visibility) ->
        Some (id, output)
    | [] | [_] | _ :: _ :: _ -> None

let read ~(config : Workspace.config) ~(context : Server_auth_context.caller_context) fields =
  let* installation_id = match fields with
    | ["installation_id", id] when String.trim id <> "" -> Ok id
    | _ -> Error Invalid_query
  in
  let access = Patchbay_caller.read_access context.caller in
  let caller = Keeper_access.Caller context.caller in
  let operator = match access with
    | Lane_addon_sources.Operator_configuration -> true
    | Keeper _ | Unauthenticated -> false
  in
  let snapshot = Systhread_host.run ~label:__FUNCTION__ (fun () ->
    Patchbay_offered_jacks.load_addon_config ~base_path:config.base_path
      ~config_root:(Patchbay_patch_store.config_root_of config))
  in
  if not snapshot.complete then Error Unreadable else
  let peers = authorized ~access ~caller snapshot in
  let* declaration = match List.filter (fun (d : Config.declaration) ->
       String.equal d.id installation_id) peers with
    | [d] -> Ok d
    | [] | _ :: _ :: _ -> Error Unavailable
  in
  let patchbay = Systhread_host.run ~label:__FUNCTION__ (fun () ->
    Patchbay_addon_impact.read ~config ~access ~declaration)
  in
  let subscriptions, subscriptions_read = subscriptions ~config ~context declaration in
  let schedules, schedules_read =
    if operator then schedules ~config ~caller ~installation_id else [], false
  in
  let complete = snapshot.issues = [] && subscriptions_read && schedules_read in
  let observation = observation ~config ~access ~caller declaration in
  Ok (Lane_addon_impact.installation ~declaration ~peers ~patchbay ~observation
        ~subscriptions ~schedules ~operator ~complete)
