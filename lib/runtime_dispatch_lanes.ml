(* Where a lane on this surface comes from. [Declared] is a
   [runtime.lanes.<id>] table: the routing endpoint edits it, and a keeper
   assigned to it walks every candidate. [From_assignment] is the
   one-candidate lane [Runtime.resolve_assignment] makes on the spot for an
   assignment that names a runtime rather than a lane -- no table declares it,
   so it has no failover to walk and [remove] has nothing to delete. The two
   used to reach the surface as the same row, which left the reader no way to
   tell a lane that walks from one that cannot. *)
type origin =
  | Declared
  | From_assignment

type assignment_source =
  | Explicit
  | Default

let assignment_source_to_wire = function
  | Explicit -> "explicit"
  | Default -> "default"
;;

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

(* Declared lanes plus the lanes an assignment resolves to on its own. A keeper
   assigned to a bare runtime id dispatches through a lane that no
   [\[runtime.lanes\]] table declares, and reporting only declared lanes would
   hide that lane's candidates from the document that is supposed to say what
   dispatch will do. *)
let dispatchable_lanes ~keeper_names (snapshot : Runtime.dashboard_runtime_resolved_snapshot)
  : (Runtime_lane.t * origin) list
  =
  let declared = snapshot.rs_lanes in
  let seen = List.map Runtime_lane.id declared in
  let implicit =
    keeper_names
    |> List.filter_map (fun keeper -> snd (assignment_target snapshot keeper))
    |> List.filter_map (fun id ->
      match snapshot.rs_resolve_assignment id with
      | `Lane lane when not (List.mem (Runtime_lane.id lane) seen) -> Some lane
      | `Lane _ | `Missing | `Unavailable _ -> None)
    |> List.sort_uniq (fun a b ->
      String.compare (Runtime_lane.id a) (Runtime_lane.id b))
  in
  List.map (fun lane -> lane, Declared) declared
  @ List.map (fun lane -> lane, From_assignment) implicit
;;
