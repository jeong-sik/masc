open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

let keeper_of_visibility = function
  | Lane_addon_visibility.Keeper_only keeper -> Some keeper
  | Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only -> None

let visibility_from_retained_bindings ~installation_id records =
  (* The narrowest reading of the records: one Keeper's before the operator's
     before everyone's. *)
  let narrowest visibilities =
    match List.sort_uniq String.compare (List.filter_map keeper_of_visibility visibilities) with
    | _ :: _ :: _ -> Error "lane installation keeper ownership is ambiguous"
    | [ keeper ] -> Ok (Some (Lane_addon_visibility.Keeper_only keeper))
    | [] ->
      if List.mem Lane_addon_visibility.Operator_only visibilities
      then Ok (Some Lane_addon_visibility.Operator_only)
      else if List.mem Lane_addon_visibility.Shared visibilities
      then Ok (Some Lane_addon_visibility.Shared)
      else Ok None
  in
  let rec scan has_active active detached detached_err = function
    | [] ->
      if has_active
      then narrowest active
      else
        (match detached_err with
         | Some detail -> Error detail
         | None -> narrowest detached)
    | `Assoc fields :: rest ->
      (match Lane_addon_retained_binding.configuration_of_fields fields with
       | Error detail ->
         if Lane_addon_retained_binding.record_is_detached fields
         then scan has_active active detached detached_err rest
         else Error detail
       | Ok None -> scan has_active active detached detached_err rest
       | Ok (Some owner) ->
         if not (String.equal owner.Lane_addon_retained_binding.id installation_id)
         then scan has_active active detached detached_err rest
         else if Lane_addon_retained_binding.record_is_detached fields
         then
           (match Lane_addon_visibility.effective_visibility fields with
            | Error detail ->
              let next_err = match detached_err with Some _ -> detached_err | None -> Some detail in
              scan has_active active detached next_err rest
            | Ok visibility -> scan has_active active (visibility :: detached) detached_err rest)
         else
           (match Lane_addon_visibility.effective_visibility fields with
            | Error detail -> Error detail
            | Ok visibility -> scan true (visibility :: active) detached detached_err rest))
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) :: _ ->
      Error "retained binding must be an object"
  in
  scan false [] [] None records

let visibility_as_it_stands m ~installation_id =
  match
    Lane_addon_instance.entries m
    |> List.filter (fun e ->
      match e.Lane_addon_instance.configuration with
      | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id
      | None -> false)
  with
  | [ producer ] -> Ok (Some producer.Lane_addon_instance.visibility)
  | _ :: _ :: _ -> Error "lane installation identity is ambiguous"
  | [] ->
    (match List.assoc_opt installation_id m.Lane_addon_instance.configuration_visibility with
     | Some visibility -> Ok (Some visibility)
     | None ->
       let* records =
         Lane_addon_instance.offload (fun () -> Lane_addon_store.bindings m.Lane_addon_instance.store)
       in
       visibility_from_retained_bindings ~installation_id records)

(* Before the server runs nothing is live, so the records alone answer. *)
let ask_manager ~config ~installation_id ask =
  if not (Eio_guard.is_ready ())
  then
    let* records = Lane_addon_store.bindings (Lane_addon_store.of_config config) in
    visibility_from_retained_bindings ~installation_id records
  else
    Eio_context.run_on_owner_domain (fun () -> ask (Lane_addon_instance.manager config))

let installation_visibility ~config ~installation_id =
  ask_manager ~config ~installation_id (fun m ->
    Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
      visibility_as_it_stands m ~installation_id))

let installation_visibility_now ~config ~installation_id =
  ask_manager ~config ~installation_id (visibility_as_it_stands ~installation_id)

let keeper_owner visibility =
  Result.map (fun visibility -> Option.bind visibility keeper_of_visibility) visibility

let installation_keeper_owner ~config ~installation_id =
  keeper_owner (installation_visibility ~config ~installation_id)

let installation_keeper_owner_now ~config ~installation_id =
  keeper_owner (installation_visibility_now ~config ~installation_id)

let installation_keeper_owner_for_provision ~config ~installation_id =
  let* current = installation_keeper_owner ~config ~installation_id in
  let* records = Lane_addon_instance.offload (fun () -> Lane_addon_store.bindings (Lane_addon_store.of_config config)) in
  let* retained = keeper_owner (visibility_from_retained_bindings ~installation_id records) in
  match current,retained with
  | Some a,Some b when not (String.equal a b) -> Error "webhook installation retains another private owner"
  | Some owner,(Some _ | None) | None,Some owner -> Ok (Some owner)
  | None,None -> Ok None

(* Whether the installation's one worker stands for its declaration at this
   revision. A worker that finishes its calls in a package refresh stands for
   the declaration it makes way for: that pass found nothing changed but the
   package's directory, and each later pass closes the calls if it finds more. *)
let stands_for_revision m (e : Lane_addon_instance.entry) ~installation_id ~configuration_revision =
  match e.export_activity with
  | Finishing_calls _ ->
      Option.fold m.Lane_addon_instance.configuration_status ~none:false
        ~some:(fun (reading : Lane_addon_instance.configuration_reading) ->
          List.exists (fun (d : Lane_addon_config.declaration) ->
            String.equal d.id installation_id && String.equal d.revision configuration_revision)
            reading.snapshot.declarations)
  | Taking_calls _ | Calls_closed ->
      (match e.configuration with
       | Some owner -> String.equal owner.Lane_addon_retained_binding.revision configuration_revision
       | None -> false)
      && Lifecycle.project e.state <> Detached && Lifecycle.project e.state <> Detaching

let installation_keeper_owner_at_revision ~config ~installation_id ~run_id ~configuration_revision =
  if not (Eio_guard.is_ready ()) then Error "webhook installation runtime is unavailable" else
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
      match Lane_addon_instance.entries m |> List.filter (fun e -> match e.Lane_addon_instance.configuration with
        | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id
        | None -> false) with
      | [entry] ->
        if String.equal entry.Lane_addon_instance.run_id run_id
           && stands_for_revision m entry ~installation_id ~configuration_revision
        then Ok (keeper_of_visibility entry.Lane_addon_instance.visibility)
        else Error "webhook installation revision is not active"
      | [] | _::_ -> Error "webhook installation is absent or ambiguous"))
