open Result.Syntax
module Config = Lane_addon_config

type error = Invalid_query | Unavailable | Unreadable

(* The operator's listing also includes broken declarations. Keep those
   inspectable without crediting their unresolved wires to another owner. *)
let connections ~(visible : Patchbay_offered_jacks.visible_declarations)
    ~installation_id (snapshot : Config.snapshot) =
  let visibility = Lane_addon_binding_visibility.declaration_desired_visibility snapshot.declarations in
  let resolved (d : Config.declaration) = Result.is_ok (visibility d.id) in
  let peers, unresolved =
    if visible.operator then List.partition resolved visible.visible_rows
    else visible.visible_rows, [] in
  let selected (d : Config.declaration) = String.equal d.id installation_id in
  peers, List.find_opt selected unresolved, List.compare_lengths peers snapshot.declarations = 0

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
      let collect (s : Lane_addon_subscription.subscription) (visible, complete) =
        if not (String.equal s.installation_id d.id && String.equal s.run_id d.run_id)
        then visible, complete
        else if Server_auth_context.can_read_keeper_private ~state:context.state
            context.caller ~keeper:s.keeper_name
        then s :: visible, complete
        else visible, false
      in
      List.fold_right collect rows ([], true)

(* A page is a worker observation. A previous incarnation, a worker still
   running the old settings or a failed read cannot supply today's URL. *)
let observation ~config ~reader (d : Config.declaration) =
  let page (r : Lane_addon_presentation.reading) = r.format = Url in
  if List.exists page d.package.presentation.readings then
    Lane_addon_snapshot.current_output ~config ~reader d
  else None

let read ~(config : Workspace.config) ~(context : Server_auth_context.caller_context) fields =
  let* installation_id = match fields with
    | ["installation_id", id] when String.trim id <> "" -> Ok id
    | _ -> Error Invalid_query
  in
  let reader = Lane_addon_visibility.reader_of_request context.caller in
  let snapshot = Systhread_host.run ~label:__FUNCTION__ (fun () ->
    Patchbay_offered_jacks.load_addon_config ~base_path:config.base_path
      ~config_root:(Patchbay_patch_store.config_root_of config))
  in
  if not snapshot.complete then Error Unreadable else
  let visible = Patchbay_offered_jacks.visible_declarations ~reader snapshot.declarations in
  let operator = visible.operator in
  let peers, unresolved, peers_read = connections ~visible ~installation_id snapshot in
  match List.filter (fun (d : Config.declaration) -> String.equal d.id installation_id) peers,
        unresolved with
  | [], Some d when operator -> Ok (Lane_addon_impact.unresolved d)
  | [], (None | Some _) | [_], Some _ | _ :: _ :: _, _ -> Error Unavailable
  | [declaration], None ->
      let patchbay = Systhread_host.run ~label:__FUNCTION__ (fun () ->
        Patchbay_addon_impact.read ~config ~visible ~declaration)
      in
      let subscriptions, subscriptions_read = subscriptions ~config ~context declaration in
      let schedules, schedules_read =
        if operator then schedules ~config ~caller:reader.keeper_caller ~installation_id else [], false
      in
      let complete = snapshot.issues = [] && peers_read && subscriptions_read && schedules_read in
      let observation = observation ~config ~reader declaration in
      Ok (Lane_addon_impact.installation ~declaration ~peers ~patchbay ~observation
            ~subscriptions ~schedules ~operator ~complete)
