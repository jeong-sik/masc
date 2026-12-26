open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

(* Minimal rack-wiring projection of [declaration.binding] for non-operator
   Read_auth callers the listing already admitted. Retains only
   source/record identifiers and target installation/port links ([sources],
   optional [records]) and omits unattached binding parameters
   ([Snapshot_file.path], browser tab/request selectors, record grant scopes,
   and package-specific [binding] keys). Declaration [source_path], [package],
   and live/retained worker records keep their existing read surface. *)
let declaration_binding_projection binding =
  let source_json = function
    | Lane_addon_sources.Snapshot_file { id; _ } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Snapshot_file_kind)]
    | Lane_addon_sources.Msx_capture { id } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Msx_capture_kind)]
    | Lane_addon_sources.Dos_capture { id } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Dos_capture_kind)]
    | Lane_addon_sources.Lane_output { id; installation_id; output_id } ->
        `Assoc (["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Lane_output_kind);
          "installation_id", `String installation_id]
          @ (match output_id with None -> [] | Some out -> ["output_id", `String out]))
    | Lane_addon_sources.Browser_document { id; installation_id; _ } ->
        `Assoc ["source_id", `String id;
          "kind", `String (Lane_addon_sources.kind_to_string Lane_addon_sources.Browser_document_kind);
          "installation_id", `String installation_id] in
  let record_json grant =
    let kind = match grant with
      | Lane_addon_records.Board _ -> "board"
      | Lane_addon_records.Repository _ -> "repository"
      | Lane_addon_records.Wiki _ -> "wiki"
      | Lane_addon_records.Github_pulls _ -> "github_pulls" in
    `Assoc ["source_id", `String (Lane_addon_records.source_id grant); "kind", `String kind] in
  match Lane_addon_sources.parse binding, Lane_addon_records.grants_of_binding binding with
  | Ok sources, Ok grants ->
      let records_field = match grants with
        | [] -> []
        | _ :: _ -> ["records", `List (List.map record_json grants)] in
      `Assoc (("sources", `List (List.map source_json sources)) :: records_field)
  | Error _, (Ok _ | Error _) | Ok _, Error _ -> `Null

(* [Brief] leaves out what one instance's own read holds: its package and its
   binding. Why a declaration does not run stays in either form. *)
type configuration_detail = Whole | Brief
let configuration_json ?(detail = Whole) m ~(reader : Lane_addon_visibility.reader) =
  let reads = Lane_addon_visibility.reads reader in
  match m.Lane_addon_instance.configuration_status with
  | None -> `Null
  | Some reading ->
      let operator = match reader.access with
        | Lane_addon_sources.Operator_configuration -> true
        | Keeper _ | Unauthenticated -> false in
      (* The operator reads every declaration, one whose visibility could not
         be worked out included. *)
      let visible id = operator
        || Option.exists reads (List.assoc_opt id m.Lane_addon_instance.configuration_visibility) in
      (* This read observes durable cleanup and current live owners. It never
         reconciles or nudges a retry. Read after the filesystem offload so that
         live state is captured back on its owner domain. *)
      let inventory = if operator then Some (Lane_addon_inventory.inventory_at_root ~root:(Lane_addon_store.root m.Lane_addon_instance.store)) else None in
      let nullable = function None -> `Null | Some value -> `String value in
      let entries = Lane_addon_instance.entries m in
      let declaration (d : Lane_addon_config.declaration) =
        let live = entries |> List.filter (fun e -> match e.Lane_addon_instance.configuration with
          | Some owner -> owner.Lane_addon_retained_binding.id = d.id && reads e.Lane_addon_instance.visibility | None -> false) in
        let active = match live with [e] -> Some e | [] | _ :: _ -> None in
        let application = Lane_addon_inventory.configuration_application m ~reader ~reading ~inventory d in
        let visibility = match List.assoc_opt d.id m.Lane_addon_instance.configuration_visibility with
          | Some vis when reads vis -> Lane_addon_visibility.visibility_to_json vis
          | Some _ | None -> `Null in
        let binding = match reader.access with
          | Lane_addon_sources.Operator_configuration -> d.binding
          | Lane_addon_sources.Keeper _ | Lane_addon_sources.Unauthenticated ->
              declaration_binding_projection d.binding in
        let webhook_outputs = Lane_webhook_config.inbound_output_ids d.webhooks in
        let webhook_actions = Lane_webhook_config.outbound_action_ids d.webhooks in
        `Assoc (["id", `String d.id; "source_path", `String d.source_path; "enabled", `Bool d.enabled;
          "title", `String d.package.title; "run_id", `String d.run_id;
          "source_revision", `String (Agent_core_sha256.to_hex d.source_revision);
          "desired_revision", `String d.revision;
          "applied_revision", nullable (Option.bind active (fun e -> Option.map (fun owner -> owner.Lane_addon_retained_binding.revision) e.Lane_addon_instance.configuration));
          "instance_id", nullable (Option.map (fun (e : Lane_addon_instance.entry) -> e.Lane_addon_instance.instance_id) active);
          "visibility", visibility;
          "application", Lane_addon_application.to_json application]
          @ (match detail with
             | Whole -> ["package", package_to_json d.package; "binding", binding]
             | Brief -> [])
          @ (if webhook_outputs = [] then [] else ["webhook_outputs", `List (List.map (fun s -> `String s) webhook_outputs)])
          @ (if webhook_actions = [] then [] else ["webhook_actions", `List (List.map (fun s -> `String s) webhook_actions)])
          @ (match d.package.ui_category with None -> []
             | Some category -> ["ui_category", Lane_addon_category.to_json category])) in
      (* Unreadable retained records are read at this call, not at the last
         reconciliation, and are listed for the operator beside the
         reconciliation's own issues. *)
      let unreadable = match inventory with
        | None -> []
        | Some inventory -> List.map (fun (issue : Lane_addon_inventory.inventory_issue) ->
            let source_path, id = match issue.Lane_addon_inventory.issue_owner with
              | Lane_addon_retained_binding.Owned_by owner -> owner.Lane_addon_retained_binding.source_path, `String owner.Lane_addon_retained_binding.id
              | Lane_addon_retained_binding.Unowned | Lane_addon_retained_binding.Owner_unreadable -> issue.Lane_addon_inventory.issue_path, `Null in
            `Assoc ["source_path", `String source_path; "id", id;
              "message", `String (Lane_addon_inventory.inventory_issue_message issue)]) inventory.Lane_addon_inventory.issues in
      let superseded = match operator, reading.Lane_addon_instance.superseded with
        | true, Some (count : Lane_addon_superseded.count) ->
            ["superseded", `Assoc ["eligible", `Int (List.length count.eligible);
              "protected", `Int count.protected; "diverging_bindings", `Int count.diverging_bindings;
              "diverging_groups", `Int count.diverging_groups]]
        | true, None | false, (None | Some _) -> [] in
      `Assoc (["directory", `String reading.Lane_addon_instance.directory; "complete", `Bool reading.Lane_addon_instance.snapshot.complete;
        "issues", `List (reading.Lane_addon_instance.issues |> List.filter (fun (issue : Lane_addon_config.issue) ->
          operator || Option.exists visible issue.id) |> List.map (fun (issue : Lane_addon_config.issue) ->
            `Assoc ["source_path", `String issue.source_path; "id", nullable issue.id; "message", `String issue.message])
          |> fun listed -> listed @ unreadable);
        "declarations", `List (reading.Lane_addon_instance.snapshot.declarations |> List.filter (fun (d : Lane_addon_config.declaration) -> visible d.id)
          |> List.map declaration)] @ superseded)
(* Inspecting a page is a read of the installation, not a call to a tool
   exported under a Keeper's name. Check its actual running owner, too. *)
let current_output ~config ~reader (d : Lane_addon_config.declaration) =
  Eio_context.run_on_owner_domain (fun () ->
    let root = Lane_addon_instance.store_directory config in
    match Hashtbl.find_opt Lane_addon_instance.managers root with
    | None -> None
    | Some manager ->
        let matches (e : Lane_addon_instance.entry) =
          match e.configuration, Lane_addon_instance.readiness e with
          | None, _ | Some _, (Unready _ | Gone) -> false
          | Some owner, Ready _ ->
              String.equal owner.id d.id && String.equal owner.revision d.revision
              && String.equal e.run_id d.run_id in
        match List.filter matches (Lane_addon_instance.entries manager) with
        | [e] when d.enabled && not e.observation_failed && Lane_addon_visibility.reads reader e.visibility ->
            Some (e.instance_id, e.output)
        | [] | [_] | _ :: _ :: _ -> None)

(* Nearly every retained binding is a detached instance, so a reader that
   shows only what runs asks for [Live_only] and none of them is opened. The
   directory is listed either way: one that cannot be fails every reader. *)
type shown = Every_instance | Live_only | One_instance of string
(* The answer, and the installations it shows. *)
let snapshot m ~(reader : Lane_addon_visibility.reader) shown =
  let reads = Lane_addon_visibility.reads reader in
  let* reading = match shown with
    | Every_instance -> Lane_addon_inventory.read_retained_bindings m
    | One_instance instance_id -> Lane_addon_inventory.read_retained_binding m ~instance_id
    | Live_only ->
        Lane_addon_instance.offload (fun () -> Lane_addon_store.list_bindings m.Lane_addon_instance.store)
        |> Result.map (fun () -> { Lane_addon_retained_binding.readable = []; faults = [] }) in
  let held = Lane_addon_inventory.held m in
  let wanted id = match shown with
    | Every_instance | Live_only -> true
    | One_instance instance_id -> String.equal id instance_id in
  let live = Lane_addon_instance.entries m |> List.filter (fun e ->
    reads e.Lane_addon_instance.visibility && wanted e.Lane_addon_instance.instance_id) in
  let retained (binding : Lane_addon_retained_binding.retained_binding) =
    let fields = binding.Lane_addon_retained_binding.binding_fields in
    let state = match Lane_addon_retained_binding.lifecycle_of_fields fields with
      | Ok (Lifecycle.Detached release) -> Lifecycle.Detached release
      | Ok (Lifecycle.Failed failed) -> Lifecycle.Failed failed
      | Ok (Lifecycle.Detaching previous) when Lane_addon_inventory.String_set.mem
          binding.Lane_addon_retained_binding.instance_id held.recovering -> Lifecycle.Detaching previous
      | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _) | Error _ ->
          Lifecycle.Failed (Lifecycle.failed Lifecycle.Previous_process) in
    `Assoc (("runtime_presence", `String "retained")
      :: ("phase", phase_to_json (Lifecycle.project state))
      :: ("lifecycle", Lifecycle.state_to_json state)
      :: ("configuration", Option.fold ~none:`Null ~some:Lane_addon_retained_binding.configuration_owner_json binding.Lane_addon_retained_binding.binding_owner)
      :: (fields |> List.remove_assoc "runtime_presence"
          |> List.remove_assoc "phase" |> List.remove_assoc "lifecycle"
          |> List.remove_assoc "configuration")) in
  let installation (binding : Lane_addon_retained_binding.retained_binding) =
    Lane_addon_instance.name_installation ~instance_id:binding.Lane_addon_retained_binding.instance_id
      binding.Lane_addon_retained_binding.binding_owner in
  let output = { rows = List.concat_map (fun (e : Lane_addon_instance.entry) -> e.Lane_addon_instance.output.rows) live;
    coverage = List.concat_map (fun e -> Lane_addon_instance_inputs.status_coverage e :: e.Lane_addon_instance.output.coverage) live } in
  (* [stopping] is not in the phase: a worker that failed and is being retired
     keeps [failed] until its cleanup ends, and Restart refuses it. *)
  let live_json (entry : Lane_addon_instance.entry) = `Assoc (("runtime_presence", `String "live")
      :: ("host_requests", Lane_addon_host_cycle.host_status_json entry.Lane_addon_instance.host_status)
      :: ("stopping", `Bool entry.Lane_addon_instance.stopping)
      :: Lane_addon_instance.restart_request_field entry :: Lane_addon_instance.entry_fields entry) in
  let live_instances = List.map live_json live in
  let live_installations = List.map Lane_addon_instance.installation_name live in
  let output = output_fields output in
  (* The live side is taken above, at the moment of [held]. A store keeps
     hundreds of records, so theirs is built on another thread. *)
  let past_instances, past_installations = Lane_addon_instance.offload (fun () ->
    let past = List.filter (fun (binding : Lane_addon_retained_binding.retained_binding) ->
      wanted binding.instance_id
      && reads binding.read_visibility)
      (Lane_addon_inventory.without_live ~held reading).readable in
    List.map retained past, List.map installation past) in
  let* () = match shown, live_instances, past_instances with
    | One_instance instance_id, [], [] ->
        (* An operator asking for one instance is told its record is unreadable;
           any other caller learns nothing about an unreadable record. *)
        (match reader.access, List.find_opt (fun fault -> fault.Lane_addon_retained_binding.fault_instance = Some instance_id) reading.Lane_addon_retained_binding.faults with
         | Lane_addon_sources.Operator_configuration, Some fault -> Error (Lane_addon_retained_binding.retained_fault_message fault.Lane_addon_retained_binding.fault_reason)
         | Lane_addon_sources.Operator_configuration, None
         | Keeper _, _ | Unauthenticated, _ -> Error "Lane instance is unavailable to this caller")
    | (Every_instance | Live_only | One_instance _), _, _ -> Ok () in
  Ok (`Assoc (("configuration", configuration_json m ~reader)
    :: ("instances", `List (live_instances @ past_instances)) :: output),
    live_installations @ past_installations)
(* On 2026-12-22 one workspace kept 621 instances and 14 of them were attached:
   the whole snapshot was 3 MB, and a reader saw the head of it. The answer, and
   the installations whose text it holds: of a worker it tells only a failure. *)
let live_listing m ~reader =
  (* First: it yields while it reads the declarations, and the instances below
     have to be the ones it names. *)
  let configuration = configuration_json ~detail:Brief m ~reader in
  let readable = Lane_addon_instance.entries m |> List.filter (fun (e : Lane_addon_instance.entry) -> Lane_addon_visibility.reads reader e.Lane_addon_instance.visibility) in
  let instance (e : Lane_addon_instance.entry) =
    `Assoc ["instance_id", `String e.Lane_addon_instance.instance_id;
      "declaration_id", Option.fold ~none:`Null ~some:(fun owner -> `String owner.Lane_addon_retained_binding.id) e.Lane_addon_instance.configuration;
      "title", `String e.Lane_addon_instance.package.title; "run_id", `String e.Lane_addon_instance.run_id;
      "phase", phase_to_json (Lifecycle.project e.Lane_addon_instance.state); "stopping", `Bool e.Lane_addon_instance.stopping;
      "rows_count", `Int (List.length e.Lane_addon_instance.output.rows);
      "takes_actions", `Bool (Option.is_some e.Lane_addon_instance.package.action_tool)] in
  `Assoc ["instances", `List (List.map instance readable); "configuration", configuration],
  List.map Lane_addon_instance.installation_name (List.filter Lane_addon_instance_inputs.tells_a_failure readable)
(* An unreadable record has no recorded reader, so it cannot be shown to
   anyone but the operator. Every caller still learns that the reading is
   incomplete. *)
let unreadable_coverage ~access faults =
  match access, faults with
  | (Lane_addon_sources.Operator_configuration | Keeper _ | Unauthenticated), [] -> []
  | Lane_addon_sources.Operator_configuration, _ :: _ ->
      List.map (fun fault ->
        let source_id = Option.value ~default:"unnamed-retained-binding" fault.Lane_addon_retained_binding.fault_instance in
        { source_id; incarnation = source_id; cursor = None; complete = false;
          detail = Some (Lane_addon_retained_binding.retained_fault_message fault.Lane_addon_retained_binding.fault_reason) }) faults
  | (Keeper _ | Unauthenticated), _ :: _ ->
      [{ source_id = "unreadable-retained-bindings"; incarnation = "unreadable-retained-bindings";
         cursor = None; complete = false;
         detail = Some (Printf.sprintf "%d retained bindings cannot be read" (List.length faults)) }]
(* The answer, and the installations it shows. *)
let slice m ~(reader : Lane_addon_visibility.reader) args =
  let reads = Lane_addon_visibility.reads reader in
  let optional_text key = match List.assoc_opt key args with
    | None -> Ok None | Some _ -> Result.map Option.some (Lane_addon_json.text args key) in
  let optional_time key = match List.assoc_opt key args with
    | None -> Ok None | Some (`Int n) -> Ok (Some (float_of_int n))
    | Some (`Float t) when Float.is_finite t -> Ok (Some t)
    | _ -> Error (key ^ " requires a finite epoch timestamp") in
  let* run_id = Lane_addon_operation.request_result (optional_text "run_id") in let* lane_id = Lane_addon_operation.request_result (optional_text "lane_id") in
  let* since = Lane_addon_operation.request_result (optional_time "since") in let* until = Lane_addon_operation.request_result (optional_time "until") in
  let* () = match since, until with Some a, Some b when a > b -> Error (Lane_addon_operation.Request_rejected "since exceeds until") | _ -> Ok () in
  let* instance_id = Lane_addon_operation.request_result (optional_text "instance_id") in
  (* A row's lane is named by its instance and the package's own name for it
     ([e.instance_id ^ "/" ^ row.lane_id]), so one lane is in one record. The
     package's name alone matched no row, and finding that out read every
     record: 16 such calls took 3,105 seconds in the week to 2026-12-22. *)
  let* lane_instance = match lane_id with
    | None -> Ok None
    | Some lane ->
        (match String.index_opt lane '/' with
         | Some slash -> Ok (Some (String.sub lane 0 slash))
         | None -> Error (Lane_addon_operation.Request_rejected
             "lane_id is \"<instance_id>/<lane>\", as a row carries it. For every lane of one instance pass instance_id; masc_lane_inspect lists the running instances.")) in
  let* named = match instance_id, lane_instance with
    | Some instance, Some of_lane when not (String.equal instance of_lane) ->
        Error (Lane_addon_operation.Request_rejected "lane_id belongs to another instance than instance_id")
    | Some instance, (Some _ | None) | None, Some instance -> Ok (Some instance)
    | None, None -> Ok None in
  let* reading = Lane_addon_operation.runtime_result (match named with
    | None -> Lane_addon_inventory.read_retained_bindings m
    | Some instance_id -> Lane_addon_inventory.read_retained_binding m ~instance_id) in
  (* The reading of one instance can still carry the fault of another whose
     cleanup is being recovered. A fault that names no instance is the opened
     file's own: it is not JSON, so nothing in it could be read. *)
  let faults = match named with
    | None -> reading.Lane_addon_retained_binding.faults
    | Some instance -> List.filter (fun fault ->
        Option.fold ~none:true ~some:(String.equal instance) fault.Lane_addon_retained_binding.fault_instance) reading.Lane_addon_retained_binding.faults in
  let* selected = match named with
    | None -> Ok reading.Lane_addon_retained_binding.readable
    | Some instance ->
        (match List.filter (fun (binding : Lane_addon_retained_binding.retained_binding) ->
           reads binding.Lane_addon_retained_binding.read_visibility
           && String.equal instance binding.Lane_addon_retained_binding.instance_id) reading.Lane_addon_retained_binding.readable with
         | _ :: _ as selected -> Ok selected
         | [] ->
             (* As in [snapshot]: only the operator is told that the record is
                there and unreadable. *)
             (match reader.access, faults with
              | Lane_addon_sources.Operator_configuration, fault :: _ ->
                  Error (Lane_addon_operation.Runtime_failed (Lane_addon_retained_binding.retained_fault_message fault.Lane_addon_retained_binding.fault_reason))
              | Lane_addon_sources.Operator_configuration, []
              | (Keeper _ | Unauthenticated), _ ->
                  (* A package names its own lanes, and such a name can hold a
                     slash ("outputs/producer/count"), so what stood before the
                     slash may be no instance at all. *)
                  Error (Lane_addon_operation.Request_rejected (match lane_instance with
                    | None -> "Lane instance is unavailable to this caller"
                    | Some _ -> "the part of lane_id before its first slash names no instance this caller can read; lane_id is \"<instance_id>/<lane>\", as a row carries it")))) in
  let rec read acc statuses installations = function
    | [] -> Ok (List.rev acc, List.rev statuses, List.sort_uniq String.compare installations)
    | (binding : Lane_addon_retained_binding.retained_binding) :: rest ->
        let id = binding.Lane_addon_retained_binding.instance_id in
        let expected_seq = binding.Lane_addon_retained_binding.committed in
        if not (reads binding.Lane_addon_retained_binding.read_visibility)
          || Option.fold ~none:false ~some:(fun selected -> selected <> binding.Lane_addon_retained_binding.run_id) run_id
        then read acc statuses installations rest
        else
          let answer = Lane_addon_instance.offload (fun () -> Lane_addon_store.query_observations m.Lane_addon_instance.store
            ~instance_id:id ~expected_seq ~max_bytes:binding.Lane_addon_retained_binding.max_reply_bytes ~since ~until ~lane_id) in
          (* An instance that cannot answer says so where its receipt would
             stand and leaves the others' evidence in the answer. A call that
             names it is refused with the reason. *)
          let* output = match answer, named with
            | Ok output, (Some _ | None) -> Ok output
            | Error detail, Some _ -> Error detail
            | Error detail, None -> Ok { rows = []; coverage = [{ source_id = "retained:" ^ id; incarnation = id;
                cursor = None; complete = false; detail = Some detail }] } in
          let live = Hashtbl.find_opt m.Lane_addon_instance.entries id in
          let status = match live with
            | Some e -> Lane_addon_instance_inputs.status_coverage e
            | None ->
                let detached = Lane_addon_retained_binding.record_is_detached binding.Lane_addon_retained_binding.binding_fields in
                { source_id = id; incarnation = id; cursor = Some (string_of_int expected_seq);
                  complete = detached && expected_seq > 0;
                  detail = Some (if detached then "detached; retained range only"
                    else "previous process; current observation and cleanup state are unknown") } in
          (* The query closes the coverage with its own receipt, so one entry
             and no row is a record that shows nothing of its installation,
             unless the status tells its failure. *)
          let shown = Option.fold ~none:false ~some:Lane_addon_instance_inputs.tells_a_failure live
            || (match output.rows, output.coverage with
                | [], ([] | [_]) -> false
                | _ :: _, _ | [], _ :: _ :: _ -> true) in
          let installations = if shown
            then Lane_addon_instance.name_installation ~instance_id:id binding.Lane_addon_retained_binding.binding_owner :: installations
            else installations in
          read (output :: acc) (status :: statuses) installations rest in
  let* outputs, statuses, installations = Lane_addon_operation.runtime_result (read [] [] [] selected) in
  (* Each instance response is bounded by its own declared resource envelope.
     File parsing and filtering happened outside the owner domain. *)
  let rows = List.concat_map (fun output -> output.rows) outputs in
  let coverage = List.concat_map (fun output -> output.coverage) outputs @ statuses
    @ unreadable_coverage ~access:reader.access faults in
  let complete = outputs <> [] && List.for_all (fun (c : coverage) -> c.complete) coverage in
  Ok (`Assoc (("complete", `Bool complete) :: output_fields { rows; coverage }), installations)

type retained_image_error =
  | Image_instance_unavailable
  | Image_observation_uncommitted of { committed : int }
  | Image_not_in_observation
  | Image_missing
  | Image_too_large
  | Image_unreadable of string
(* One retained picture for a caller that can read its instance. The reader is
   judged by the visibility [slice] judges and, where accounts share a server,
   by the caller's own account as well, so this opens nothing a slice hides. *)
let read_retained_image ~keeper_caller ~config ~access ~instance_id ~seq ~max_bytes
    (reference : evidence) = Eio_context.run_on_owner_domain (fun () ->
  let unreadable result = Result.map_error (fun detail -> Image_unreadable detail) result in
  let m = Lane_addon_instance.manager config in
  let* reading = unreadable (Lane_addon_inventory.read_retained_binding m ~instance_id) in
  let readable (binding : Lane_addon_retained_binding.retained_binding) =
    let json = `Assoc binding.Lane_addon_retained_binding.binding_fields in
    Lane_addon_visibility.can_read access binding.Lane_addon_retained_binding.read_visibility
    && Result.is_ok (Lane_addon_retained_binding.authorize_retained_read ~keeper_caller ~bindings:[json] ~access json) in
  let named (binding : Lane_addon_retained_binding.retained_binding) =
    String.equal instance_id binding.Lane_addon_retained_binding.instance_id in
  let* binding = match List.filter named reading.Lane_addon_retained_binding.readable with
    | [binding] when readable binding -> Ok binding
    | [] | [_] | _ :: _ :: _ -> Error Image_instance_unavailable in
  let committed = binding.Lane_addon_retained_binding.committed in
  let* () = if seq > 0 && seq <= committed then Ok ()
    else Error (Image_observation_uncommitted { committed }) in
  (* The store's detail carries server paths: the log keeps it, and the caller
     reads what [Slice] answers for the same file. *)
  let* output = Lane_addon_instance.offload (fun () ->
    Lane_addon_store.read_observation ~instance_id ~seq
      ~max_bytes:binding.Lane_addon_retained_binding.max_reply_bytes m.Lane_addon_instance.store)
    |> Result.map_error (fun detail ->
      Log.Misc.warn "Lane retained picture read failed instance=%s seq=%d: %s" instance_id seq detail;
      Image_unreadable "a retained observation is unreadable") in
  (* A URI names its bytes by digest. The row is what ties them to this
     instance: a digest alone opens no picture of another one. *)
  let* () = if List.exists (fun (row : row) ->
      List.exists (fun (declared : evidence) -> String.equal declared.uri reference.uri) row.evidence)
      output.rows then Ok ()
    else Error Image_not_in_observation in
  Lane_addon_instance.offload (fun () -> Lane_addon_store.read_blob_bounded
    ~budget:(Lane_addon_store.read_budget ~max_bytes) m.Lane_addon_instance.store reference)
  |> Result.map_error (function
    | Lane_addon_store.Read_missing _ -> Image_missing
    | Lane_addon_store.Read_limit_exceeded -> Image_too_large
    | Lane_addon_store.Read_failed detail -> Image_unreadable detail))
