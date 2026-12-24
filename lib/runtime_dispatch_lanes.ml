type assignment_source =
  | Explicit
  | Default

(* Mirrors [Keeper_meta_contract.runtime_id_of_meta]: a keeper with no
   [\[runtime.assignments\]] entry (or a blank one) runs on [\[runtime\].default].
   Duplicating that exact fallback here (rather than only reporting explicit
   assignments) is bug #14's fix — the resolved document must match what a
   turn actually dispatches to. *)
let target ~assignments ~default keeper_name =
  match List.assoc_opt keeper_name assignments with
  | Some id when String.trim id <> "" -> Explicit, Some (String.trim id)
  | Some _ | None -> Default, default
;;

let assignment_target (snapshot : Runtime.dashboard_runtime_resolved_snapshot) =
  target
    ~assignments:snapshot.rs_assignments
    (* The route the default names, which is what [resolve_assignment] is given
       for a keeper with no assignment; [default] is only the runtime it enters
       on. *)
    ~default:(Option.bind snapshot.rs_default_runtime (fun _ -> snapshot.rs_default_route))
;;

(* Union of explicit [\[runtime.assignments\]] keys, the keeper registry and the
   declared Keepers: an assignment can name a keeper whose directory has not
   materialized yet, the registry can list keepers with no assignment at all
   (the default riders bug #14 is about), and a Keeper that has not been turned
   on yet has only its declaration. A person's Keeper is none of these: it runs
   on what its owner gave it. *)
let operator_keeper_names ~assignments ~(config : Workspace.config) : string list =
  let assigned = List.map fst assignments in
  let registered =
    (match Keeper_meta_store.keeper_names_result config with
     | Ok names -> names
     | Error detail ->
       Log.Keeper.warn "operator_keeper_names: keeper names unread: %s" detail;
       [])
  in
  let reading = Runtime_account_access.read_once () in
  assigned @ registered @ Keeper_meta_store.configured_keeper_names config
  |> List.sort_uniq String.compare
  |> List.filter (fun name -> not (Runtime_account_access.names_persons_keeper reading name))
;;
