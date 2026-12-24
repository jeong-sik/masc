module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* One retained binding as RFC-0497 section 4.1 reads it. *)
let superseded_binding (binding : Lane_addon_retained_binding.retained_binding) =
  let fields = binding.Lane_addon_retained_binding.binding_fields in
  let identity = match Lane_addon_json.text fields "instance_id" with
    | Error _ -> Lane_addon_superseded.Unminted
    | Ok instance_id -> (match Random_id.uuid_v7_time_ms instance_id with
        | Ok minted_ms -> Lane_addon_superseded.Minted { instance_id; minted_ms }
        | Error _ -> Lane_addon_superseded.Unminted) in
  let release = match Lane_addon_retained_binding.lifecycle_of_fields fields with
    | Ok (Lifecycle.Detached (Lifecycle.Never_created | Lifecycle.Released _ | Lifecycle.Native_released _)) ->
        Lane_addon_superseded.Released
    | Ok (Lifecycle.Detached (Lifecycle.Native_retained _) | Lifecycle.Attached | Lifecycle.Observing
         | Lifecycle.Failed _ | Lifecycle.Detaching _)
    | Error _ -> Lane_addon_superseded.Not_released in
  let persistence =
    let package = match List.assoc_opt "package" fields with
      | Some json -> Lane_addon_json.object_ json | None -> Error "missing retained package" in
    match package with
    | Error _ -> Lane_addon_superseded.Package_unreadable
    | Ok package -> (match List.assoc_opt "state_storage" package with
        | Some (`String "ephemeral") -> Lane_addon_superseded.Ephemeral
        | Some (`String "persistent") -> (match Lane_addon_json.text package "id", Lane_addon_retained_binding.retained_runtime package with
            | Ok package_id, Ok runtime -> Lane_addon_superseded.Persistent { package_id; runtime }
            | Error _, (Ok _ | Error _) | Ok _, Error _ -> Lane_addon_superseded.Package_unreadable)
        | Some _ | None -> Lane_addon_superseded.Package_unreadable) in
  { Lane_addon_superseded.identity; release; persistence;
    owner = Option.map (fun (o : Lane_addon_retained_binding.configuration_owner) ->
      { Lane_addon_superseded.id = o.Lane_addon_retained_binding.id; source_path = o.Lane_addon_retained_binding.source_path; revision = o.Lane_addon_retained_binding.revision }) binding.Lane_addon_retained_binding.binding_owner;
    visibility = binding.Lane_addon_retained_binding.read_visibility }
(* RFC-0497 layer one: what section 4.1 would delete from one whole reading,
   with the instances this process holds or cleans up now. *)
let superseded_count m (reading : Lane_addon_retained_binding.retained_reading) =
  Lane_addon_superseded.plan
    ~now_ms:(Int64.of_float (Time_compat.now () *. 1000.))
    ~live:(fun id -> Hashtbl.mem m.Lane_addon_instance.entries id || Hashtbl.mem m.Lane_addon_instance.recovering id)
    ~owner_faulted:(fun (o : Lane_addon_superseded.owner) ->
      Lane_addon_retained_binding.blocking_faults ~id:o.id ~source_path:o.source_path reading.Lane_addon_retained_binding.faults <> [])
    (List.map superseded_binding reading.Lane_addon_retained_binding.readable)
(* What one configuration pass removes, planned
   under the configuration lock from the folders listed before [reading] and
   the instances this process holds at that moment. *)
type superseded_removal = { bindings : string list; folders : Lane_addon_store.instance_folder list }
let no_removal = { bindings = []; folders = [] }
let superseded_removal m ~folders ~(reading : Lane_addon_retained_binding.retained_reading) (count : Lane_addon_superseded.count) =
  let leaving = Hashtbl.create (List.length count.eligible) in
  List.iter (fun id -> Hashtbl.replace leaving id ()) count.eligible;
  let kept = List.fold_left (fun kept (binding : Lane_addon_retained_binding.retained_binding) ->
    match kept, Lane_addon_json.text binding.Lane_addon_retained_binding.binding_fields "instance_id" with
    | Some ids, Ok id -> Some (if Hashtbl.mem leaving id then ids else id :: ids)
    | Some _, Error _ | None, (Ok _ | Error _) -> None) (Some []) reading.Lane_addon_retained_binding.readable in
  let named = List.fold_left (fun named fault ->
    match named, fault.Lane_addon_retained_binding.fault_instance with
    | Some ids, Some id -> Some (id :: ids)
    | Some _, None | None, (Some _ | None) -> None) (Some []) reading.Lane_addon_retained_binding.faults in
  let claims = match kept, named with
    | Some kept, Some named ->
        Lane_addon_superseded.Claimed (kept @ named
          @ List.of_seq (Hashtbl.to_seq_keys m.Lane_addon_instance.entries) @ List.of_seq (Hashtbl.to_seq_keys m.Lane_addon_instance.recovering))
    | None, (Some _ | None) | Some _, None -> Lane_addon_superseded.Unattributed in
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
  let eligible = (superseded_count m reading).Lane_addon_superseded.eligible in
  let leaving = Hashtbl.create (List.length eligible) in
  List.iter (fun id -> Hashtbl.replace leaving id ()) eligible;
  let kept = List.filter_map (fun (binding : Lane_addon_retained_binding.retained_binding) ->
    match Lane_addon_json.text binding.Lane_addon_retained_binding.binding_fields "instance_id" with
    | Ok id when not (Hashtbl.mem leaving id) -> Some id
    | Ok _ | Error _ -> None) reading.Lane_addon_retained_binding.readable in
  Ok { root = Lane_addon_store.root m.Lane_addon_instance.store; eligible; kept })
