open Lane_addon_types
open Result.Syntax

(* Whether this access is offered what a declaration's installation serves,
   its tools and its browser: the operator every one, another access the ones
   whose desired visibility admits it. A listing asks
   [Lane_addon_visibility.reads], which knows a person. *)
let reads_declaration m ~access id =
  (match access with
   | Lane_addon_sources.Operator_configuration -> true
   | Keeper _ | Unauthenticated -> false)
  || List.exists (fun (known, visibility) -> known = id && Lane_addon_visibility.can_read access visibility) m.Lane_addon_instance.configuration_visibility

let binding_visibility_with ~access ~resolve_visibility ~shared_storage binding =
  let* sources = Lane_addon_sources.parse binding in
  let merge left right = match left, right with
    | Lane_addon_visibility.Shared, value | value, Lane_addon_visibility.Shared -> value
    | Lane_addon_visibility.Keeper_only a, Lane_addon_visibility.Keeper_only b when String.equal a b -> Lane_addon_visibility.Keeper_only a
    | Lane_addon_visibility.Operator_only, _ | _, Lane_addon_visibility.Operator_only | Lane_addon_visibility.Keeper_only _, Lane_addon_visibility.Keeper_only _ -> Lane_addon_visibility.Operator_only in
  List.fold_left (fun result source ->
    let* current = result in
    let* restriction = match source with
      | Lane_addon_sources.Lane_output {installation_id;_} ->
          let* visibility = resolve_visibility installation_id in
          let* () = Lane_addon_visibility.require_read access visibility
            |> Result.map_error (fun _ -> "upstream installation is unavailable to this caller") in
          Ok visibility
      | Lane_addon_sources.Snapshot_file _ | Lane_addon_sources.Msx_capture _
      | Lane_addon_sources.Dos_capture _ | Lane_addon_sources.Browser_document _ -> Ok Lane_addon_visibility.Shared in
    (* Two different Keeper owners fold to Operator_only. Check each source
       first so combining them cannot admit a disallowed input. *)
    if Lane_addon_visibility.storage_input_allowed ~shared_storage restriction then Ok (merge current restriction)
    else Error Lane_addon_visibility.storage_input_error) (Ok Lane_addon_visibility.Shared) sources

let binding_visibility m ~access ?resolve_visibility binding =
  let resolve_visibility = match resolve_visibility with
    | Some resolve -> resolve
    | None -> fun installation_id ->
        (match Lane_addon_instance.entries m |> List.filter (fun e -> match e.Lane_addon_instance.configuration with
            | Some owner -> String.equal owner.Lane_addon_retained_binding.id installation_id | None -> false) with
          | [producer] -> Ok producer.Lane_addon_instance.visibility
          | [] -> (match List.assoc_opt installation_id m.Lane_addon_instance.configuration_visibility with
              | Some visibility -> Ok visibility
              | None -> Error "upstream installation is unavailable to this caller")
          | _ -> Error "upstream installation identity is ambiguous") in
  let* inherited = binding_visibility_with ~access ~resolve_visibility ~shared_storage:false binding in
  Lane_addon_visibility.narrow_by_records ~binding inherited

let installation_visibility (d:Lane_addon_config.declaration) inherited =
  (* A worker may include what it reads in its observation, state or output.
     Keep the entire installation private even before the first grant. *)
  let* restricted = Lane_addon_visibility.narrow_by_records ~binding:d.binding inherited in
  let* inherited = match inherited with
    | Lane_addon_visibility.Keeper_only _ when restricted = Lane_addon_visibility.Operator_only ->
        Error "record grants conflict with a Keeper-owned source"
    | Keeper_only _ | Shared | Operator_only -> Ok restricted in
  let* inherited = match d.package.shared_storage, inherited with
    | false, any -> Ok any
    | true, (Lane_addon_visibility.Shared | Lane_addon_visibility.Operator_only) -> Ok Lane_addon_visibility.Operator_only
    | true, Lane_addon_visibility.Keeper_only _ -> Error Lane_addon_visibility.storage_input_error
  in
  let* owner = Lane_webhook_config.keeper_owner d.webhooks in
  match owner,inherited with
  | None,visibility -> Ok visibility
  | Some keeper,Lane_addon_visibility.Shared -> Ok (Lane_addon_visibility.Keeper_only keeper)
  | Some keeper,Lane_addon_visibility.Keeper_only existing when String.equal keeper existing -> Ok inherited
  | Some _,(Lane_addon_visibility.Keeper_only _ | Lane_addon_visibility.Operator_only) -> Error "webhook declaration conflicts with the installation's existing private owner"

let rec declaration_desired_visibility declarations visiting (d : Lane_addon_config.declaration) =
  if List.mem d.id visiting
  (* The members are named for the same reason the missing installation
     is below: the declaration that reports the cycle may stand outside it. *)
  then Error ("Lane output connection cycle: " ^ String.concat " -> " (List.rev (d.id :: visiting)))
  else let* inherited = binding_visibility_with ~access:Lane_addon_sources.Operator_configuration
    ~shared_storage:d.package.shared_storage
    ~resolve_visibility:(fun id ->
      match List.filter (fun (candidate : Lane_addon_config.declaration) -> String.equal candidate.id id)
        declarations with
      | [producer] -> declaration_desired_visibility declarations (d.id :: visiting) producer
      (* The id is named: the declaration that reports this may read the
         missing one through another that is off and reports nothing. *)
      | [] -> Error (Printf.sprintf "upstream installation %s is unavailable" id)
      | _ -> Error "upstream installation identity is ambiguous") d.binding in
  installation_visibility d inherited

let declaration_visibilities declarations =
  List.filter_map (fun (d : Lane_addon_config.declaration) ->
    match declaration_desired_visibility declarations [] d with
    | Ok visibility -> Some (d.id, visibility)
    | Error _ -> None) declarations

let filter_visible_declarations ~(reader : Lane_addon_visibility.reader) declarations =
  match reader.access with
  | Lane_addon_sources.Operator_configuration -> declarations
  | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated ->
      let visibilities = declaration_visibilities declarations in
      List.filter (fun (d : Lane_addon_config.declaration) ->
        List.exists (fun (known, visibility) ->
          String.equal known d.id && Lane_addon_visibility.reads reader visibility) visibilities)
        declarations
let preserve_state_owner ~configuration ~visibility ~(package : package) bindings =
  match configuration, package.state_storage with
  | None, _ | Some _, Ephemeral -> Ok ()
  | Some (owner : Lane_addon_retained_binding.configuration_owner), Persistent ->
      List.fold_left (fun result value ->
        let* () = result in
        let* fields = Lane_addon_json.object_ value in
        let* previous_owner = Lane_addon_retained_binding.configuration_of_fields fields in
        match previous_owner with
        | Some previous when previous.Lane_addon_retained_binding.id = owner.Lane_addon_retained_binding.id ->
            let* previous_package = match List.assoc_opt "package" fields with
              | Some value -> Lane_addon_json.object_ value | None -> Error "missing retained package" in
            let* previous_id = Lane_addon_json.text previous_package "id" in
            if previous_id <> package.id
               || List.assoc_opt "state_storage" previous_package <> Some (`String "persistent")
            then Ok ()
            else
              let* previous_runtime = Lane_addon_retained_binding.retained_runtime previous_package in
              (* A package can retain bytes from its folders or from another
                 private producer. The durable state outlives this revision. *)
              let* previous_visibility = Lane_addon_visibility.visibility_of_fields fields in
              if previous_runtime <> Lane_addon_types.container_runtime package then
                Error "Persistent state belongs to a different runtime; use a new installation id"
              else if not (Lane_addon_visibility.visibility_covers visibility previous_visibility) then
                Error "Persistent state has a more restrictive owner; use a new installation id"
              else Ok ()
        | None | Some _ -> Ok ()) (Ok ()) bindings
