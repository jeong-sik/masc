open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

let owner_from_retained_bindings ~installation_id records =
  let pick_unique owners =
    match List.sort_uniq String.compare owners with
    | [] -> Ok None
    | [ keeper ] -> Ok (Some keeper)
    | _ :: _ :: _ -> Error "lane installation keeper ownership is ambiguous"
  in
  let rec scan has_active active detached detached_err = function
    | [] ->
      if has_active
      then pick_unique active
      else
        (match detached_err with
         | Some detail -> Error detail
         | None -> pick_unique detached)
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
           (match Lane_addon_visibility.visibility_of_fields fields with
            | Error detail ->
              let next_err = match detached_err with Some _ -> detached_err | None -> Some detail in
              scan has_active active detached next_err rest
            | Ok (Lane_addon_visibility.Keeper_only keeper) -> scan has_active active (keeper :: detached) detached_err rest
            | Ok (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) -> scan has_active active detached detached_err rest)
         else
           (match Lane_addon_visibility.visibility_of_fields fields with
            | Error detail -> Error detail
            | Ok (Lane_addon_visibility.Keeper_only keeper) -> scan true (keeper :: active) detached detached_err rest
            | Ok (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) -> scan true active detached detached_err rest))
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) :: _ ->
      Error "retained binding must be an object"
  in
  scan false [] [] None records

let installation_keeper_owner ~config ~installation_id =
  if not (Eio_guard.is_ready ())
  then
    let* records = Lane_addon_store.bindings (Lane_addon_store.of_config config) in
    owner_from_retained_bindings ~installation_id records
  else
    Eio_context.run_on_owner_domain (fun () ->
      let m = Lane_addon_instance.manager config in
      Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
        match
          Lane_addon_instance.entries m
          |> List.filter (fun e ->
            match e.Lane_addon_instance.configuration with
            | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id
            | None -> false)
        with
        | [ producer ] ->
          (match producer.Lane_addon_instance.visibility with
           | Lane_addon_visibility.Keeper_only keeper -> Ok (Some keeper)
           | Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only -> Ok None)
        | _ :: _ :: _ -> Error "lane installation identity is ambiguous"
        | [] ->
          (match List.assoc_opt installation_id m.Lane_addon_instance.configuration_visibility with
           | Some (Lane_addon_visibility.Keeper_only keeper) -> Ok (Some keeper)
           | Some (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) -> Ok None
           | None ->
             let* records = Lane_addon_instance.offload (fun () -> Lane_addon_store.bindings m.Lane_addon_instance.store) in
             owner_from_retained_bindings ~installation_id records)))

let installation_keeper_owner_for_provision ~config ~installation_id =
  let* current = installation_keeper_owner ~config ~installation_id in
  let* records = Lane_addon_instance.offload (fun () -> Lane_addon_store.bindings (Lane_addon_store.of_config config)) in
  let* retained = owner_from_retained_bindings ~installation_id records in
  match current,retained with
  | Some a,Some b when not (String.equal a b) -> Error "webhook installation retains another private owner"
  | Some owner,(Some _ | None) | None,Some owner -> Ok (Some owner)
  | None,None -> Ok None

let installation_keeper_owner_at_revision ~config ~installation_id ~run_id ~configuration_revision =
  if not (Eio_guard.is_ready ()) then Error "webhook installation runtime is unavailable" else
  Eio_context.run_on_owner_domain (fun () ->
    let m = Lane_addon_instance.manager config in
    Eio.Mutex.use_ro m.Lane_addon_instance.configuration_mutex (fun () ->
      match Lane_addon_instance.entries m |> List.filter (fun e -> match e.Lane_addon_instance.configuration with
        | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id
        | None -> false) with
      | [entry] ->
        (match entry.Lane_addon_instance.configuration with
         | Some owner when String.equal owner.Lane_addon_retained_binding.revision configuration_revision && String.equal entry.Lane_addon_instance.run_id run_id
             && Lifecycle.project entry.Lane_addon_instance.state <> Detached && Lifecycle.project entry.Lane_addon_instance.state <> Detaching ->
             (match entry.Lane_addon_instance.visibility with Lane_addon_visibility.Keeper_only keeper -> Ok (Some keeper) | Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only -> Ok None)
         | Some _ | None -> Error "webhook installation revision is not active")
      | [] | _::_ -> Error "webhook installation is absent or ambiguous"))
