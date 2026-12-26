open Result.Syntax
module String_set = Lane_addon_inventory.String_set

(* RFC-0497 layer one: what section 4.1 would delete from one whole reading,
   with the instances this process holds or cleans up at [now]. The first
   observation of a new worker is compared with the last one its installation
   made ([Lane_addon_instance_record.commit_output]), so the instance that
   made it stays until a newer one has observed. *)
let superseded_count ~now ~(held : Lane_addon_inventory.held) (reading : Lane_addon_retained_binding.retained_reading) =
  let observations, observation_faults =
    Lane_addon_retained_binding.last_observed reading.Lane_addon_retained_binding.readable in
  let uncertain = List.fold_left (fun ids (fault : Lane_addon_retained_binding.retained_fault) ->
    match fault.fault_instance with
    | Some id -> String_set.add id ids
    | None -> ids) String_set.empty observation_faults in
  let last_observed = Lane_addon_retained_binding.Installation_map.fold
    (fun _ (instance_id, _, _) ids -> String_set.add instance_id ids) observations uncertain in
  Lane_addon_superseded.plan
    ~now_ms:(Int64.of_float (now *. 1000.))
    ~live:(fun id -> String_set.mem id held.running || String_set.mem id held.recovering
      || String_set.mem id last_observed)
    ~owner_faulted:(fun (o : Lane_addon_superseded.owner) ->
      Lane_addon_retained_binding.blocking_faults ~id:o.id ~source_path:o.source_path reading.Lane_addon_retained_binding.faults <> [])
    (List.map (fun (binding : Lane_addon_retained_binding.retained_binding) ->
       binding.Lane_addon_retained_binding.superseded) reading.Lane_addon_retained_binding.readable)
(* What one configuration pass removes, planned
   under the configuration lock from the folders listed before [reading] and
   the instances this process held after it. *)
type superseded_removal = { bindings : string list; folders : Lane_addon_store.instance_folder list }
let no_removal = { bindings = []; folders = [] }
(* The instances of the readable bindings that stay. *)
let kept_instances ~eligible (reading : Lane_addon_retained_binding.retained_reading) =
  let leaving = Hashtbl.create (List.length eligible) in
  List.iter (fun id -> Hashtbl.replace leaving id ()) eligible;
  List.filter_map (fun (binding : Lane_addon_retained_binding.retained_binding) ->
    let id = binding.Lane_addon_retained_binding.instance_id in
    if Hashtbl.mem leaving id then None else Some id) reading.Lane_addon_retained_binding.readable
let superseded_removal ~(held : Lane_addon_inventory.held) ~folders ~(reading : Lane_addon_retained_binding.retained_reading) (count : Lane_addon_superseded.count) =
  let named = List.fold_left (fun named fault ->
    match named, fault.Lane_addon_retained_binding.fault_instance with
    | Some ids, Some id -> Some (id :: ids)
    | Some _, None | None, (Some _ | None) -> None) (Some []) reading.Lane_addon_retained_binding.faults in
  let claims = match named with
    | Some named ->
        Lane_addon_superseded.Claimed (kept_instances ~eligible:count.eligible reading @ named
          @ String_set.elements held.running @ String_set.elements held.recovering)
    | None -> Lane_addon_superseded.Unattributed in
  { bindings = count.eligible;
    folders = Lane_addon_superseded.unclaimed ~folder_key:Lane_addon_store.instance_folder_key
      ~instance_key:Lane_addon_store.instance_key claims folders }

(* The receipts of an act that a schedule still owes stay after their worker is
   gone: [scheduled_act] reads there whether the act may have started. The next
   pass plans a folder left here again, and it goes once the occurrence is
   closed. *)
let keep_owed_receipts m ~config removal =
  let holds_receipts = function
    | Lane_addon_store.Action_folder _ -> true
    | Lane_addon_store.Observation_folder _ -> false in
  if not (List.exists holds_receipts removal.folders) then removal else
  let owed =
    let* request_ids = !Lane_addon_instance.owed_scheduled_acts ~config in
    List.fold_left (fun owed request_id ->
      let* owed = owed in
      let* found = Eio.Mutex.use_ro m.Lane_addon_instance.action_mutex (fun () ->
        Lane_addon_instance.offload (fun () -> Lane_addon_store.actions_of_request m.Lane_addon_instance.store ~request_id)) in
      Ok (List.rev_append (List.map fst found) owed)) (Ok []) request_ids in
  let stays = match owed with
    | Ok owed -> fun folder -> List.mem folder owed
    | Error detail ->
        Log.Misc.warn "Lane action receipts of superseded instances stay for this pass: the scheduled acts still owed could not be read: %s" detail;
        holds_receipts in
  { removal with folders = List.filter (fun folder -> not (stays folder)) removal.folders }

(* Deletes retained Lane instance records. Bindings go
   first: a reader then sees an instance that is gone, never one whose
   observations are half removed, and a pass stopped after a binding leaves
   folders the next pass finds unclaimed. A binding that could not be removed
   keeps its instance's folders for the same reason: [retained_action] reads
   a missing receipt under a binding as a request the instance never took.
   Configuration passes run one after
   another on one pulse, and this runs inside its pass, so two removals never
   overlap. One offload per record lets a server stop end the pass between
   records. *)
let remove_superseded m removal =
  match removal with
  | { bindings = []; folders = [] } -> ()
  | { bindings; folders } ->
      let remove relative remove_record =
        match Lane_addon_instance.offload remove_record with
        | Ok () -> true
        | Error detail ->
            Log.Misc.warn "Superseded Lane instance record %s was not removed: %s" relative detail;
            false in
      let removed, stayed = List.partition (fun instance_id ->
        remove (Lane_addon_store.binding_path instance_id)
          (fun () -> Lane_addon_store.remove_binding m.Lane_addon_instance.store ~instance_id)) bindings in
      let stayed = List.map Lane_addon_store.instance_key stayed in
      let leaving = List.filter (fun folder ->
        not (List.mem (Lane_addon_store.instance_folder_key folder) stayed)) folders in
      let removed_folders = List.length (List.filter (fun folder ->
        remove (Lane_addon_store.instance_folder_path folder)
          (fun () -> Lane_addon_store.remove_instance_folder m.Lane_addon_instance.store folder)) leaving) in
      Log.Misc.info "Superseded Lane instances removed: %d of %d bindings and %d of %d instance folders"
        (List.length removed) (List.length bindings) removed_folders (List.length folders)
type superseded_reading = { root : string; eligible : string list; kept : string list }
(* RFC-0497 layer one at server start: the whole reading once, with the
   instances this process holds now. Not under the configuration lock: a
   binding a pass writes meanwhile may fall on either side. *)
let superseded_reading ~config = Eio_context.run_on_owner_domain (fun () ->
  let m = Lane_addon_instance.manager config in
  let* reading = Lane_addon_inventory.read_retained_bindings m in
  let held = Lane_addon_inventory.held m and now = Time_compat.now () in
  Ok (Lane_addon_instance.offload (fun () ->
    let eligible = (superseded_count ~now ~held reading).Lane_addon_superseded.eligible in
    { root = Lane_addon_store.root m.Lane_addon_instance.store; eligible; kept = kept_instances ~eligible reading })))
