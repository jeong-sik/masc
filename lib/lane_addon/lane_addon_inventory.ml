open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
module String_set = Set.Make (String)
open Result.Syntax

(* Taken on the owner domain, after a reading, so that the reading can be laid
   against it on another thread. *)
type held = { running : String_set.t; recovering : String_set.t }
let held m =
  let ids table = String_set.of_seq (Hashtbl.to_seq_keys table) in
  { running = ids m.Lane_addon_instance.entries; recovering = ids m.Lane_addon_instance.recovering }

type inventory_presence = Live | Retained
type inventory_instance = {
  instance_id : string; incarnation : string; run_id : string;
  package_id : string; title : string; package_revision : string;
  ui_category : Lane_addon_category.t option;
  configuration : Lane_addon_retained_binding.configuration_owner option;
  presence : inventory_presence; phase : phase;
}
(* One retained record the inventory could not list. [issue_owner] is the
   owner the record names. *)
type inventory_issue = {
  issue_path : string;
  issue_owner : Lane_addon_retained_binding.retained_owner;
  issue_terminal : bool;
  issue_reason : Lane_addon_retained_binding.retained_fault_reason;
}
type inventory = { instances : inventory_instance list; issues : inventory_issue list }
let rec unique_json = function
  | `Assoc fields ->
      let* () = Json_util.reject_unknown_fields ~surface:"retained binding" ~allowed:(List.map fst fields) fields in
      List.fold_left (fun result (_, value) -> let* () = result in unique_json value) (Ok ()) fields
  | `List values -> List.fold_left (fun result value -> let* () = result in unique_json value) (Ok ()) values
  | _ -> Ok ()
(* The records of the cleanups this process is running. Each stands in place of
   the stored record of the same instance. *)
let recovery_bindings m =
  Hashtbl.to_seq_values m.Lane_addon_instance.recovering |> List.of_seq |> List.map (fun recovery ->
    let fields,state = match recovery with
      | Lane_addon_instance.Cleaning fields -> fields,Lifecycle.Detaching (Lane_addon_retained_binding.failed_in fields)
      | Lane_addon_instance.Publishing_cleanup publication -> publication.Lane_addon_instance.fields,Lifecycle.Detaching (Lane_addon_retained_binding.failed_in publication.Lane_addon_instance.fields)
      | Lane_addon_instance.Cleanup_request_failed (fields,message) ->
          fields,Lane_addon_retained_binding.failed_after fields (Lifecycle.Persistence_failed ("cleanup request persistence: " ^ message))
      | Lane_addon_instance.Cleanup_unconfirmed (fields,message) ->
          fields,Lane_addon_retained_binding.failed_after fields (Lifecycle.Cleanup_unconfirmed message)
      | Lane_addon_instance.Cleanup_commit_failed (publication,message) ->
          publication.Lane_addon_instance.fields,Lane_addon_retained_binding.failed_after publication.Lane_addon_instance.fields (Lifecycle.Persistence_failed ("cleanup state persistence: " ^ message)) in
    Lane_addon_retained_binding.replace_state fields state)
(* The stored records, judged on the thread that read them: a store keeps the
   record of every released instance, and judging them all on the owner domain
   would hold its other fibers. *)
type stored_reading = { judged : Lane_addon_retained_binding.retained_reading; unreadable_files : Lane_addon_retained_binding.retained_fault list }
let judge_stored (stored : Lane_addon_store.binding_reading) =
  { judged = Lane_addon_retained_binding.split_retained stored.readable;
    unreadable_files = List.map Lane_addon_retained_binding.fault_of_unreadable stored.unreadable }
let retained_reading m stored =
  let not_recovering id = not (Hashtbl.mem m.Lane_addon_instance.recovering id) in
  let recovering = Lane_addon_retained_binding.split_retained (recovery_bindings m) in
  { Lane_addon_retained_binding.readable = List.filter (fun binding -> not_recovering binding.Lane_addon_retained_binding.instance_id) stored.judged.Lane_addon_retained_binding.readable
      @ recovering.Lane_addon_retained_binding.readable;
    faults = List.filter (fun fault -> Option.fold ~none:true ~some:not_recovering fault.Lane_addon_retained_binding.fault_instance) stored.judged.Lane_addon_retained_binding.faults
      @ recovering.Lane_addon_retained_binding.faults @ stored.unreadable_files }
let read_retained_bindings m =
  let* stored = Lane_addon_instance.offload (fun () ->
    Lane_addon_store.read_bindings m.Lane_addon_instance.store |> Result.map judge_stored) in
  Ok (retained_reading m stored)
(* One instance's retained binding: only its file is read, with the same
   recovery overlay, so a cleanup in progress reads as it does in the whole
   reading. *)
let read_retained_binding m ~instance_id =
  let* stored = Lane_addon_instance.offload (fun () ->
    Lane_addon_store.read_binding m.Lane_addon_instance.store ~instance_id |> Result.map judge_stored) in
  Ok (retained_reading m stored)
let is_running held (binding : Lane_addon_retained_binding.retained_binding) =
  String_set.mem binding.Lane_addon_retained_binding.instance_id held.running
let without_live ~held reading =
  { reading with Lane_addon_retained_binding.readable = List.filter (fun binding -> not (is_running held binding)) reading.Lane_addon_retained_binding.readable }
(* The record decoder the inventory applies to one retained binding file.
   [recovering] names the instances this process is still cleaning up; it only
   changes the projected phase, never whether a record is read, so it is asked
   of the decoded record and not of the decoder. *)
let retained_inventory_instance json
  : (recovering:(string -> bool) -> inventory_instance, Lane_addon_retained_binding.retained_fault_reason) result =
  let invalid result = Result.map_error (fun detail -> Lane_addon_retained_binding.Record_invalid detail) result in
  let* () = invalid (unique_json json) in
  let* _, _, fields = invalid (Lane_addon_store.binding_sequence json) in
  let* _visibility = Lane_addon_retained_binding.read_authority fields in
  let* instance_id = invalid (Lane_addon_json.text fields "instance_id") in
  let* incarnation = invalid (Lane_addon_json.text fields "incarnation") in
  let* () = if incarnation=instance_id then Ok ()
    else invalid (Error "retained incarnation does not match its instance identity") in
  let* run_id = invalid (Lane_addon_json.text fields "run_id") in
  let* package_id = invalid (Lane_addon_json.text fields "addon_id") in
  let* title = invalid (Lane_addon_json.text fields "title") in
  let* package_revision = invalid (Lane_addon_json.text fields "revision") in
  let* ui_category = invalid (match List.assoc_opt "package" fields with
    | None -> Ok None
    | Some (`Assoc package) -> (match List.assoc_opt "ui_category" package with
        | None -> Ok None
        | Some value -> Lane_addon_category.of_json value |> Result.map Option.some)
    | Some _ -> Error "invalid retained package metadata") in
  let* configuration = match List.assoc_opt "configuration" fields with
    | None -> invalid (Error "missing retained configuration owner")
    | Some _ -> invalid (Lane_addon_retained_binding.configuration_of_fields fields) in
  let* recorded = invalid (Lane_addon_retained_binding.lifecycle_of_fields fields) in
  (* The listing shows neither the sequence nor the limit, but no reader answers
     for a record that lacks one: it is an issue here and not a record that no
     listing names. *)
  let* (_ : int) = invalid (Lane_addon_store.binding_reply_limit fields) in
  Ok (fun ~recovering ->
    let state = match recorded with
      | Lifecycle.Detached release -> Lifecycle.Detached release
      | Lifecycle.Failed failed -> Lifecycle.Failed failed
      | Lifecycle.Detaching previous when recovering instance_id ->
          Lifecycle.Detaching previous
      | Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ ->
          Lifecycle.Failed (Lifecycle.failed Lifecycle.Previous_process) in
    {instance_id;incarnation;run_id;package_id;title;package_revision;ui_category;
      configuration;presence=Retained;phase=Lifecycle.project state})
let decode_record ~path json =
  Result.map_error (fun reason ->
    let owner, terminal = match json with
      | `Assoc fields ->
          let owner = Lane_addon_retained_binding.owner_of_fields fields in
          owner, Lane_addon_retained_binding.owner_is_terminal owner fields
      | _ -> Lane_addon_retained_binding.Owner_unreadable, false in
    { issue_path = path; issue_owner = owner; issue_terminal = terminal; issue_reason = reason })
    (retained_inventory_instance json)

(* A file with a conflicting name cannot borrow either the exemption for
   detached history or the in-process recovery of the instance it names. *)
let decode_file ~path json =
  match Lane_addon_store.binding_file_id ~path json with
  | Ok id -> Some id, decode_record ~path json
  | Error detail ->
      None, Error { issue_path = path; issue_owner = Lane_addon_retained_binding.Owner_unreadable;
        issue_terminal = false; issue_reason = Lane_addon_retained_binding.Record_invalid detail }

let check_inventory_record ~path json =
  match snd (decode_file ~path json) with
  | Ok _ -> Ok ()
  | Error issue when issue.issue_terminal -> Ok ()
  | Error issue -> Error (Lane_addon_retained_binding.retained_fault_message issue.issue_reason)
let live_instance (e : Lane_addon_instance.entry) =
  { instance_id=e.Lane_addon_instance.instance_id; incarnation=e.Lane_addon_instance.instance_id; run_id=e.Lane_addon_instance.run_id;
    package_id=e.Lane_addon_instance.package.id; title=e.Lane_addon_instance.package.title; package_revision=e.Lane_addon_instance.package.revision;
    ui_category=e.Lane_addon_instance.package.ui_category;
    configuration=e.Lane_addon_instance.configuration; presence=Live; phase=Lane_addon_instance.phase_of e }
let live_instances ~config = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
  | None -> []
  | Some m -> List.map live_instance (Lane_addon_instance.entries m))
let live_of_declaration ~config ~run_id ~installation_id =
  live_instances ~config |> List.filter_map (fun (instance : inventory_instance) ->
    match instance.configuration with
    | Some owner when String.equal instance.run_id run_id
        && String.equal owner.Lane_addon_retained_binding.id installation_id -> Some instance.instance_id
    | Some _ | None -> None)
let exact_output_of_declaration ~config ~run_id ~installation_id ~output =
  Eio_context.run_on_owner_domain (fun () ->
    match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
    | None -> None
    | Some m ->
        Lane_addon_instance.entries m |> List.find_map (fun (e : Lane_addon_instance.entry) ->
          match e.configuration with
          | Some owner when String.equal e.run_id run_id
              && String.equal owner.Lane_addon_retained_binding.id installation_id ->
              List.find_opt (fun (declared : exact_output) -> String.equal declared.name output)
                e.package.exact_outputs
          | Some _ | None -> None))
let jobs_of (declaration : Lane_addon_config.declaration) =
  declaration.package.exact_outputs |> List.filter_map (fun (output : exact_output) ->
    (* A declaration that loaded has an id and names its outputs by the same
       rule, so the lane is always there. *)
    match Runtime_schema.addon_lane ~declaration_id:declaration.id ~output:output.name with
    | Ok lane -> Some (lane, output)
    | Error (_ : string) -> None)
let described_in (declaration : Lane_addon_config.declaration) =
  jobs_of declaration |> List.filter_map (fun (lane, (output : exact_output)) ->
    Option.map (fun words -> lane, words) output.description)
let asked_in (declaration : Lane_addon_config.declaration) =
  if not declaration.enabled then []
  else
    jobs_of declaration |> List.filter_map (fun (lane, (output : exact_output)) ->
      match output.route with Lane_or_patch -> Some lane | Patch_only -> None)
let from_declarations ~config read = Eio_context.run_on_owner_domain (fun () ->
  Option.bind (Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config))
    (fun m -> m.Lane_addon_instance.configuration_status)
  |> Option.fold ~none:[] ~some:(fun (reading : Lane_addon_instance.configuration_reading) ->
    List.concat_map read reading.Lane_addon_instance.snapshot.declarations))
let described_jobs ~config = from_declarations ~config described_in
let asked_jobs ~config = from_declarations ~config asked_in
(* The stored records are decoded on the thread that read them, as
   [read_retained_bindings] judges them, and the detached ones, nearly all of
   them, are left there: no declaration waits on a stopped worker
   ([Lane_addon_application.observe]). What this process holds, its live
   workers and its cleanups, is then laid over the rest on the owner domain. *)
let inventory_at_root ~root =
  let stored, decoded = Lane_addon_instance.offload (fun () ->
    let stored = Lane_addon_store.binding_inventory ~root in
    stored, List.filter_map (fun (path,json) ->
      let named, record = decode_file ~path json in
      match record with
      | Ok instance when (instance ~recovering:(Fun.const false)).phase = Detached -> None
      | (Ok _ | Error _) as record -> Some (named, record)) stored.records) in
  let manager = Hashtbl.find_opt Lane_addon_instance.managers root in
  let live = match manager with
    | None -> []
    | Some m -> List.map live_instance (Lane_addon_instance.entries m) in
  let is_live instance_id = Option.exists (fun m -> Hashtbl.mem m.Lane_addon_instance.entries instance_id) manager in
  let recovering instance_id = Option.exists (fun m -> Hashtbl.mem m.Lane_addon_instance.recovering instance_id) manager in
  let pending = match manager with
    | None -> []
    | Some m -> List.map (decode_record ~path:root) (recovery_bindings m) in
  let stored_issues = List.map (fun (path, detail) ->
    { issue_path = path; issue_owner = Lane_addon_retained_binding.Owner_unreadable; issue_terminal = false;
      issue_reason = Lane_addon_retained_binding.Store_unreadable detail }) stored.issues in
  let records = List.filter_map (fun (named, record) ->
    if Option.exists recovering named then None else Some record) decoded in
  let retained,issues = List.fold_left (fun (values,issues) -> function
    | Error issue -> values,issue::issues
    | Ok instance ->
        let value : inventory_instance = instance ~recovering in
        if is_live value.instance_id then values,issues else value::values,issues)
    ([],stored_issues) (records @ pending) in
  {instances=List.sort (fun (a : inventory_instance) b -> String.compare a.instance_id b.instance_id) (live @ retained);
   issues=List.sort_uniq Stdlib.compare issues}
let inventory_issue_message (issue : inventory_issue) =
  issue.issue_path ^ ": " ^ Lane_addon_retained_binding.retained_fault_message issue.issue_reason
(* The same owner-domain observation serves Inspect and the common inventory.
   The supplied inventory was captured after retained filesystem reads; no work
   is started, reconciled or cleaned by this projection. *)
let configuration_application m ~reader ~(reading : Lane_addon_instance.configuration_reading)
    ~(inventory : inventory option) (d : Lane_addon_config.declaration) =
  match inventory with
  | None ->
      let live_running =
        Hashtbl.to_seq_values m.Lane_addon_instance.entries
        |> Seq.exists (fun (e : Lane_addon_instance.entry) ->
          Lane_addon_visibility.reads reader e.Lane_addon_instance.visibility
          && e.Lane_addon_instance.running && e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping
          && match e.Lane_addon_instance.configuration with
             | Some owner -> owner.Lane_addon_retained_binding.id = d.id || owner.Lane_addon_retained_binding.source_path = d.source_path
             | None -> false)
      in
      let status_note =
        if not d.enabled then "비활성 선언 (상세 실행 이력은 운영자 권한 필요)"
        else if live_running then "활성 워커 실행 중 (세부 이력은 운영자 권한 필요)"
        else "상세 적용 상태는 운영자 권한에서 확인 가능"
      in
      Lane_addon_application.Unknown [status_note]
  | Some inventory ->
      let workers = inventory.instances |> List.filter_map (fun (item : inventory_instance) ->
        match item.configuration with
        | None -> None
        | Some owner when owner.Lane_addon_retained_binding.id <> d.id && owner.Lane_addon_retained_binding.source_path <> d.source_path -> None
        | Some owner ->
            let activity = match item.presence with
              | Retained -> (match item.phase with
                  | Detached -> Lane_addon_application.Stopped
                  | Detaching -> Stopping
                  | Failed detail -> Worker_failed detail
                  | Attached | Observing -> Starting)
              | Live -> (match Hashtbl.find_opt m.Lane_addon_instance.entries item.instance_id with
                  | None -> Lane_addon_application.Stopping
                  | Some e -> match Lane_addon_instance.phase_of e with
                      | Failed detail -> Worker_failed detail
                      | Detached when not e.Lane_addon_instance.running && not e.Lane_addon_instance.cleanup_running -> Stopped
                      | Detached | Detaching -> Stopping
                      | Attached | Observing when e.Lane_addon_instance.stopping -> Stopping
                      | Attached | Observing ->
                          if e.Lane_addon_instance.running && e.Lane_addon_instance.started then Running else Starting) in
            Some {Lane_addon_application.instance_id=item.instance_id;
              matches_desired=owner.Lane_addon_retained_binding.id=d.id && owner.Lane_addon_retained_binding.source_path=d.source_path && owner.Lane_addon_retained_binding.revision=d.revision;
              activity}) in
      let issues = reading.Lane_addon_instance.issues |> List.filter_map (fun (issue : Lane_addon_config.issue) ->
        match issue.kind with
        | Container_sweep_notice -> None
        | Invalid_declaration | Duplicate_id | Unreadable | Reconciliation_notice ->
            if issue.source_path = reading.directory || issue.source_path = d.source_path || issue.id = Some d.id
            then Some issue.message else None) in
      (* A record that names another declaration says nothing about
         this one. A record whose owner cannot be read could be any
         declaration's worker, so it leaves every reading incomplete.
         A detached record that names this one holds no worker; it is
         listed for the operator and leaves the reading complete. *)
      let concerns = List.filter (fun (issue : inventory_issue) ->
        Lane_addon_retained_binding.owner_concerns ~id:d.id ~source_path:d.source_path issue.issue_owner
        && not issue.issue_terminal) inventory.issues in
      let unattributed = List.exists (fun (issue : inventory_issue) ->
        match issue.issue_owner with
        | Lane_addon_retained_binding.Owner_unreadable -> true
        | Lane_addon_retained_binding.Owned_by _ | Lane_addon_retained_binding.Unowned -> false) inventory.issues in
      Lane_addon_application.observe ~enabled:d.enabled
        ~complete:(reading.Lane_addon_instance.snapshot.complete && not unattributed)
        ~issues:(issues @ List.map inventory_issue_message concerns) ~workers
let storage_installations ~config = Eio_context.run_on_owner_domain (fun () ->
  match Hashtbl.find_opt Lane_addon_instance.managers (Lane_addon_instance.store_directory config) with
  | None -> []
  | Some m -> Lane_addon_instance.entries m |> List.filter_map Lane_addon_instance.storage_identity |> List.sort_uniq Stdlib.compare)

let persisted_binding m id =
  let* reading = Lane_addon_operation.runtime_result (read_retained_binding m ~instance_id:id) in
  match List.find_opt (fun (binding : Lane_addon_retained_binding.retained_binding) ->
    String.equal id binding.Lane_addon_retained_binding.instance_id) reading.Lane_addon_retained_binding.readable with
  | Some binding -> Ok binding
  | None ->
      (match List.find_opt (fun fault -> fault.Lane_addon_retained_binding.fault_instance = Some id) reading.Lane_addon_retained_binding.faults with
       | Some fault -> Error (Lane_addon_operation.Runtime_failed (Lane_addon_retained_binding.retained_fault_message fault.Lane_addon_retained_binding.fault_reason))
       | None -> Error (Lane_addon_operation.Request_rejected "Lane instance is unavailable to this caller"))
