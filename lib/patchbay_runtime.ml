module StringMap = Map.Make (String)

(* Durable per-file locking uses File_lock_eio.with_durable_lock_observed
   (Cross_context_mutex + non-blocking flock with unbounded cooperative retry),
   so neither Eio fibers nor non-Eio callers ever hold a Stdlib.Mutex across
   yielding I/O. External effects (schedule creation, lane-addon RPC, SSE) and
   workspace preloads (goals, approvals, tasks) always run outside the lock. *)
let installed : bool Atomic.t = Atomic.make false
let active_config : Workspace.config option Atomic.t = Atomic.make None
let event_seq : int Atomic.t = Atomic.make 0

let hex_of_bytes (b : bytes) : string =
  let len = Bytes.length b in
  let buf = Buffer.create (len * 2) in
  for i = 0 to len - 1 do
    Buffer.add_string buf (Printf.sprintf "%02x" (Char.code (Bytes.get b i)))
  done;
  Buffer.contents buf

let fallback_boot_nonce () : string =
  let rng = Random.State.make_self_init () in
  let seed =
    Printf.sprintf "%d:%.9f:%d:%d" (Unix.getpid ()) (Unix.gettimeofday ())
      (Random.State.bits rng) (Random.State.bits rng)
  in
  String.sub (Agent_core_sha256.(digest_string seed |> to_hex)) 0 16

let fresh_boot_nonce () : string =
  match open_in_bin "/dev/urandom" with
  | ic -> (
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          let b = Bytes.create 8 in
          try
            really_input ic b 0 8;
            hex_of_bytes b
          with End_of_file | Sys_error _ -> fallback_boot_nonce ()))
  | exception Sys_error _ -> fallback_boot_nonce ()

let boot_nonce : string = fresh_boot_nonce ()

let next_event_id ~prefix =
  let n = Atomic.fetch_and_add event_seq 1 + 1 in
  Printf.sprintf "pb-%s-%s-%d" boot_nonce prefix n

let config_root_of (config : Workspace.config) =
  (Config_dir_resolver.resolve_for_base_path ~base_path:config.base_path)
    .config_root
    .path

let patches_known_absent ~config_root =
  match Unix.stat (Patchbay_toml.patches_dir ~config_root) with
  | _ -> false
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | exception Unix.Unix_error _ -> false

let state_file_path ~config_root =
  Filename.concat config_root "patchbay-state.json"

let goal_producer_file_path ~config_root =
  Filename.concat config_root "patchbay-goal-producer.json"

let carry_dir_path ~config_root =
  Filename.concat config_root "patchbay-carry"

let carry_file_path ~config_root ~keeper_name =
  match Keeper_id.Keeper_name.of_string keeper_name with
  | Error reason ->
      Error (Printf.sprintf "invalid keeper_name %S: %s" keeper_name reason)
  | Ok valid ->
      let fname = Keeper_id.Keeper_name.to_string valid ^ ".json" in
      Ok (Filename.concat (carry_dir_path ~config_root) fname)

(* ------------------------------------------------------------------------- *)
(* Exhaustive Yojson.Safe.t helpers (never open Yojson.Safe.Util)            *)
(* ------------------------------------------------------------------------- *)

let json_assoc_opt = function
  | `Assoc fields -> Some fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let json_string_opt = function
  | `String s -> Some s
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      None

let json_list_opt = function
  | `List items -> Some items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      None

(* ------------------------------------------------------------------------- *)
(* Formatting helpers                                                        *)
(* ------------------------------------------------------------------------- *)

let payload_ref_to_yojson (ref_ : Patchbay_first_class.payload_ref) : Yojson.Safe.t =
  `Assoc
    [ ("kind", `String (Patchbay_first_class.payload_ref_kind_to_string ref_.kind))
    ; ("id", `String ref_.id)
    ; ("revision_digest", `String ref_.revision_digest)
    ]

(* ------------------------------------------------------------------------- *)
(* Atomic file I/O                                                           *)
(* ------------------------------------------------------------------------- *)

let is_enoent_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) -> code = Unix.ENOENT
  | (_ : Unix.stats) -> false

type file_read =
  | Absent
  | Present of string
  | Read_failed of string

let read_regular_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then Absent
      else
        Read_failed
          (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | st ->
      if st.Unix.st_kind <> Unix.S_REG then
        Read_failed (Printf.sprintf "%s is not a regular file" path)
      else (
        match Fs_compat.load_file path with
        | content -> Present content
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then Absent
            else
              Read_failed
                (Printf.sprintf "read %s: %s" path (Unix.error_message code))
        | exception Sys_error msg ->
            if is_enoent_path path then Absent else Read_failed msg)

let ensure_dir dir =
  match Fs_compat.mkdir_p dir with
  | () -> Ok ()
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "mkdir %s: %s" dir (Unix.error_message code))
  | exception Sys_error msg -> Error msg

let with_durable_path_lock ~dir ~path (f : unit -> ('a, string) result) :
    ('a, string) result =
  match ensure_dir dir with
  | Error _ as err -> err
  | Ok () -> (
      let lock_path = File_lock_eio.lock_file_path path in
      match File_lock_eio.with_durable_lock_observed ~lock_path f with
      | File_lock_eio.Lock_not_acquired err ->
          Error (File_lock_eio.durable_lock_error_to_string err)
      | File_lock_eio.Body_completed { value; release_error } ->
          (match release_error with
          | None -> ()
          | Some err ->
              Log.Keeper.warn
                "patchbay_runtime: lock release warning lock=%s: %s" lock_path
                (File_lock_eio.durable_lock_error_to_string err));
          value)

let sha256_hex_parts = Patchbay_revision.sha256_hex_parts
let task_transition_revision_digest = Patchbay_revision.task_transition_revision_digest

type emit_refusal =
  | Routing_inputs_unavailable
  | Task_input_unavailable
  | Webhook_input_unavailable
  | Terminal_routes_unavailable
  | Addon_output_unavailable
  | Keeper_recipient_unavailable
  | State_lock_failed
  | State_unreadable
  | State_malformed
  | State_unsaved
[@@deriving enumerate, eq]

type emit_error = { refusal : emit_refusal; detail : string }

let emit_refusal_to_string = function
  | Routing_inputs_unavailable -> "routing_inputs_unavailable"
  | Task_input_unavailable -> "task_input_unavailable"
  | Terminal_routes_unavailable -> "terminal_routes_unavailable"
  | Addon_output_unavailable -> "addon_output_unavailable"
  | Webhook_input_unavailable -> "webhook_input_unavailable"
  | Keeper_recipient_unavailable -> "keeper_recipient_unavailable"
  | State_lock_failed -> "state_lock_failed"
  | State_unreadable -> "state_unreadable"
  | State_malformed -> "state_malformed"
  | State_unsaved -> "state_unsaved"

let emit_refusal_of_string raw =
  List.find_opt
    (fun refusal -> String.equal (emit_refusal_to_string refusal) raw)
    all_of_emit_refusal

let emit_error_to_string { refusal; detail } =
  Printf.sprintf "%s: %s" (emit_refusal_to_string refusal) detail

let refused refusal detail = { refusal; detail }

let load_state_unlocked ~config_root :
    (Patchbay_engine.state, emit_error) result =
  let path = state_file_path ~config_root in
  match read_regular_file path with
  | Absent -> Ok Patchbay_engine.empty_state
  | Read_failed detail -> Error (refused State_unreadable detail)
  | Present content ->
      Result.map_error (refused State_malformed)
        (match
           Safe_ops.parse_json_safe ~context:"patchbay-state.json" content
         with
        | Error detail -> Error detail
        | Ok json -> Patchbay_engine.state_of_yojson json)

let save_state_unlocked ~config_root (state_json : Yojson.Safe.t) :
    (unit, emit_error) result =
  (* Yojson 3's pretty printer can emit non-standard float literals. The
     standard encoder fails before replacing a readable checkpoint, including
     for a deferred source that has no Keeper delivery yet. *)
  match Yojson.Safe.to_string ~suf:"\n" state_json with
  | exception Yojson.Json_error detail -> Error (refused State_malformed detail)
  | body ->
      let open Result.Syntax in
      let* () = ensure_dir config_root |> Result.map_error (refused State_unsaved) in
      Fs_compat.save_file_atomic_strict (state_file_path ~config_root) body
      |> Result.map_error (refused State_unsaved)

(* The state file's lock around [f]. Not having the lock is
   [State_lock_failed]; [f]'s own refusal comes back as it is. *)
let with_state_lock ~config_root (f : unit -> ('a, emit_error) result) :
    ('a, emit_error) result =
  match
    with_durable_path_lock ~dir:config_root
      ~path:(state_file_path ~config_root) (fun () -> Ok (f ()))
  with
  | Error detail -> Error (refused State_lock_failed detail)
  | Ok result -> result

(* ------------------------------------------------------------------------- *)
(* Live workspace snapshots for routing                                      *)
(* ------------------------------------------------------------------------- *)

let keeper_status ~base_path keeper_name : Patchbay_engine.member_status =
  match Keeper_registry.get ~base_path keeper_name with
  | None -> Patchbay_engine.Member_idle
  | Some (entry : Keeper_registry.registry_entry) -> (
      match
        (entry.current_turn_observation, Atomic.get entry.current_turn_switch)
      with
      | Some _, _ | _, Some _ -> Patchbay_engine.Member_busy
      | None, None ->
          if Atomic.get entry.waiting_for_inference then
            Patchbay_engine.Member_busy
          else Patchbay_engine.Member_idle)

let load_group_table ~config_root =
  let scan = Keeper_group_config.scan_dir ~config_root in
  let tbl = Hashtbl.create (max 4 (List.length scan.groups)) in
  let valid_ids =
    List.fold_left
      (fun acc (gid, res) ->
        Hashtbl.replace tbl gid res;
        match res with Ok _ -> gid :: acc | Error _ -> acc)
      [] scan.groups
    |> List.rev
  in
  (tbl, valid_ids)

(* Whether [keeper_name] stays a group member: the engine admits a Keeper by
   its owner and does not start one the log names no owner for, or whose
   owner is disabled. While the zone is uncertain the log decides nothing:
   the member stays, its wake is queued as before, and the engine refuses
   the turn it would start, where the refusal is seen. Leaving it out would
   drop a broadcast without a trace. *)
let engine_admits keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Authz_uncertain ->
      true
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper ->
      false

(* Whether [keeper_name] takes work out of a group inbox: only a Keeper the
   engine starts now. While the zone is uncertain the engine refuses the turn
   an item would wake, and the Keeper may turn out unowned once the zone can
   be trusted again, so the item stays in the inbox for a member that runs. *)
let admission_runs = function
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Active_person_keeper _ ->
      true
  | Runtime_account_access.Authz_uncertain
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper ->
      false

let engine_runs keeper_name =
  admission_runs (Runtime_account_access.engine_keeper_admission keeper_name)

(* A group holds the Keepers the engine runs. A definition it does not admit,
   such as one nobody owns, is no member: work a group cable hands out waits
   in the group inbox for a member that runs, a broadcast does not reach it,
   and a quorum does not count it. *)
let rosters_for_profile_snapshot ?groups ~admitted ~base_path ~config_root snap =
  let group_table, valid_ids = match groups with Some groups -> groups | None -> load_group_table ~config_root in
  let names =
    Keeper_types_profile.snapshot_configured_keeper_names snap
    |> List.filter admitted
  in
  let by_group, unreadable_members =
    List.fold_left
      (fun (acc, unreadable) keeper_name ->
        match
          Keeper_types_profile.snapshot_keeper_declaration snap keeper_name
        with
        | Error _ -> acc, keeper_name :: unreadable
        | Ok (decl : Keeper_types_profile.keeper_declaration) -> (
            match
              Keeper_group_config.resolve_membership ~groups:group_table
                ~raw_group:decl.declared_group
            with
            | Keeper_group_config.Member group ->
                let gid_str = Patchbay_first_class.slug_to_string group.id in
                let st = keeper_status ~base_path keeper_name in
                StringMap.update gid_str
                  (function
                    | None -> Some [ (keeper_name, st) ]
                    | Some prev -> Some ((keeper_name, st) :: prev))
                  acc, unreadable
            | Keeper_group_config.No_group
            | Keeper_group_config.Missing_group _
            | Keeper_group_config.Invalid_group_reference _
            | Keeper_group_config.Unreadable_group _ ->
                acc, unreadable))
      (StringMap.empty, []) names
  in
  List.map
    (fun gid ->
      let gid_str = Patchbay_first_class.slug_to_string gid in
      let members =
        Option.value ~default:[] (StringMap.find_opt gid_str by_group)
        |> List.sort (fun (a, _) (b, _) -> String.compare a b)
      in
      { Patchbay_engine.group_id = gid; members })
    valid_ids, unreadable_members

let load_roster_snapshot ~base_path ~config_root =
  rosters_for_profile_snapshot ~admitted:engine_admits ~base_path ~config_root
    (Keeper_types_profile.read_keeper_profile_snapshot ~base_path)

let load_rosters ~base_path ~config_root = fst (load_roster_snapshot ~base_path ~config_root)

(* A declaration that could not be read is not an empty routing graph. Invalid
   TOML, in contrast, has a definite rejected meaning and does not hold other
   patches. A missing patch may contain any source, so its I/O failure cannot
   be scoped more narrowly until it can be read. *)
let readable_patches ~config_root =
  try
  let scan = Patchbay_toml.scan_dir ~config_root in
  let unavailable = List.filter (fun (row : Patchbay_toml.refused_patch) ->
    match row.reason with
    | Refused_dir_error | Refused_io_error -> true
    | Refused_invalid_filename | Refused_invalid_toml | Refused_invalid_schema
    | Refused_invalid_graph | Refused_duplicate_id -> false) scan.refused_patches in
  match unavailable with
  | [] -> Ok (List.filter (fun (p : Patchbay_toml.patch_doc) -> p.enabled) scan.active_patches)
  | rows -> Error (refused Routing_inputs_unavailable
      (String.concat "; " (List.map (fun (r : Patchbay_toml.refused_patch) -> r.id_or_file ^ ": " ^ r.detail) rows)))
  with (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
    Error (refused Routing_inputs_unavailable (Printexc.to_string exn))

exception Routing_input_unavailable of string

let require_routing_input = function
  | Ok value -> value
  | Error detail -> raise (Routing_input_unavailable detail)

(* Preload once outside the engine lock. The engine's actual source, recipient
   and gate lookups demand completeness, so an unselected Switch branch cannot
   hold another route. No callback below performs I/O. *)
let preload_routing_rosters ~(config : Workspace.config) ~patches =
  match patches with
  | [] -> [], (fun ~group_id:_ _ -> ()), ignore
  | _ :: _ ->
  let config_root = config_root_of config in
  let admitted, registered_empty = match Runtime_account_access.keeper_access_environment () with
    | No_keeper_access -> (fun _ -> false), false
    | Test_operator_access -> (fun _ -> true), false
    | Multi_account_zone zone ->
        (match Authz_zone.read zone with
         | Error _ -> (fun _ -> true), false
         | Ok trusted ->
             let state = (trusted :> Authz_zone.snapshot).state in
             let registered_empty = match state.mode with
               | Authz_mode_state.Multi_account _ -> Authz_keeper_state.is_empty state.keepers
               | Not_bootstrapped | Off _ -> false in
             (fun keeper -> match Runtime_account_access.trusted_engine_keeper_admission trusted keeper with
                | Registered_operator_keeper | Active_person_keeper _ | Authz_uncertain -> true
                | Owner_disabled _ | Unregistered_keeper -> false), registered_empty) in
  let group_scan = try Keeper_group_config.scan_dir ~config_root with
    | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
        {Keeper_group_config.groups=[];invalid_files=[];dir_error=Some (Printexc.to_string exn)} in
  let groups = Hashtbl.create (List.length group_scan.groups) in
  List.iter (fun (gid,row) -> Hashtbl.add groups gid row) group_scan.groups;
  let valid_ids = List.filter_map (fun (gid,row) -> match row with
    | Ok _ -> Some gid | Error _ -> None) group_scan.groups in
  let snapshot = try
      match Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path:config.base_path with
      | Some snapshot -> Ok snapshot
      | None -> Error "Keeper membership directory is unavailable"
    with (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn -> Error (Printexc.to_string exn) in
  let group_exists gid =
    Option.iter (fun detail -> raise (Routing_input_unavailable detail)) group_scan.dir_error;
    match Hashtbl.find_opt groups gid with
    | Some (Ok _) -> true
    | Some (Error (Io_error detail)) -> raise (Routing_input_unavailable detail)
    | Some (Error (Invalid_toml _ | Invalid_schema _)) | None -> false in
  let declaration snapshot keeper =
    match Keeper_types_profile.snapshot_keeper_declaration snapshot keeper with
    | Ok declaration -> Some declaration
    | Error error ->
        match error.kind with
        | Read_error -> raise (Routing_input_unavailable error.detail)
        | Parse_error | Profile_error | Invalid_name | Declaration_not_found _ | Unknown_deny_tool _ -> None in
  let require_membership ~group_id envelope =
    ignore (Patchbay_signal.heard_at envelope ~groups_of_keeper:(fun keeper ->
      if admitted keeper then begin
        let snapshot = require_routing_input snapshot in
        match declaration snapshot keeper with
        | None -> ()
        | Some declaration ->
            (match Option.bind declaration.declared_group (fun raw -> Result.to_option (Patchbay_first_class.validate_slug raw)) with
             | Some gid when Patchbay_first_class.equal_slug gid group_id -> ignore (group_exists gid)
             | Some _ | None -> ())
      end;
      [])) in
  let require_roster gid =
    (* Auth bootstrap may legitimately publish runtime.toml before any Keeper
       declaration directory exists. The same trusted registration snapshot
       proves an empty admitted roster only before any Keeper is registered.
       A missing established fleet or an uncertain log remains unknown. *)
    if group_exists gid && not registered_empty then begin
      let snapshot = require_routing_input snapshot in
      Keeper_types_profile.snapshot_configured_keeper_names snapshot
      |> List.filter admitted
      |> List.iter (fun keeper -> ignore (declaration snapshot keeper))
    end in
  let rosters = match snapshot with
    | Error _ -> []
    | Ok snapshot -> fst (rosters_for_profile_snapshot ~groups:(groups,valid_ids)
        ~admitted ~base_path:config.base_path ~config_root snapshot) in
  rosters,require_membership,require_roster

type preload_needs = {
  needs_goals : bool;
  needs_approvals : bool;
  needs_tasks : bool;
  needs_rosters : bool;
}

let rec collect_gate_needs acc = function
  | Patchbay_signal.Gate_const _ -> acc
  | Patchbay_signal.Gate_group_has_idle _ -> { acc with needs_rosters = true }
  | Patchbay_signal.Gate_goal_phase_is _ -> { acc with needs_goals = true }
  | Patchbay_signal.Gate_approval_clear -> { acc with needs_approvals = true }
  | Patchbay_signal.Gate_all conds ->
      List.fold_left collect_gate_needs acc conds
  | Patchbay_signal.Gate_not inner -> collect_gate_needs acc inner

let collect_patch_needs acc (patch : Patchbay_toml.patch_doc) =
  let acc =
    List.fold_left
      (fun a (_, spec) ->
        match spec with
        | `Gate cond -> collect_gate_needs a cond
        | `Join _ | `Switch _ | `Fusion_seat _ -> a)
      acc patch.utilities
  in
  List.fold_left
    (fun a (cable : Patchbay_signal.cable) ->
      let a =
        match cable.gate with
        | None -> a
        | Some cond -> collect_gate_needs a cond
      in
      match cable.to_jack.port with
      | Patchbay_first_class.In_group_route_owner -> { a with needs_tasks = true }
      | Patchbay_first_class.In_keeper_inbox
      | Patchbay_first_class.In_group_dispatch_one
      | Patchbay_first_class.In_group_broadcast
      | Patchbay_first_class.In_group_quorum _
      | Patchbay_first_class.In_fusion_deliberate
      | Patchbay_first_class.In_addon_refresh
      | Patchbay_first_class.In_addon_act _
      | Patchbay_first_class.In_utility_slot _
      | Patchbay_first_class.In_utility_trigger ->
          a)
    acc patch.cables

let preload_needs_of_patches (patches : Patchbay_toml.patch_doc list) =
  List.fold_left collect_patch_needs
    { needs_goals = false; needs_approvals = false; needs_tasks = false; needs_rosters = true }
    patches

(* A clock can only reach its named Keeper. In particular an ungated tick
   never needs to scan all Keeper declarations or unrelated patches' inputs.
   Keep the full graph for cycle validation and the actual routing step. *)
let schedule_needs ~schedule_id ~keeper_name patches =
  let module FC = Patchbay_first_class in
  let collect needs (cable : Patchbay_signal.cable) =
    match cable.gate with
    | Some gate
      when FC.equal_module_addr cable.from_jack.owner (FC.Mod_schedule schedule_id)
        && FC.equal_module_addr cable.to_jack.target (FC.Mod_keeper keeper_name) ->
        collect_gate_needs needs gate
    | Some _ | None -> needs
  in
  List.fold_left (fun needs (patch:Patchbay_toml.patch_doc) ->
      List.fold_left collect needs patch.cables)
    { needs_goals = false; needs_approvals = false; needs_tasks = false; needs_rosters = false }
    patches

let preload_goals ~(config : Workspace.config) =
  Goal_store.list_goals_result config ()
  |> Result.map (List.fold_left (fun acc (g:Goal_store.goal) -> StringMap.add g.id g acc) StringMap.empty)
  |> Result.map_error Goal_store.unavailable_to_string

let preload_approvals_clear ~(config : Workspace.config) =
  match Keeper_approval_queue.list_pending_dashboard_json_for_workspace ~base_path:config.base_path with
  | Ok pending -> Ok (pending = [])
  | Error _ -> Error "approval queue is unavailable"

let preload_task_owners ~(config : Workspace.config) =
  Workspace_backlog.read_backlog_r config
  |> Result.map (fun (backlog : Masc_domain.backlog) -> List.fold_left
       (fun acc (task : Masc_domain.task) ->
         match Masc_domain.task_performer_of_status task.task_status with
         | Some performer -> StringMap.add task.id performer acc
         | None -> acc) StringMap.empty backlog.tasks)

let signal_goal_phase : Goal_phase.Kind.t -> Patchbay_signal.goal_phase =
  function
  | Goal_phase.Kind.Executing -> Patchbay_signal.Goal_executing
  | Goal_phase.Kind.Verifying -> Patchbay_signal.Goal_verifying
  | Goal_phase.Kind.Awaiting_confirmation ->
      Patchbay_signal.Goal_awaiting_confirmation
  | Goal_phase.Kind.Completed -> Patchbay_signal.Goal_completed
  | Goal_phase.Kind.Dropped -> Patchbay_signal.Goal_dropped
  | Goal_phase.Kind.Paused -> Patchbay_signal.Goal_paused
  | Goal_phase.Kind.Blocked -> Patchbay_signal.Goal_blocked

let make_eval_gate ~require_roster ~(rosters : Patchbay_engine.group_roster list)
    ~goals ~approvals_clear :
    Patchbay_signal.gate_condition -> bool =
  let group_has_idle gid =
    require_roster gid;
    match
      List.find_opt
        (fun (r : Patchbay_engine.group_roster) ->
          Patchbay_first_class.equal_slug r.group_id gid)
        rosters
    with
    | None -> false
    | Some r ->
        List.exists
          (fun (_, st) ->
            match st with
            | Patchbay_engine.Member_idle -> true
            | Patchbay_engine.Member_busy -> false)
          r.members
  in
  let rec eval = function
    | Patchbay_signal.Gate_const b -> b
    | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } -> (
        match StringMap.find_opt goal_id (require_routing_input goals) with
        | None -> false
        | Some (goal : Goal_store.goal) ->
            Patchbay_signal.equal_goal_phase phase
              (signal_goal_phase (Goal_phase.kind goal.phase)))
    | Patchbay_signal.Gate_group_has_idle gid -> group_has_idle gid
    | Patchbay_signal.Gate_approval_clear -> require_routing_input approvals_clear
    | Patchbay_signal.Gate_all conds -> List.for_all eval conds
    | Patchbay_signal.Gate_not inner -> not (eval inner)
  in
  eval

let make_owner_of_subject ~task_owners :
    subject_key:string -> string option =
  fun ~subject_key -> StringMap.find_opt subject_key (require_routing_input task_owners)

(* ------------------------------------------------------------------------- *)
(* Effect executors (run strictly outside the durable state lock)            *)
(* ------------------------------------------------------------------------- *)

(* The observers read [Query.patchbay] again. The frame names no cable and
   counts no effect: the reader takes both from its own read. A failed
   broadcast is counted and logged by [Workspace_dataset_event.announce]. *)
let broadcast_patchbay_updated ~effect_count:_ =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

let build_wake_payload_parts ~keeper_name ~(receipt : Patchbay_engine.wake_receipt) ~title ~message =
  let urgency = if receipt.steer then [ "urgency", `String "immediate" ] else [] in
  let base_payload =
    `Assoc
      [ ("kind", `String Schedule_supported_kinds.keeper_wake)
      ; ( "body"
        , `Assoc
            ([ ("keeper_name", `String keeper_name)
            ; ("title", `String title)
            ; ("message", `String message)
            ; ("patchbay", Patchbay_engine.wake_receipt_to_yojson receipt)
            ] @ urgency) )
      ]
  in
  match
    Schedule_payload_projection.set_keeper_wake_result_delivery
      ~payload:base_payload ~channel:None
  with
  | Error _ as err -> err
  | Ok payload -> (
      match
        Schedule_payload_projection.validate_request_payload_for_creation_detailed
          ~payload
      with
      | Ok () -> Ok payload
      | Error rej ->
          Error
            (Schedule_payload_projection.creation_rejection_message rej))

(* What a routed event tells a Keeper (stages RFC §7.7). A Keeper works on
   Tasks and Goals and does not need the patch that routed the event, so the
   text names the Work, what happened to it and who did it. It names no
   cable, jack, module address, event id or digest: the receipt keeps those.
   A Task or Goal change says what changed. Any other event says what
   happened and asks the Keeper to look for work. A wake's title and message
   and a carry line all come from here. *)
type keeper_note =
  | Work_changed of { work : string; change : string }
  | Event_seen of { what : string }
  | Scheduled_work of { occurrence_id : string; message : string }

let ref_id kind (refs : Patchbay_first_class.payload_ref list) =
  List.find_map
    (fun (r : Patchbay_first_class.payload_ref) ->
      if Patchbay_first_class.equal_payload_ref_kind r.kind kind then Some r.id
      else None)
    refs

(* The Work an event is about: the Task or Goal a ref names, else the
   event's subject as it is. *)
let named_task ~refs ~subject =
  match ref_id Patchbay_first_class.Task_ref refs with
  | Some id -> "Task " ^ id
  | None -> subject

let named_goal ~refs ~subject =
  match ref_id Patchbay_first_class.Goal_ref refs with
  | Some id -> "Goal " ^ id
  | None -> subject

let named_work ~refs ~subject =
  match
    ( ref_id Patchbay_first_class.Task_ref refs,
      ref_id Patchbay_first_class.Goal_ref refs )
  with
  | Some id, (Some _ | None) -> "Task " ^ id
  | None, Some id -> "Goal " ^ id
  | None, None -> subject

let task_transition_change = function
  | Patchbay_signal.Task_claimed -> "was claimed"
  | Patchbay_signal.Task_started -> "was started"
  | Patchbay_signal.Task_done -> "was marked done"
  | Patchbay_signal.Task_cancelled -> "was cancelled"
  | Patchbay_signal.Task_released -> "was released back to todo"

let verdict_change = function
  | Patchbay_signal.Verdict_approved -> "was approved in verification"
  | Patchbay_signal.Verdict_rejected -> "was rejected in verification"

let goal_phase_words = function
  | Patchbay_signal.Goal_executing -> "executing"
  | Patchbay_signal.Goal_verifying -> "verifying"
  | Patchbay_signal.Goal_awaiting_confirmation -> "awaiting confirmation"
  | Patchbay_signal.Goal_completed -> "completed"
  | Patchbay_signal.Goal_dropped -> "dropped"
  | Patchbay_signal.Goal_paused -> "paused"
  | Patchbay_signal.Goal_blocked -> "blocked"

let keeper_note ~webhook_event_ids ~event_id ~(fact : Patchbay_signal.trigger_fact) ~refs ~subject ~actor =
  let by = match actor with Some actor -> " by " ^ actor | None -> "" in
  let task change =
    Work_changed { work = named_task ~refs ~subject; change = change ^ by }
  in
  let seen what = Event_seen { what } in
  match fact with
  | Patchbay_signal.Task_submitted -> task "was submitted for verification"
  | Patchbay_signal.Task_created -> task "was created"
  | Patchbay_signal.Task_transitioned transition ->
      task (task_transition_change transition)
  | Patchbay_signal.Verification_verdict { verdict; producer = _ } ->
      task (verdict_change verdict)
  | Patchbay_signal.Goal_phase_changed phase ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "moved to " ^ goal_phase_words phase ^ by;
        }
  | Patchbay_signal.Goal_criterion_reviewed ->
      Work_changed
        {
          work = named_goal ~refs ~subject;
          change = "had its criterion reviewed" ^ by;
        }
  | Patchbay_signal.Turn_closed -> seen (subject ^ " finished a turn")
  | Patchbay_signal.Tool_called { tool_name } ->
      seen (Printf.sprintf "A %s call%s started" tool_name by)
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      seen (Printf.sprintf "A %s call%s succeeded" tool_name by)
  | Patchbay_signal.Tool_failed { tool_name } ->
      seen (Printf.sprintf "A %s call%s failed" tool_name by)
  | Patchbay_signal.Addon_output_committed { output_id } ->
      if Lane_webhook_ingress_store.is_event_id event_id then
        seen (Printf.sprintf "Add-on output %s received a webhook (call masc_lane_evidence with webhook_event_id=%s)" output_id event_id)
      else seen (Printf.sprintf "Add-on output %s was updated" output_id)
  | Patchbay_signal.Addon_action_completed { action_id } ->
      seen
        (Printf.sprintf "Add-on action %s finished for %s" action_id
           (named_work ~refs ~subject))
  | Patchbay_signal.Fusion_finished {result;_} ->
      seen (Printf.sprintf "Fusion %s for %s"
        (match result with Fusion_settled -> "settled" | Fusion_degraded -> "finished degraded")
        (named_work ~refs ~subject))
  | Patchbay_signal.Schedule_tick { message; _ } ->
      Scheduled_work { occurrence_id = subject; message }
  | Patchbay_signal.Group_all_idle ->
      seen (Printf.sprintf "Every Keeper in group %s is idle" subject)
  | Patchbay_signal.Patch_stalled _ ->
      seen (Printf.sprintf "No progress on %s%s" (named_work ~refs ~subject) by)
  | Patchbay_signal.Barrier_released _ ->
      let base =
        Printf.sprintf "Everything %s was waiting for has arrived"
          (named_work ~refs ~subject)
      in
      (match webhook_event_ids with
       | [] -> seen base
       | ids ->
           let hint =
             String.concat ", "
               (List.map (fun id -> "webhook_event_id=" ^ id) ids)
           in
           seen (Printf.sprintf "%s (call masc_lane_evidence with %s)" base hint))

let keeper_note_title = function
  | Work_changed { work; change = _ } -> work
  | Event_seen { what = _ } -> "Check for work"
  | Scheduled_work _ -> "Scheduled work"

let schedule_wake_message ~occurrence_id ~message =
  Printf.sprintf "Patchbay schedule occurrence %s is due. %s" occurrence_id message

let keeper_note_sentence = function
  | Work_changed { work; change } -> work ^ " " ^ change ^ "."
  | Event_seen { what } -> what ^ ". Check whether there is work for you."
  | Scheduled_work { occurrence_id; message } ->
      schedule_wake_message ~occurrence_id ~message

let envelope_note (envelope : Patchbay_signal.trigger_envelope) =
  let webhook_event_ids = Lane_webhook_ingress_store.source_event_ids envelope in
  keeper_note ~webhook_event_ids ~event_id:envelope.event_id ~fact:envelope.fact ~refs:envelope.refs
    ~subject:envelope.subject_key ~actor:envelope.actor

let build_wake_payload ~keeper_name (receipt : Patchbay_engine.wake_receipt) =
  let note = envelope_note receipt.event in
  build_wake_payload_parts ~keeper_name ~receipt ~title:(keeper_note_title note)
    ~message:(keeper_note_sentence note)

(* One schedule per (Keeper, patch, cable, event, due second): the same wake
   asked again finds its schedule already there, and two patches that use the
   same cable id keep a wake each. *)
let schedule_id_for_wake ~keeper_name ~patch_id ~cable_id ~event_id ~due_at =
  let due_str =
    if Float.is_finite due_at then Printf.sprintf "%.0f" due_at
    else "nonfinite"
  in
  let hex =
    sha256_hex_parts [ keeper_name; patch_id; cable_id; event_id; due_str ]
  in
  "patchbay-wake-" ^ String.sub hex 0 24

let matches_wake_schedule ~keeper_name ~schedule_id ~due_at (receipt : Patchbay_engine.wake_receipt) =
  let expected = schedule_id_for_wake ~keeper_name ~patch_id:receipt.primary.ref_patch_id
      ~cable_id:receipt.primary.ref_cable_id ~event_id:receipt.event.event_id ~due_at in
  String.equal expected schedule_id

(* A patch id is a slug and holds no ['/'], so the first ['/'] after the
   prefix ends it and two (patch, cable) pairs never share an id. *)
let wake_requester_id ~patch_id ~cable_id =
  "patchbay:" ^ patch_id ^ "/" ^ cable_id

let enqueue_keeper_wake ~(config : Workspace.config) ~now ~due_at ~keeper_name
    (receipt : Patchbay_engine.wake_receipt) =
  let { Patchbay_engine.ref_patch_id = patch_id; ref_cable_id = cable_id } = receipt.primary in
  match build_wake_payload ~keeper_name receipt with
  | Error detail -> Error detail
  | Ok payload -> (
      let actor : Schedule_domain.actor =
        {
          id = wake_requester_id ~patch_id ~cable_id;
          kind = Schedule_domain.System;
          display_name = Some "Patchbay Runtime";
        }
      in
      let schedule_id =
        schedule_id_for_wake ~keeper_name ~patch_id ~cable_id
          ~event_id:receipt.event.event_id ~due_at
      in
      let runner_tick_sec =
        Env_config_runtime_services.ScheduleRunner.interval_sec_live ()
      in
      let create_fn () =
        Schedule_service.create config ~now ~runner_tick_sec ~schedule_id
          ~requested_at:now ~requested_by:actor ~scheduled_by:actor ~due_at
          ~payload ~source:Schedule_domain.System_request
          ~recurrence:Schedule_domain.One_shot ()
      in
      match
        Keeper_schedule_creation_admission.run config ~keeper_name create_fn
      with
      | Ok (_ : Schedule_domain.schedule_request) -> Ok ()
      | Error creation_error ->
          (* The receiver may already have committed this request before the
             engine lost its acknowledgement. Admission can subsequently change. *)
          let refused () = Error (Schedule_service.service_error_to_string creation_error) in
          (match Schedule_store.read_state_observed config with
           | Ok (state, Schedule_store.Primary_ledger) ->
               let open Result.Syntax in
               let* expected = Schedule_domain.payload_of_yojson payload in
               (match Schedule_store.find_schedule state ~schedule_id with
                | Some row when row.requested_by = actor && Float.equal row.due_at due_at
                    && String.equal (Schedule_domain.payload_digest row.payload)
                         (Schedule_domain.payload_digest expected) ->
                    Ok ()
                | Some _ -> Error ("another schedule occupies " ^ schedule_id)
                | None -> refused ())
           | Ok (_, (Schedule_store.Uninitialized | Schedule_store.Recovery_mirror _)) ->
               refused ()
           | Error detail -> Error (Schedule_store.read_error_to_string detail)))

type carried_cable =
  | Patch_cable of Patchbay_engine.cable_ref
  | Unscoped_cable of string

type carry_key = { carried_cable : carried_cable; carried_event_id : string }

let carry_key_of_receipt (receipt : Patchbay_engine.wake_receipt) =
  { carried_cable = Patch_cable receipt.primary; carried_event_id = receipt.event.event_id }

(* Cable IDs are local to a patch. Entries recorded before cables carried
   their patch IDs can still be consumed by the turn that actually read them. *)
let carry_entry_key entry =
  let ( let* ) = Option.bind in
  let* fields = json_assoc_opt entry in
  let text name = Option.bind (List.assoc_opt name fields) json_string_opt in
  let* cable_id = text "cable_id" in
  let* carried_event_id = text "event_id" in
  let key carried_cable = Some { carried_cable; carried_event_id } in
  match List.assoc_opt "cables" fields with
  | None -> key (Unscoped_cable cable_id)
  | Some cables ->
      (match Patchbay_engine.wake_cables_of_yojson ~ctx:"carry" cables with
       | Ok (primary, _) when String.equal primary.ref_cable_id cable_id -> key (Patch_cable primary)
       | Ok _ | Error _ -> None)

let carry_entry_matches key entry =
  match carry_entry_key entry with
  | Some stored ->
      String.equal key.carried_event_id stored.carried_event_id
      && key.carried_cable = stored.carried_cable
  | None -> false

(* A Keeper nothing was carried to yet has no file, which is an empty list.
   Anything else must be the object [save_carry_items] writes. *)
let read_carry_items ~path =
  match read_regular_file path with
  | Absent -> Ok []
  | Read_failed detail -> Error detail
  | Present content -> (
      match Safe_ops.parse_json_safe ~context:"patchbay-carry" content with
      | Error detail -> Error detail
      | Ok json -> (
          match json_assoc_opt json with
          | None ->
              Error (Printf.sprintf "%s: carry root must be a JSON object" path)
          | Some fields -> (
              match
                Option.bind (List.assoc_opt "items" fields) json_list_opt
              with
              | Some items -> Ok items
              | None ->
                  Error
                    (Printf.sprintf "%s: carry object missing 'items' array" path))))

let save_carry_items ~path ~keeper_name items =
  let doc : Yojson.Safe.t =
    `Assoc
      [ ("version", `Int 1)
      ; ("keeper_name", `String keeper_name)
      ; ("items", `List items)
      ]
  in
  let bytes = Yojson.Safe.pretty_to_string doc ^ "\n" in
  if List.exists (fun row -> Option.is_some (Json_util.assoc_member_opt "fusion_result" row)) items then
    Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
      Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
      output_string oc bytes)
    |> Result.map_error Fs_compat.atomic_replace_failure_to_string
  else Fs_compat.save_file_atomic_strict path bytes

let persist_carry_receipt ~config_root ~now ~keeper_name ?fusion_result
    (receipt : Patchbay_engine.wake_receipt) : (unit, string) result =
  let cable_id = receipt.primary.ref_cable_id in
  let envelope = receipt.event in
  let key = carry_key_of_receipt receipt in
  match carry_file_path ~config_root ~keeper_name with
  | Error _ as err -> err
  | Ok path ->
      with_durable_path_lock ~dir:(carry_dir_path ~config_root) ~path (fun () ->
          match read_carry_items ~path with
          | Error _ as err -> err
          | Ok existing ->
                let entry : Yojson.Safe.t =
                  `Assoc
                    (Option.fold ~none:[] ~some:(fun value -> ["fusion_result", value]) fusion_result
                     @ (match Patchbay_signal.schedule_tick_of_fact envelope.fact with
                        | Some (_, message) -> [ "schedule_message", `String message ]
                        | None -> [])
                     @ [ ("cable_id", `String cable_id)
                    ; ("cables", Patchbay_engine.wake_cables_to_yojson receipt)
                    ; ("causes", Patchbay_engine.causal_roots_to_yojson (Patchbay_engine.admitted_causes ~keeper_name ~active:false receipt))
                    ; ("event_id", `String envelope.event_id)
                    ; ( "source"
                      , `String
                          (Patchbay_first_class.module_addr_to_string envelope.source)
                      )
                    ; ("subject_key", `String envelope.subject_key)
                    ; ("fact", `String (Patchbay_signal.trigger_fact_to_string envelope.fact))
                    ; ( "revision_digest"
                      , `String
                          (Patchbay_signal.envelope_revision_digest envelope) )
                    ; ( "refs"
                      , `List (List.map payload_ref_to_yojson envelope.refs) )
                    ; ( "actor"
                      , match envelope.actor with
                        | None -> `Null
                        | Some a -> `String a )
                    ; ( "recorded_at"
                      , if Float.is_finite now then `Float now else `Null )
                    ])
                in
                match List.find_opt (carry_entry_matches key) existing with
                | None -> save_carry_items ~path ~keeper_name (existing @ [ entry ])
                | Some prior ->
                    (match json_assoc_opt prior, json_assoc_opt entry with
                     | Some stored, Some expected when List.for_all (fun (field, value) ->
                           String.equal field "recorded_at" || List.assoc_opt field stored = Some value) expected -> Ok ()
                     | Some _, Some _ | None, _ | _, None ->
                         Error ("the stored carry receipt has different contents: " ^ envelope.event_id)))

let carry_field_string entry name =
  match json_assoc_opt entry with
  | None -> None
  | Some fields -> Option.bind (List.assoc_opt name fields) json_string_opt

let carry_field_present entry name =
  match json_assoc_opt entry with
  | None -> false
  | Some fields -> (
      match List.assoc_opt name fields with
      | Some (`Float _ | `Int _ | `String _) -> true
      | Some _ | None -> false)

let carry_assoc_set entry name value =
  match json_assoc_opt entry with
  | None -> entry
  | Some fields ->
      let fields =
        List.filter_map
          (fun (k, v) -> if String.equal k name then None else Some (k, v))
          fields
      in
      `Assoc ((name, value) :: fields)

let carry_ref entry : Patchbay_first_class.payload_ref option =
  match
    ( Option.bind
        (carry_field_string entry "kind")
        Patchbay_first_class.payload_ref_kind_of_string
    , carry_field_string entry "id"
    , carry_field_string entry "revision_digest" )
  with
  | Some kind, Some id, Some revision_digest -> Some { kind; id; revision_digest }
  | (Some _ | None), (Some _ | None), (Some _ | None) -> None

(* The refs [persist_carry_receipt] wrote, or [None] when one of them does
   not read back. *)
let carry_refs entry =
  match json_assoc_opt entry with
  | None -> None
  | Some fields -> (
      match Option.bind (List.assoc_opt "refs" fields) json_list_opt with
      | None -> None
      | Some refs ->
          let read = List.filter_map carry_ref refs in
          if List.compare_lengths read refs = 0 then Some read else None)

(* What the patchbay saw of one Keeper turn's start: the turn's ref and the
   receipts its first request names, none when nothing was pending. *)
type tool_source_route =
  | Admit_tool_source of Patchbay_signal.trigger_envelope
  | Admit_code_tool_source of { turn_ref : string; event : Patchbay_signal.trigger_envelope }
  | Tool_source_awaiting_evidence
type tool_source_observer = observed_at:float -> Patchbay_signal.trigger_envelope -> tool_source_route

type started_turn = {
  turn : Ids.Turn_ref.t;
  admitted_group : Patchbay_first_class.slug option;
  carried : Yojson.Safe.t list;
  admitted : Patchbay_signal.causal_root list;
  active_cable : bool;
  tool_source_observer : tool_source_observer option Atomic.t;
  task_barrier : int option Atomic.t;
  board_barrier : Board_work_ref.t list Atomic.t;
  measurement_barrier : Patchbay_causes.Measurement.t list Atomic.t;
  committed : Patchbay_signal.causal_root list Atomic.t;
}

type turn_scope = {
  name : string;
  before_prompt : Patchbay_signal.causal_root list;
  profile_group_on_entry : Patchbay_first_class.slug option Atomic.t;
  current : started_turn option Atomic.t;
}
let turn_scope_key : turn_scope Eio.Fiber.key = Eio.Fiber.create_key ()

let with_invocation_roots ~keeper_name before_prompt f =
  let scope = { name = keeper_name; before_prompt; profile_group_on_entry = Atomic.make None; current = Atomic.make None } in
  Eio.Fiber.with_binding turn_scope_key scope (fun () ->
    Fun.protect ~finally:(fun () -> Atomic.set scope.current None) f)

let with_turn_causality ~keeper_name f = with_invocation_roots ~keeper_name [] f

let scope_for keeper_name =
  match (try Eio.Fiber.get turn_scope_key with Effect.Unhandled _ -> None) with
  | Some scope when String.equal scope.name keeper_name -> Some scope
  | Some _ | None -> None

let profile_group_slug group =
  Option.bind group (fun raw -> Result.to_option (Patchbay_first_class.validate_slug raw))

let note_turn_profile_group ~keeper_name group =
  Option.iter (fun scope -> Atomic.set scope.profile_group_on_entry (profile_group_slug group)) (scope_for keeper_name)

let invocation_group keeper_name =
  Option.bind (scope_for keeper_name) (fun scope -> Atomic.get scope.profile_group_on_entry)

let set_tool_source_observer started f = Atomic.set started.tool_source_observer (Some f)

let required_measurement_work started = Atomic.get started.measurement_barrier
let required_board_work started = Atomic.get started.board_barrier
let required_task_revision started = Atomic.get started.task_barrier
let started_by_active_cable started = started.active_cable
let turn_has_committed_progress started = Atomic.get started.committed <> []

let record_turn_progress started ~event_id ~revision_digest =
  let root = { Patchbay_signal.root_event_id = event_id; revision_digest; visits = [] } in
  let rec add () =
    let prev = Atomic.get started.committed in
    if not (List.mem root prev)
       && not (Atomic.compare_and_set started.committed prev (root :: prev))
    then add () in
  add ()

let record_committed_progress ~keeper_name ~event_id ~revision_digest =
  Option.iter (fun started -> record_turn_progress started ~event_id ~revision_digest)
    (Option.bind (scope_for keeper_name) (fun scope -> Atomic.get scope.current))

let turn_roots started =
  List.sort_uniq Stdlib.compare (started.admitted @ Atomic.get started.committed)

let capture_measurement_turn ~keeper =
  Option.bind (scope_for keeper) (fun scope ->
    Option.map (fun started ->
      { Goal_event_row.keeper; turn = started.turn; prior_roots = turn_roots started })
      (Atomic.get scope.current))

let observe_measurement_work notice =
  let w = match notice with
    | Goal_measurement.Preparing w | Committed w | Uncommitted w -> w in
  Option.iter (fun started ->
    if Ids.Turn_ref.equal w.turn started.turn then begin
      (match notice with
       | Committed _ -> record_turn_progress started ~event_id:w.measurement_id ~revision_digest:w.revision
       | Preparing _ | Uncommitted _ -> ());
      let rec update () =
        let before = Atomic.get started.measurement_barrier in
        let after = match notice with
          | Preparing _ -> List.sort_uniq Stdlib.compare (w :: before)
          | Committed _ | Uncommitted _ -> List.filter ((<>) w) before in
        if before <> after && not (Atomic.compare_and_set started.measurement_barrier before after) then update () in
      update ()
    end) (Option.bind (scope_for w.keeper) (fun scope -> Atomic.get scope.current))

let capture_board_work ~author ~content =
  Option.bind (scope_for author) (fun scope ->
    Option.map (fun started ->
      let json = `List (List.map (fun item -> `String item) content) in
      let content_revision = Agent_core_sha256.(digest_string (Yojson.Safe.to_string json) |> to_hex) in
      { Board_types.producer = author; source_turn = started.turn; content_revision
      ; prior_roots = turn_roots started }) (Atomic.get scope.current))

let note_board_resolution (witness : Board_work_ref.t) resolution =
  Option.iter (fun started ->
    if Ids.Turn_ref.equal witness.turn started.turn then begin
      let rec change () =
        let before = Atomic.get started.board_barrier in
        let after = match resolution with
          | Masc_board_handlers.Board_work.Awaiting_confirmation -> List.sort_uniq Stdlib.compare (witness :: before)
          | Confirmed | Rejected -> List.filter ((<>) witness) before in
        if after <> before && not (Atomic.compare_and_set started.board_barrier before after) then change () in
      (match resolution with
       | Confirmed -> record_turn_progress started ~event_id:(Board_work_ref.event_id witness) ~revision_digest:witness.revision
       | Awaiting_confirmation | Rejected -> ());
      change ()
    end) (Option.bind (scope_for witness.producer) (fun scope -> Atomic.get scope.current))

let observe_board_creation row =
  Option.iter (fun witness -> note_board_resolution witness Masc_board_handlers.Board_work.Confirmed)
    (Masc_board_handlers.Board_work.reference row)

let actor_roots actor =
  match Option.bind actor scope_for with
  | Some scope -> Option.fold ~none:[] ~some:turn_roots (Atomic.get scope.current)
  | None -> []

let admitted_source ~keeper_name (selection : Keeper_event_queue_state.pending_selection) =
  let source = selection.source in
  match Keeper_event_queue.scheduled_wake source with
  | Some { patchbay = Some receipt; occurrence_id; _ }
      when String.equal source.post_id occurrence_id ->
      true, Patchbay_engine.admitted_causes ~keeper_name ~active:true receipt
  | Some _ | None ->
      false, [ { Patchbay_signal.root_event_id = Keeper_reaction_ledger.stimulus_id_of_event_queue source;
                 revision_digest = Keeper_event_queue_state.source_snapshot_ref source; visits = [] } ]

let with_selected_turn_causality ~keeper_name selections f =
  let roots = selections |> List.concat_map (fun selection -> snd (admitted_source ~keeper_name selection))
      |> List.sort_uniq Stdlib.compare in
  with_invocation_roots ~keeper_name roots f

let carry_causes entry =
  match Json_util.assoc_member_opt "causes" entry with
  | None -> Some []
  | Some raw ->
      (match raw with
       | `Null -> Some []
       | `List _ ->
           (match Patchbay_engine.causal_roots_of_yojson raw with
            | Ok roots -> Some roots
            | Error _ -> None)
       | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None)

(* One pending receipt as the Keeper reads it: the sentence its event's wake
   would send. Two receipts can read the same, so the carry section is sent
   on every resume ({!Keeper_context_layers.resend_on_resume}). An entry
   [persist_carry_receipt] could not have written has no line. *)
let carry_line ~config ~keeper_name ~selected entry =
  match
    ( carry_entry_key entry,
      Option.bind
        (carry_field_string entry "fact")
        Patchbay_signal.trigger_fact_of_string,
      carry_refs entry,
      carry_causes entry,
      carry_field_string entry "subject_key" )
  with
  | Some key, Some fact, Some refs, Some causes, Some subject ->
      let webhook_event_ids =
        Lane_webhook_ingress_store.source_event_ids_of_parts
          ~event_id:key.carried_event_id ~refs ~causes
      in
      let note =
        keeper_note ~webhook_event_ids ~event_id:key.carried_event_id ~fact ~refs ~subject
          ~actor:(carry_field_string entry "actor")
      in
      (match Json_util.assoc_member_opt "fusion_result" entry with
       | None ->
           let line note = entry, "- " ^ keeper_note_sentence note in
           (match note with
            | Scheduled_work { occurrence_id; _ } ->
                carry_field_string entry "schedule_message"
                |> Option.map (fun message -> line (Scheduled_work { occurrence_id; message }))
            | Work_changed _ | Event_seen _ -> Some (line note))
       | Some grant ->
           (match Patchbay_keeper_fusion_result.view ~config ~keeper:keeper_name ~selected ~refs grant with
            | Visible lines -> Some (entry, "- " ^ String.concat "\n" lines)
            | Recipient_changed | Unavailable -> None))
  | (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None) -> None

(* The Keeper's pending receipts with their lines, in recorded order.
   Writers replace the file by atomic rename under the lock, so this read sees
   one whole version without taking the lock, and a Keeper with no file gets
   no directory or lock file from it. *)
let pending_carry ~(config : Workspace.config) ~keeper_name ~selected =
  match carry_file_path ~config_root:(config_root_of config) ~keeper_name with
  | Error detail ->
      Log.Keeper.warn "patchbay_runtime: carry path refused keeper=%s: %s"
        keeper_name detail;
      []
  | Ok path -> (
      match read_carry_items ~path with
      | Error detail ->
          Log.Keeper.warn "patchbay_runtime: carry read failed keeper=%s: %s"
            keeper_name detail;
          []
      | Ok items ->
          let pending =
            List.filter
              (fun entry -> not (carry_field_present entry "consumed_at"))
              items
          in
          let lines, unreadable = List.fold_left (fun (lines, unreadable) entry ->
            match carry_line ~config ~keeper_name ~selected entry with
            | Some line -> line::lines, unreadable
            | None when Option.is_some (Json_util.assoc_member_opt "fusion_result" entry) -> lines, unreadable
            | None -> lines, unreadable + 1) ([], 0) pending in
          (match unreadable with
           | 0 -> ()
           | unreadable ->
               Log.Keeper.warn
                 "patchbay_runtime: carry skipped %d unreadable receipts \
                  keeper=%s"
                 unreadable keeper_name);
          List.rev lines)

let carry_block_heading = "--- Since your last turn ---"

let selected_fusion_schedule ~keeper_name (selection : Keeper_event_queue_state.pending_selection) =
  match Keeper_event_queue.scheduled_wake selection.source with
  | Some {patchbay=Some receipt; occurrence_id; schedule_id; due_at; _}
    when String.equal occurrence_id selection.source.post_id && Patchbay_keeper_fusion_result.has_result receipt.event ->
      if matches_wake_schedule ~keeper_name ~schedule_id ~due_at receipt then
        Some (receipt, Patchbay_keeper_fusion_result.selected_schedule receipt ~schedule_id) else None
  | Some _ | None -> None

type fusion_selection = Ordinary_selection | Result_ready | Result_unavailable | Result_consumed | Recipient_changed

let fusion_selection ~config ~keeper_name selection =
  let module F = Patchbay_keeper_fusion_result in
  match selected_fusion_schedule ~keeper_name selection with
  | None -> Ordinary_selection
  | Some (receipt, selected) ->
      let event = receipt.event in
      let key = carry_key_of_receipt receipt in
      let expected =
        [ "cables", Patchbay_engine.wake_cables_to_yojson receipt;
          "event_id", `String event.event_id;
          "source", `String (Patchbay_first_class.module_addr_to_string event.source);
          "subject_key", `String event.subject_key;
          "fact", `String (Patchbay_signal.trigger_fact_to_string event.fact);
          "refs", `List (List.map payload_ref_to_yojson event.refs) ] in
      let matches_receipt row =
        carry_entry_matches key row &&
        match json_assoc_opt row with
        | None -> false
        | Some fields ->
            let actual = List.filter (fun (name, _) -> List.mem_assoc name expected) fields in
            Yojson.Safe.equal (`Assoc expected) (`Assoc actual) in
      let read () =
        let open Result.Syntax in
        let* path = carry_file_path ~config_root:(config_root_of config) ~keeper_name in
        let* items = read_carry_items ~path in
        let matching entry =
          let ( let* ) = Option.bind in
          let* grant = Json_util.assoc_member_opt "fusion_result" entry in
          if Json_util.assoc_member_opt "selection" grant = Some selected then Some (entry,grant) else None in
        Ok (match List.filter_map matching items with
        | [entry, grant] when matches_receipt entry ->
            (match F.view ~config ~keeper:keeper_name ~selected:[selected] ~refs:event.refs grant with
            | Recipient_changed -> Recipient_changed
            | Unavailable -> Result_unavailable
            | Visible _ -> if carry_field_present entry "consumed_at" then Result_consumed else Result_ready)
        | [] | [_] | _ :: _ :: _ -> Result_unavailable) in
      Cancel_safe.protect ~on_exn:(fun _ -> Result_unavailable) (fun () ->
        Result.value ~default:Result_unavailable (read ()))

let on_keeper_turn_started_with_sources ~(config : Workspace.config) ~keeper_name ~turn selections =
  let selected = List.filter_map (fun selection ->
    Option.map snd (selected_fusion_schedule ~keeper_name selection)) selections in
  let lines =
    Cancel_safe.protect
      ~on_exn:(fun exn ->
        Log.Keeper.warn "patchbay_runtime: carry read raised keeper=%s: %s"
          keeper_name (Printexc.to_string exn);
        [])
      (fun () -> pending_carry ~config ~keeper_name ~selected)
  in
  let inputs = List.map (admitted_source ~keeper_name) selections in
  let admitted = inputs |> List.concat_map snd |> List.sort_uniq Stdlib.compare in
  let active_cable = List.exists fst inputs in
  let started = { turn; admitted_group = invocation_group keeper_name; carried = List.map fst lines; admitted; active_cable; task_barrier = Atomic.make None; measurement_barrier = Atomic.make []; board_barrier = Atomic.make []; tool_source_observer = Atomic.make None; committed = Atomic.make [] } in
  Option.iter (fun scope -> Atomic.set scope.current (Some started)) (scope_for keeper_name);
  let block = match lines with
    | [] -> None
    | _ :: _ -> Some (String.concat "\n" (carry_block_heading :: List.map snd lines)) in
  started, block

let on_keeper_turn_started ~config ~keeper_name ~turn =
  on_keeper_turn_started_with_sources ~config ~keeper_name ~turn []

(* Only a turn that did its work consumes what it carried. A rested, deferred,
   failed or cancelled turn, and a turn with no outcome, hand the receipts to
   the next turn (stages RFC §7.7). *)
let carry_consumed_by
    (outcome : Keeper_transition_audit.completed_turn_outcome option) =
  match outcome with
  | Some Keeper_transition_audit.Turn_substantive -> true
  | Some
      ( Keeper_transition_audit.Turn_deferred
      | Keeper_transition_audit.Turn_rested
      | Keeper_transition_audit.Turn_failed
      | Keeper_transition_audit.Turn_cancelled )
  | None -> false

(* Consume the exact rows shown in this turn. A later delivery or an unreadable
   row with the same identity was not part of its request. *)
let settle_carry ~(config : Workspace.config) ~keeper_name ~outcome ~carried
    ~now =
  match (carried, carry_consumed_by outcome) with
  | [], (true | false) | _ :: _, false -> Ok ()
  | (_ :: _ as carried), true -> (
      let config_root = config_root_of config in
      match carry_file_path ~config_root ~keeper_name with
      | Error _ as err -> err
      | Ok _ when not (Float.is_finite now) ->
          Error (Printf.sprintf "carry settle time %g is not finite" now)
      | Ok path ->
          with_durable_path_lock ~dir:(carry_dir_path ~config_root) ~path
            (fun () ->
              match read_carry_items ~path with
              | Error _ as err -> err
              | Ok items ->
                  let consumes entry =
                    (not (carry_field_present entry "consumed_at"))
                    && List.mem entry carried
                  in
                  if List.exists consumes items then
                    save_carry_items ~path ~keeper_name
                      (List.map
                         (fun entry ->
                           if consumes entry then
                             carry_assoc_set entry "consumed_at" (`Float now)
                           else entry)
                         items)
                  else Ok ()))

let log_routing_effect = function
  | Patchbay_engine.Enqueued_group_inbox item ->
      Log.Keeper.debug
        "patchbay_runtime: enqueued group inbox group=%s item=%s cable=%s"
        (Patchbay_first_class.slug_to_string item.group_id)
        item.item_id item.cable_id
  | Patchbay_engine.Emit_derived_trigger env ->
      Log.Keeper.debug
        "patchbay_runtime: derived trigger event=%s fact=%s subject=%s"
        env.event_id
        (Patchbay_signal.trigger_fact_to_string env.fact)
        env.subject_key
  | Patchbay_engine.Quorum_understaffed { group_id; required; eligible; cable_id }
    ->
      Log.Keeper.warn
        "patchbay_runtime: quorum understaffed group=%s cable=%s required=%d \
         eligible=%d"
        (Patchbay_first_class.slug_to_string group_id)
        cable_id required eligible
  | Patchbay_engine.Wake_keeper _ | Trigger_addon_refresh _ | Trigger_addon_act _
  | Trigger_fusion_deliberate _ -> ()

let valid_schedule_time time = Result.is_ok (Schedule_domain.valid_unix_seconds "deadline" time)

let check_window ?(refusal=State_malformed) ~start wake =
  if Patchbay_wake_laws.Occurrence.accepts valid_schedule_time ( <= ) start wake then Ok ()
  else Error (refused refusal "Keeper deadline is outside the scheduling window")

let check_observed_at now =
  Schedule_domain.valid_unix_seconds "Patchbay observation time" now
  |> Result.map ignore |> Result.map_error (refused State_malformed)

let due_for ~now (wake : Patchbay_engine.keeper_wake) =
  Patchbay_wake_laws.Delivery.plan wake.wake now (fun () ->
    Keeper_keepalive_signal.next_turn_tick ~now ~keeper_name:wake.keeper_name)

(* Each transition rereads the current state under its lock. Other cables can
   route while an external receiver is taking custody of this delivery. *)
let change_delivery ?changed ~config_root f =
  let open Result.Syntax in
  with_state_lock ~config_root (fun () ->
      let* state = load_state_unlocked ~config_root in
      let next, value = f state in
      if next == state then Ok value else
      let+ () = save_state_unlocked ~config_root (Patchbay_engine.state_to_yojson next) in
      Option.iter (fun flag -> flag := true) changed;
      value)

let webhook_wake (wake:Patchbay_engine.keeper_wake) =
  Lane_webhook_ingress_store.source_event_ids wake.envelope <> []

let private_wake (wake:Patchbay_engine.keeper_wake) =
  webhook_wake wake || Patchbay_keeper_fusion_result.has_result wake.envelope

(* These identities come from the native account zone's published in-memory
   snapshot. No storage or receiver call occurs while the engine holds its lock. *)
let stage_deliveries ?goal_event ?addon_executor_for ?(deadline_refusal=State_malformed) ~now state effects =
  let open Result.Syntax in
  let module E = Patchbay_engine in
  let rec resolve seen = function
    | [] -> Ok seen
    | E.Wake_keeper wake :: rest when private_wake wake && not (StringMap.mem wake.keeper_name seen) ->
        (match Lane_webhook_binding.keeper_recipient_at_selection wake.keeper_name with
         | `Principal fingerprint -> resolve (StringMap.add wake.keeper_name (E.Recipient fingerprint) seen) rest
         | `Unregistered -> resolve (StringMap.add wake.keeper_name E.Unregistered_recipient seen) rest
         | `Uncertain ->
             let reason = if webhook_wake wake then Webhook_input_unavailable else Keeper_recipient_unavailable in
             Error (refused reason ("the account zone cannot identify the Keeper recipient " ^ wake.keeper_name)))
    | (E.Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
       | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _) :: rest -> resolve seen rest in
  let* recipients = resolve StringMap.empty effects in
  let recipient_for (wake:E.keeper_wake) =
    if private_wake wake then StringMap.find wake.keeper_name recipients
    else E.Public_input in
  let next, staged =
    E.stage_deliveries ?goal_event ?addon_executor_for ~recipient_for ~now ~due_for:(due_for ~now) state effects in
  let rec validate = function
    | [] -> Ok (next, staged)
    | (item : E.pending_delivery) :: rest ->
        let* () = match item.target with
          | Keeper {due_at = Some wake; _} ->
              check_window ~refusal:deadline_refusal ~start:item.planned_at wake
          | Keeper {due_at = None; _} | Addon_refresh _ | Addon_observation _ | Addon_act _ | Fusion _ -> Ok () in
        let* () = E.check_delivery item |> Result.map_error (refused State_malformed) in
        validate rest in
  validate staged

let delivery_target_label (target : Patchbay_engine.delivery_target) =
  match target with
  | Patchbay_engine.Keeper { name; _ } -> "keeper " ^ name
  | Patchbay_engine.Addon_refresh { run_id; installation_id } ->
      Printf.sprintf "add-on %s/%s refresh" run_id installation_id
  | Patchbay_engine.Addon_observation { run_id; installation_id; instance_id } ->
      Printf.sprintf "add-on %s/%s observation on instance %s" run_id installation_id instance_id
  | Patchbay_engine.Addon_act { run_id; installation_id; action_id; _ } ->
      Printf.sprintf "add-on %s/%s act %s" run_id installation_id action_id
  | Patchbay_engine.Fusion { preset; _ } -> "fusion " ^ Patchbay_first_class.slug_to_string preset

(* This runs only after the state write released its lock. The producer's
   live custody survives any failed ACK write for the next ordinary retry. *)
let acknowledge_terminal_source ~config event =
  if Patchbay_signal.is_fusion_terminal event then
    Patchbay_fusion_host.acknowledge_terminal ~config event
  else Patchbay_addon_host.acknowledge_terminal ~config event

let acknowledge_ready_terminal ~config ~event_id =
  let open Result.Syntax in
  let* st = load_state_unlocked ~config_root:(config_root_of config)
    |> Result.map_error emit_error_to_string in
  match Patchbay_engine.ready_terminal_source st ~event_id with
  | None -> Ok ()
  | Some event -> acknowledge_terminal_source ~config event

let acknowledge_terminal_sources ~config events =
  List.iter (fun (event:Patchbay_signal.trigger_envelope) ->
    match acknowledge_terminal_source ~config event with
    | Ok () -> ()
    | Error detail -> Log.Misc.warn "Patchbay native terminal ACK %s remains pending: %s" event.event_id detail
    | exception exn ->
        Llm_provider.Reserved_exn.reraise_if_reserved exn;
        Log.Misc.warn "Patchbay native terminal ACK %s interrupted: %s" event.event_id (Printexc.to_string exn)) events

(* A row that turns refused or unknown is logged when it turns. A retry pass
   that finds the same answer writes nothing and logs nothing. *)
let set_delivery ~changed ~config ~config_root id status =
  let open Result.Syntax in
  let+ turned,ready =
    change_delivery ~changed ~config_root (fun st ->
        match Patchbay_engine.find_delivery st id with
        | None -> st, (None,[])
        | Some row when Some row.status = status -> st, (None,[])
        | Some row ->
            let next = Patchbay_engine.settle_delivery st ~id status in
            let ready = match status with
              | None -> Patchbay_engine.ready_terminal_sources ~delivery_id:id next
              | Some (Ready | Addon_act_held _ | Receiver_refused _ | Awaiting_receipt _ | Outcome_unknown _) -> [] in
            next, (Some row,ready))
  in
  acknowledge_terminal_sources ~config ready;
  let warn kind (row : Patchbay_engine.pending_delivery) why =
    Log.Keeper.warn "patchbay_runtime: delivery %s patch=%s cable=%s target=%s event=%s: %s" kind
      row.primary.ref_patch_id row.primary.ref_cable_id (delivery_target_label row.target)
      row.event.event_id why
  in
  match turned, status with
  | Some row, Some (Patchbay_engine.Addon_act_held reason) ->
      warn "held" row (match reason with
        | Authority_unverified -> "Act authority was not verified at selection"
        | Authority_unavailable -> "original Act authority cannot be verified now"
        | Authority_changed -> "Act executor or authority changed"
        | Request_target_conflict -> "this Act request ID already belongs to a different target or input"
        | Worker_not_ready -> "selected Act worker is not ready")
  | Some row, Some (Patchbay_engine.Receiver_refused why) -> warn "refused" row why
  | Some row, Some (Patchbay_engine.Outcome_unknown why) -> warn "outcome unknown" row why
  | Some _, (None | Some (Patchbay_engine.Ready | Patchbay_engine.Awaiting_receipt _))
  | None,
    ( None
    | Some
        ( Patchbay_engine.Ready | Patchbay_engine.Addon_act_held _ | Patchbay_engine.Receiver_refused _
        | Patchbay_engine.Awaiting_receipt _ | Patchbay_engine.Outcome_unknown _ ) ) -> ()

let refresh_instances ~config ~run_id ~installation_id =
  let open Result.Syntax in
  let* snap =
    Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
      ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_runtime.Inspect (`Assoc [])
    |> Result.map_error Lane_addon_runtime.error_to_string
  in
  Patchbay_addon_chain.resolve_live_instances ~run_id ~installation_id snap

let receive_fusion ~config ~inputs (item : Patchbay_engine.pending_delivery) ~preset ~graph ~revision_digest =
  let open Result.Syntax in
  let+ status = Patchbay_fusion_host.offer ?graph ~config ~patch_id:item.primary.ref_patch_id
    ~cable_id:item.primary.ref_cable_id ~preset_slug:(Patchbay_first_class.slug_to_string preset)
    ~revision_digest ~inputs item.event in
  match status with
  | Patchbay_fusion_host.Pending request_id -> Some (Patchbay_engine.Awaiting_receipt request_id)
  | Patchbay_fusion_host.Terminal _ -> None

(* [ended] names the instances this offer already found ended before their
   request ran; a refresh asked again does not choose them. Each one found
   ended joins the list, so the asking stops once no other instance is live. *)
let rec offer_delivery ~changed ~ended ~config ~config_root id =
  let open Result.Syntax in
  let module E = Patchbay_engine in
  let module O = Lane_addon_observation_request in
  let* selected = change_delivery ~config_root (fun st ->
      st, Option.map (fun (item:E.pending_delivery) ->
        item,E.frozen_inputs_for_event st ~event_id:item.event.event_id) (E.find_delivery st id)) in
  let finish = set_delivery ~changed ~config ~config_root id in
  let accept = function Ok () -> finish None | Error why -> finish (Some (E.Receiver_refused why)) in
  match selected with
  | None -> Ok ()
  (* A new offer cannot repair an unknown outcome, missing proof at
     selection or a request already bound to another target. *)
  | Some ({ E.status = E.Outcome_unknown _
            | E.Addon_act_held (Authority_unverified | Request_target_conflict); _ }, _) -> Ok ()
  | Some (({ E.status = E.Ready | E.Receiver_refused _ | E.Awaiting_receipt _
                         | E.Addon_act_held (Authority_unavailable | Authority_changed | Worker_not_ready); _ } as item), inputs) ->
      let patch_id = item.primary.ref_patch_id and cable_id = item.primary.ref_cable_id in
      match item.target with
      | E.Keeper { name; also_via; active_via; evidence_recipient; _ } ->
          let* offer = E.keeper_offer item |> Result.map_error (refused State_malformed) in
          let steer = match offer with Carried -> false | Scheduled (_, cue) -> cue in
          let receipt =
            { E.steer; primary = item.primary; also_via; active_via; event = item.event } in
          let deliver publish =
            let grant expected_principal =
              accept (let* () = Lane_webhook_ingress_store.grant_keeper ~config ~keeper:name ~expected_principal item.event in
                publish expected_principal) in
            match evidence_recipient with
            | E.Public_input -> grant None
            | Recipient fingerprint -> grant (Some fingerprint)
            | Unregistered_recipient ->
                Log.Keeper.warn "patchbay_runtime: event %s has no registered cable recipient %s" item.event.event_id name;
                finish None in
          let private_result ~schedule_id principal =
            if not (Patchbay_keeper_fusion_result.has_result item.event) then Ok None else
            match principal with
            | None -> Error "the selected Fusion result has no Keeper principal"
            | Some principal ->
                Result.map Option.some (Patchbay_keeper_fusion_result.grant ~config ~keeper:name ~principal ~schedule_id receipt) in
          (match offer with
           | Carried ->
               deliver (fun principal ->
                 let* fusion_result = private_result ~schedule_id:None principal in
                 persist_carry_receipt ~config_root ~now:item.planned_at ~keeper_name:name ?fusion_result receipt)
           | Scheduled (due_at, _) ->
               deliver (fun principal ->
                 let schedule_id = schedule_id_for_wake ~keeper_name:name ~patch_id ~cable_id ~event_id:item.event.event_id ~due_at in
                 let* result = private_result ~schedule_id:(Some schedule_id) principal in
                 let* () = match result with
                   | None -> Ok ()
                   | Some fusion_result -> persist_carry_receipt ~config_root ~now:item.planned_at ~keeper_name:name ~fusion_result receipt in
                 enqueue_keeper_wake ~config ~now:item.planned_at ~due_at ~keeper_name:name receipt))
      | E.Addon_refresh { run_id; installation_id } ->
          (match refresh_instances ~config ~run_id ~installation_id with
           | Error reason -> accept (Error reason)
           | Ok live ->
               (match List.filter (fun instance -> not (List.mem instance ended)) live, ended with
                | [], [] -> accept (Error "Add-on refresh has no live instance")
                | [], (_ :: _) ->
                    accept (Error (Printf.sprintf
                      "Add-on refresh has no live instance other than %s, which ended before its observation ran"
                      (String.concat ", " ended)))
                | (_ :: _ as ids), _ ->
                    let* rows = change_delivery ~changed ~config_root (fun st -> E.bind_refresh_instances st ~id ids) in
                    offer_batch ~changed ~ended ~config ~config_root rows))
      | E.Addon_observation { instance_id; run_id; installation_id } ->
          let request_id = "patchbay-observe-" ^ sha256_hex_parts
            [patch_id; cable_id; item.event.event_id; run_id; installation_id; instance_id] in
          (match Lane_addon_runtime.offer_observation_with_causes ~config ~instance_id ~request_id
                   ~input_causes:(Some (E.roots_of_event item.event)) with
           | Error detail -> accept (Error detail)
           | Ok O.Waiting_for_worker ->
               finish (Some (E.Awaiting_receipt ("queued named observation " ^ request_id)))
           | Ok O.Running ->
               finish (Some (E.Awaiting_receipt ("native observation worker holds " ^ request_id)))
           | Ok (O.Terminal { O.phase = O.Observed _; _ }) -> finish None
           | Ok (O.Terminal { O.phase = O.Outcome_unknown { seq; detail }; _ }) ->
               finish (Some (E.Outcome_unknown
                 (Printf.sprintf "named observation %s call %d: %s" request_id seq detail)))
           | Ok (O.Terminal { O.phase = O.Instance_ended; _ }) ->
               (* The instance ended before the request ran, so no call was
                  made. The installation's live instances are asked again. *)
               let* () = change_delivery ~changed ~config_root (fun st -> E.reopen_refresh st ~id, ()) in
               offer_delivery ~changed ~ended:(instance_id :: ended) ~config ~config_root id
           | Ok (O.Terminal { O.phase = O.Queued | O.Calling _; _ }) ->
               finish (Some (E.Awaiting_receipt ("named observation " ^ request_id ^ " has not finished"))))
      | E.Addon_act { authority = E.Operator_declared; executor; run_id; installation_id; action_id; request_id; revision_digest } ->
          (match Patchbay_addon_host.accept_act ~inputs ~event:item.event ~executor ~config
             { Patchbay_addon_driver.patch_id; cable_id; run_id; installation_id; action_id; request_id;
               subject_key = item.event.subject_key;
               subject_ref = Patchbay_engine.subject_pointer item.event;
               input_causes = Patchbay_engine.roots_of_event item.event;
               input_revision_digest = revision_digest;
               source_event_id = item.event.event_id; refs = item.event.refs } with
           | Ok () -> finish None
           | Error (Held reason) -> finish (Some (E.Addon_act_held reason))
           | Error (Refused why) -> accept (Error why))
      | E.Fusion { authority = E.Operator_declared; preset; graph; revision_digest } ->
          (match receive_fusion ~config ~inputs item ~preset ~graph ~revision_digest with
           | Ok status -> finish status | Error reason -> accept (Error reason))

and offer_batch ~changed ~ended ~config ~config_root rows =
  List.fold_left (fun result (item : Patchbay_engine.pending_delivery) ->
      Result.bind result (fun () -> offer_delivery ~changed ~ended ~config ~config_root item.id)) (Ok ()) rows

(* Routing and all its receiver writes share one announcement. Flush outside
   the state lock even if a later offer fails after an earlier commit. *)
let offer_deliveries ?(routing_changed = false) ~config ~config_root rows =
  let changed = ref routing_changed in
  Fun.protect
    ~finally:(fun () -> if !changed then broadcast_patchbay_updated ~effect_count:(List.length rows))
    (fun () -> offer_batch ~changed ~ended:[] ~config ~config_root rows)

(* ------------------------------------------------------------------------- *)
(* Public routing entrypoints                                                *)
(* ------------------------------------------------------------------------- *)

(* Who owns the routed envelope's subject, for a cable into a group's
   [route_owner] jack. *)
type subject_owner = Patchbay_engine.source_owner =
  | Owner_in_backlog
      (** The performer the backlog names when routing runs. *)
  | Owner_at_event of string option
      (** The performer the event itself names: a Task move's, as the move
          committed it. [None] when it names none. *)

let prepare_trigger_step ~config ~now ~subject_owner ~needs enabled_patches =
  (* Preload all external workspace reads strictly outside the durable
     patchbay-state lock to avoid nested I/O or lock-order inversion. *)
  let rosters,require_membership,require_roster =
    preload_routing_rosters ~config ~patches:(if needs.needs_rosters then enabled_patches else []) in
  let goals =
    if needs.needs_goals then preload_goals ~config else Ok StringMap.empty
  in
  let approvals_clear =
    if needs.needs_approvals then preload_approvals_clear ~config else Ok false
  in
  let owner_of_subject =
    match subject_owner with
    | Owner_at_event owner ->
        (* One routing step asks only for the routed envelope's subject:
           every envelope it derives keeps that [subject_key]. *)
        fun ~subject_key:_ -> owner
    | Owner_in_backlog ->
        make_owner_of_subject
          ~task_owners:
            (if needs.needs_tasks then preload_task_owners ~config
             else Ok StringMap.empty)
  in
  let eval_gate = make_eval_gate ~require_roster ~rosters ~goals ~approvals_clear in
  fun state envelope ->
    Patchbay_engine.step_trigger ~require_membership ~require_roster
      ~patches:enabled_patches ~eval_gate ~rosters ~owner_of_subject ~now_unix:now state envelope

type routing_step =
  | Resolve_addon_ports of (string * string * string) list
  | Committed of Patchbay_engine.dispatched_effect list * Patchbay_engine.pending_delivery list * bool

(* A Join or a derived edge can select a port the incoming envelope does not
   name. Discover only the ports this step uses. Release the lock before
   loading any declarations or credentials, then rerun the pure decision on
   current state. Each extra pass resolves new ports from the fixed patch set. *)
let with_addon_plans ~config ~config_root step =
  let open Result.Syntax in
  let freeze known ((run_id, installation_id, action_id) as port) =
    let executor = match Lane_webhook_binding.plan_outbound ~config ~run_id ~installation_id ~action_id with
      | Ok (Lane_addon_runtime.Package_at_revision digest) -> Patchbay_engine.Package_action digest
      | Ok (Lane_addon_runtime.Host_webhook digest) -> Patchbay_engine.Webhook_action digest
      | Error _ -> Patchbay_engine.Unverified_action in
    (port, executor) :: known in
  let rec resolve plans =
    let* result = with_state_lock ~config_root (fun () -> step plans) in
    match result with
    | Committed (effects, rows, changed) -> Ok (effects, rows, changed)
    | Resolve_addon_ports missing -> resolve (List.fold_left freeze plans missing)
  in
  resolve []

let missing_addon_ports plans effects =
  let module E = Patchbay_engine in
  List.fold_left (fun missing -> function
    | E.Trigger_addon_act r ->
        let port = r.run_id, r.installation_id, r.action_id in
        if List.mem_assoc port plans || List.mem port missing then missing else port :: missing
    | E.Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _ | Quorum_understaffed _
    | Trigger_addon_refresh _ | Trigger_fusion_deliberate _ -> missing) [] effects

let stage_trigger ~config ~config_root ~enabled_patches ~now ~from_goal_ledger
    ~goal_input ~(queued_source : Patchbay_engine.pending_source option) ~deferred
    ~subject_owner (envelope : Patchbay_signal.trigger_envelope) =
  (* A queued source or producer checkpoint commits its routing decision even
     when no cable is installed. A later patch cannot receive a replay. *)
  match enabled_patches, queued_source with
  | [], None when not from_goal_ledger -> Ok ([], [], false)
  | [], _ | _ :: _, _ -> (
      let open Result.Syntax in
      let now = match now with Some t -> t | None -> Time_compat.now () in
      (* A legacy observation can be finite but outside the scheduler's
         range. Keep it readable. If it needs an impossible schedule, hold
         its exact sequence and still route independent sources. *)
      let* deadline_refusal = match queued_source with
        | None -> let+ () = check_observed_at now in State_malformed
        | Some _ -> Ok Routing_inputs_unavailable in
      let needs = preload_needs_of_patches enabled_patches in
      let step = prepare_trigger_step ~config ~now ~subject_owner ~needs enabled_patches in
      let module E = Patchbay_engine in
      with_addon_plans ~config ~config_root (fun plans ->
            let* prior = load_state_unlocked ~config_root in
            let loaded = prior in
            let* prior = match goal_input with
              | None -> Ok prior
              | Some input -> E.retain_goal_input prior ~event:envelope input
                  |> Result.map_error (refused State_malformed) in
            let pending = match queued_source with
              | None -> Some prior
              | Some source -> E.take_source ~deferred prior source.sequence in
            let replay =
              if from_goal_ledger then E.goal_replay prior envelope
              else E.New_event
            in
            match pending, replay with
            | _, E.Identity_conflict ->
                Error (refused State_malformed ("a different Goal event holds ID " ^ envelope.event_id))
            | _, E.Already_routed ->
                if prior == loaded then Ok (Committed ([], [], false))
                else let+ () = save_state_unlocked ~config_root (E.state_to_yojson prior) in Committed ([], [], true)
            | None, E.New_event -> Ok (Committed ([], [], false))
            | Some input, E.New_event ->
                let* routed, effects =
                  try Ok (step input envelope)
                  with Routing_input_unavailable detail -> Error (refused Routing_inputs_unavailable detail) in
                let missing = missing_addon_ports plans effects in
                if missing <> [] then Ok (Resolve_addon_ports missing) else
                let addon_executor_for ~run_id ~installation_id ~action_id =
                  match List.assoc_opt (run_id, installation_id, action_id) plans with
                  | Some executor -> executor
                  | None -> E.Unverified_action in
                (* Resolve private recipients before committing the Join slots
                   and the native delivery obligations. *)
                (match stage_deliveries ?goal_event:(if from_goal_ledger then Some envelope else None)
                         ~addon_executor_for ~deadline_refusal ~now routed effects with
                 | Error error when not from_goal_ledger && Option.is_none queued_source
                                    && (equal_emit_refusal error.refusal Webhook_input_unavailable
                                     || equal_emit_refusal error.refusal Keeper_recipient_unavailable) ->
                     let pending = E.enqueue_source loaded ~now ~owner:subject_owner envelope in
                     let+ () = save_state_unlocked ~config_root (E.state_to_yojson pending) in Committed ([], [], true)
                 | Error error -> Error error
                 | Ok (next, deliveries) ->
                     let next = match queued_source with
                       | Some _ -> E.note_terminal_source_routed next ~event:envelope ~deliveries
                       | None -> next in
                     let json = E.state_to_yojson next in
                     if json = E.state_to_yojson loaded then Ok (Committed (effects, deliveries, false))
                     else let+ () = save_state_unlocked ~config_root json in Committed (effects, deliveries, true))))

(* Ordinary triggers and passive ticks share delivery and notification
   outside the state lock. The scheduler handles active cable notifications
   once the outcome of intake is known. *)
let publish_routing ~config ~config_root ~enabled_patches = function
  | Ok ([], [], false) -> Ok []
  | (Ok _ | Error _) as step_res -> (
      let open Result.Syntax in
      let* effects, deliveries, changed = step_res in
      let routing_changed = enabled_patches <> [] && (changed || effects <> []) in
      let* () = offer_deliveries ~routing_changed ~config ~config_root deliveries in
      List.iter log_routing_effect effects;
      Ok effects)

let route_trigger ~(config : Workspace.config) ?now ?(from_goal_ledger=false) ?goal_input ?queued_source ?(deferred=[]) ~subject_owner
    (envelope : Patchbay_signal.trigger_envelope) :
    (Patchbay_engine.dispatched_effect list, emit_error) result =
  try
  let config_root = config_root_of config in
  let open Result.Syntax in
  let* enabled_patches = readable_patches ~config_root
    |> Result.map_error (fun error ->
        match queued_source with
        | Some (row : Patchbay_engine.pending_source)
          when row.order = Patchbay_engine.Requested_addon_output ->
            refused Addon_output_unavailable error.detail
        | Some _ | None ->
            if Patchbay_signal.is_native_terminal envelope
            then refused Terminal_routes_unavailable error.detail else error) in
  stage_trigger ~config ~config_root ~enabled_patches ~now ~from_goal_ledger
    ~goal_input ~queued_source ~deferred ~subject_owner envelope
  |> publish_routing ~config ~config_root ~enabled_patches
  with Routing_input_unavailable detail -> Error (refused Routing_inputs_unavailable detail)

let task_envelope ~goal_ids (row : Patchbay_task_input.committed) =
  let i = row.input in
  let event = Patchbay_producer.task_event ~event_id:i.event_id ~task_id:i.task_id
      ~work:i.work ~goal_ids ~revision_digest:i.revision_digest ~actor:i.actor in
  let causes = if row.changed then
    List.sort_uniq Stdlib.compare ({ Patchbay_signal.root_event_id=i.event_id;
       revision_digest=i.revision_digest; visits=[] } :: i.causes) else i.causes in
  { event with causes }

let receive_committed_task ~config (row:Patchbay_task_input.committed) =
  let open Result.Syntax in
  let config_root = config_root_of config in
  let* goal_ids = match row.input.goal_ids with
    | Known ids -> Ok ids
    | Awaiting_index -> Error (refused Task_input_unavailable
        ("Task Goal links have not been confirmed: " ^ row.input.task_id)) in
  let event = task_envelope ~goal_ids row in
  change_delivery ~config_root (fun st ->
    match Patchbay_engine.accept_task_input st row event with
    | Ok next -> next, Ok ()
    | Error detail -> st, Error (refused Task_input_unavailable detail))
  |> Result.join

let receive_webhook_source ~config (row:Lane_webhook_ingress_store.row) =
  let open Result.Syntax in
  let* event = Lane_webhook_ingress_store.envelope row |> Result.map_error (refused Webhook_input_unavailable) in
  change_delivery ~config_root:(config_root_of config) (fun state ->
    match Patchbay_engine.accept_webhook_source state ~previous:row.previous ~receipt:row.receipt
            ~observed_at:row.observed_at event with
    | Ok next -> next,Ok ()
    | Error detail -> state,Error (refused Webhook_input_unavailable detail))
  |> Result.join

let sync_webhook_sources ~config =
  Lane_webhook_ingress_store.drain ~config ~accept:(fun row ->
    receive_webhook_source ~config row |> Result.map_error emit_error_to_string)
  |> Result.map_error (refused Webhook_input_unavailable)

let sync_task_sources ~config =
  Workspace_patchbay_task_outbox.drain config ~accept:(fun row ->
      receive_committed_task ~config row |> Result.map_error emit_error_to_string)
  |> Result.map_error (refused Task_input_unavailable)

let resolve_board_sources ~config =
  let open Result.Syntax in
  let config_root = config_root_of config in
  let* snapshot = load_state_unlocked ~config_root in
  let witnesses = Patchbay_engine.board_witnesses snapshot in
  let resolutions = Board_dispatch.read_work ~base_path:config.Workspace.base_path witnesses in
  let settled = List.filter_map (fun (w, result) ->
      match result with
      | Ok Masc_board_handlers.Board_work.Confirmed -> Some (w, true)
      | Ok Rejected -> Some (w, false)
      | Ok Awaiting_confirmation -> None
      | Error detail ->
        Log.Keeper.warn "patchbay_runtime: pending Board source %s: %s" (Board_work_ref.event_id w) detail;
        None) resolutions in
  if settled = [] then Ok () else
    change_delivery ~config_root (fun state -> List.fold_left (fun st (w, confirmed) ->
        Patchbay_engine.resolve_board_witness st w ~confirmed) state settled, ())

let group_check_for_close ~(config : Workspace.config) ~profile_group (close : Patchbay_signal.trigger_envelope) =
  if not (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_turn_closed close.fact) then None
  else match close.actor with
    | Some keeper when String.equal keeper close.subject_key && close.source=Patchbay_first_class.Mod_keeper keeper ->
      let group =
        match Keeper_types_profile.load_keeper_declaration_for_base_path ~base_path:config.base_path keeper with
        | Ok declaration -> profile_group_slug declaration.declared_group
        | Error _ -> profile_group in
      (* A read failure can retain only the group this invocation actually loaded.
         Recovery determines its eligible recipients from the group's live roster. *)
      Option.bind group (fun group ->
        match Keeper_group_config.load_one ~config_root:(config_root_of config) ~id:group with
        | Ok None -> None
        | Ok (Some _) | Error _ -> Some {Patchbay_engine.close_id=close.event_id; keeper; group})
    | Some _ | None -> None

let available_group_rosters ~base_path ~config_root =
  try
    let admitted = match Runtime_account_access.keeper_access_environment () with
      | No_keeper_access -> None
      | Test_operator_access -> Some (fun _ -> true)
      | Multi_account_zone zone ->
          Result.to_option (Authz_zone.read zone)
          |> Option.map (fun trusted name ->
              admission_runs (Runtime_account_access.trusted_engine_keeper_admission trusted name)) in
    Option.bind admitted (fun admitted ->
        Option.map (rosters_for_profile_snapshot ~admitted ~base_path ~config_root)
          (Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path))
  with (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
    Log.Keeper.warn "patchbay_runtime: group roster read failed: %s" (Printexc.to_string exn);
    None

let evaluate_pending_idles ~config =
  let open Result.Syntax in
  let module E = Patchbay_engine in
  let config_root = config_root_of config in
  let* snapshot = load_state_unlocked ~config_root in
  let checks = E.pending_idle_checks snapshot in
  if checks = [] then Ok [] else
  let base_path = config.Workspace.base_path in
  match available_group_rosters ~base_path ~config_root with
  | None -> Ok []
  | Some (rosters, unreadable) ->
  let observations = List.filter_map (fun (row:E.pending_source) ->
    Option.map (fun check ->
        let roster, complete =
          match Keeper_group_config.load_one ~config_root ~id:check.E.group with
          | Ok None -> None, true
          | Error _ -> None, false
          | Ok (Some _) ->
              let roster = List.find_opt (fun (r : E.group_roster) ->
                  Patchbay_first_class.equal_slug r.group_id check.group) rosters in
              roster, unreadable = [] && Option.is_some roster
        in
        row,roster,complete) row.idle_check) checks in
  let* due, held = change_delivery ~config_root (fun state ->
    List.fold_left (fun ((st,(deliveries,held)) as prior) ((row:E.pending_source),roster,complete) ->
      let next,wake = E.decide_idle_check st ~expected:row ~roster ~complete in
      match wake with
      | None -> next,(deliveries,held)
      | Some wake ->
        (match stage_deliveries ~deadline_refusal:Routing_inputs_unavailable ~now:row.observed_at next [wake] with
         | Ok (staged,added) -> staged,(List.rev_append added deliveries,held)
         | Error error when equal_emit_refusal error.refusal Routing_inputs_unavailable ->
             (* The failed check, not the waiting item it tried to deliver,
                owns the observation time. Keep both in the original state. *)
             st,(deliveries,(row.envelope.event_id,error)::held)
         | Error _ -> prior)) (state,([],[])) observations) in
  (match offer_deliveries ~routing_changed:(due <> []) ~config ~config_root (List.rev due) with
   | Ok () -> ()
   | Error error -> Log.Keeper.warn "patchbay_runtime: idle member delivery remains pending: %s" (emit_error_to_string error));
  Ok held

type source_drain_report = { held : (string * emit_error) list }

(* A completed scan may retain individual sources. Only a failure to complete
   the pass is [Error]; native consumers can select their own source's hold. *)
let source_drain_result ?event_id report =
  let held = match event_id with
    | None -> Option.map snd (List.nth_opt report.held 0)
    | Some event_id -> List.assoc_opt event_id report.held in
  match held with None -> Ok () | Some error -> Error error

let drain_ready_sources ~config ~idle_holds_rev =
  let open Result.Syntax in
  let rec drain deferred held =
    let* snapshot = load_state_unlocked ~config_root:(config_root_of config) in
    match Patchbay_engine.first_ready_source ~deferred snapshot with
    | None -> Ok { held = List.rev held }
    | Some source ->
        match route_trigger ~config ~now:source.observed_at ~queued_source:source
            ~deferred ~subject_owner:source.owner source.envelope with
        | Ok _ -> drain deferred held
        | Error error when equal_emit_refusal error.refusal Routing_inputs_unavailable ->
            drain (source.sequence :: deferred) ((source.envelope.event_id, error) :: held)
        (* A Task can close a Join whose earlier slot supplied the private
           result. Staging has already inspected the resulting wake. Keep
           the same source and slots until its recipient can be resolved. *)
        | Error error when equal_emit_refusal error.refusal Webhook_input_unavailable
                        || equal_emit_refusal error.refusal Keeper_recipient_unavailable ->
            drain (source.sequence :: deferred) held
        | Error error when equal_emit_refusal error.refusal Terminal_routes_unavailable
               && source.order = Patchbay_engine.Independent_source
               && Patchbay_signal.is_native_terminal source.envelope ->
            drain (source.sequence :: deferred) held
        | Error error when equal_emit_refusal error.refusal Addon_output_unavailable
               && source.order = Patchbay_engine.Requested_addon_output ->
            drain (source.sequence :: deferred) held
        | Error error -> Error error in
  drain [] idle_holds_rev

let drain_sources_with ~config =
  let open Result.Syntax in
  let config_root = config_root_of config in
  let* snapshot = load_state_unlocked ~config_root in
  let witnesses = Patchbay_engine.measurement_witnesses snapshot in
  let confirmed, unavailable = Goal_measurement.resolve_work config witnesses in
  Option.iter (fun detail ->
    Log.Keeper.warn "patchbay_runtime: Goal measurement evidence remains pending: %s" detail) unavailable;
  let* () = match confirmed with
    | [] -> Ok ()
    | _ :: _ ->
        change_delivery ~config_root (fun state -> List.fold_left Patchbay_engine.settle_measurement state confirmed, ()) in
  let* () = resolve_board_sources ~config in
  let* idle_holds_rev = evaluate_pending_idles ~config in
  drain_ready_sources ~config ~idle_holds_rev

let drain_sources ~config =
  Result.bind (drain_sources_with ~config) (source_drain_result ?event_id:None)

(* Commit the private coordinates alongside the source, before routing can
   release a Join or defer delivery on unavailable recipient information. *)
let emit_for_addon_host ~config ~instance_id ~seq envelope =
  let open Result.Syntax in
  let observed_at = Time_compat.now () in
  let offer =
    let* () = change_delivery ~config_root:(config_root_of config) (fun state ->
      match Patchbay_engine.enqueue_addon_observation state ~instance_id ~sequence:seq ~observed_at envelope with
      | Ok next -> next,Ok ()
      | Error detail -> state,Error (refused Addon_output_unavailable detail)) |> Result.join in
    let* report = drain_sources_with ~config in
    source_drain_result ~event_id:envelope.event_id report in
  Result.map_error emit_error_to_string offer

let receive_terminal ~config ~subject_inputs event =
  let open Result.Syntax in
  let config_root = config_root_of config in
  let result =
    let* previous = with_state_lock ~config_root (fun () ->
      let* prior = load_state_unlocked ~config_root in
      let* next = Patchbay_engine.retain_terminal_source ~subject_inputs prior ~now:(Time_compat.now ()) event
        |> Result.map_error (refused State_malformed) in
      let+ () = if next == prior then Ok ()
        else save_state_unlocked ~config_root (Patchbay_engine.state_to_yojson next) in
      Patchbay_engine.terminal_source_deliveries prior ~event_id:event.event_id) in
    let* report = drain_sources_with ~config in
    let* () = source_drain_result ~event_id:event.Patchbay_signal.event_id report in
    (* The routing pass offers every new delivery. Only an earlier pass can
       have outstanding receivers that the current producer must reoffer. *)
    let* () = offer_deliveries ~config ~config_root previous in
    let+ state = load_state_unlocked ~config_root in
    Patchbay_engine.terminal_source_ready state ~event_id:event.event_id in
  Result.map_error emit_error_to_string result

let forget_terminal ~config ~event_id =
  change_delivery ~config_root:(config_root_of config) (fun state ->
    Patchbay_engine.forget_terminal_source state ~event_id, ())
  |> Result.map_error emit_error_to_string

let reconcile_waiting_groups ~(config : Workspace.config) ~now ?idle_group () =
  let open Result.Syntax in
  let config_root = config_root_of config in
  let* observed = load_state_unlocked ~config_root in
  if not (Patchbay_engine.has_pending_group_inputs observed) then Ok false else
  match available_group_rosters ~base_path:config.base_path ~config_root with
  | None -> Ok false
  | Some (rosters, unreadable_members) ->
      change_delivery ~config_root (fun state ->
          let next = Patchbay_engine.reconcile_group_inboxes ~observed ~rosters ~unreadable_members
              ?idle_group ~now state in
          next, next != state)

let code_source_recovery = Atomic.make (fun ~config:(_ : Workspace.config) -> ())
let install_code_source_recovery recover = Atomic.set code_source_recovery recover

let sync_requested_outputs ~config ?instance_id () =
  let open Result.Syntax in
  let store = Lane_addon_store.of_config config and config_root = config_root_of config in
  let refused_output = refused Addon_output_unavailable in
  let transfer instance (row:Lane_addon_output_source.t) =
    let* prior = load_state_unlocked ~config_root in
    let digest = sha256_hex_parts [instance; Yojson.Safe.to_string (Lane_addon_output_source.to_yojson row)] in
    let* () = match Patchbay_engine.addon_observation_checkpoint prior ~instance_id:instance with
      | Some (seq, _) when seq > row.sequence -> Ok ()
      | Some (seq, original) when seq=row.sequence ->
          if original=digest then Ok () else Error (refused_output "the committed Lane output request changed")
      | None | Some _ ->
          let* events = Patchbay_addon_host.requested_outputs ~config ~instance_id:instance row
            |> Result.map_error refused_output in
          change_delivery ~config_root (fun live ->
            match Patchbay_engine.accept_addon_observation live ~instance_id:instance ~previous:row.previous
              ~sequence:row.sequence ~digest ~observed_at:row.observed_at events with
            | Ok next -> next,Ok ()
            | Error detail -> live,Error (refused_output detail)) |> Result.join in
    Lane_addon_runtime.acknowledge_output_requests ~config ~instance_id:instance ~through:row.sequence;
    Ok () in
  let* bindings = (match instance_id with
    | Some id -> Lane_addon_store.read_binding store ~instance_id:id
    | None -> Lane_addon_store.read_bindings store) |> Result.map_error refused_output in
  let process binding =
    let* instance,rows = Lane_addon_output_source.of_binding binding |> Result.map_error refused_output in
    List.fold_left (fun prior row -> let* () = prior in transfer instance row) (Ok ()) rows in
  let first_error = match bindings.unreadable with [] -> Ok () | fault::_ -> Error (refused_output fault.detail) in
  List.fold_left (fun collected binding ->
    let result = process binding in match collected with Error _ -> collected | Ok () -> result)
    first_error bindings.readable

let retry_pending_deliveries ~config =
  (Atomic.get code_source_recovery) ~config;
  Patchbay_addon_host.retry_publications ~config;
  let open Result.Syntax in
  let task_transfer = sync_task_sources ~config in
  let webhook_transfer = sync_webhook_sources ~config in
  let requested_outputs = sync_requested_outputs ~config () in
  let* _ = reconcile_waiting_groups ~config ~now:(Time_compat.now ()) () in
  let source_drain = drain_sources ~config in
  let config_root = config_root_of config in
  let* snapshot = load_state_unlocked ~config_root in
  let* () = offer_deliveries ~config ~config_root
      (Patchbay_engine.pending_deliveries snapshot) in
  let* completed = load_state_unlocked ~config_root in
  acknowledge_terminal_sources ~config (Patchbay_engine.ready_terminal_sources completed);
  let* () = task_transfer in
  let* () = webhook_transfer in
  let* () = requested_outputs in
  source_drain

let emit_goal_row ~config ~now ?goal_input envelope =
  route_trigger ~config ~now ~from_goal_ledger:true ?goal_input ~subject_owner:Owner_in_backlog envelope

let emit_trigger ~config ?now envelope =
  route_trigger ~config ?now ~subject_owner:Owner_in_backlog envelope

type schedule_pass = Preview | Claimed
type schedule_tick = {
  decision : Patchbay_engine.schedule_decision;
  newly_routed : bool;
}

let emit_schedule_tick ~config ~pass ~now ~due_at ~schedule_id ~occurrence_id ~keeper_name
    ~message ~needs_reply =
  let open Result.Syntax in
  let module E = Patchbay_engine in
  let config_root = config_root_of config in
  let check = function
    | E.Tick_only -> Ok ()
    | Wake_scheduled_keeper row -> check_window ~start:due_at row.wake_at in
  let decision state =
    let saved = E.schedule_decision state ~schedule_id ~occurrence_id in
    let+ () = match saved with None -> Ok () | Some decision -> check decision in
    saved in
  let route () =
    let* () = check_observed_at now in
    let* _ = Schedule_domain.valid_unix_seconds "due_at" due_at |> Result.map_error (refused State_malformed) in
    let* snapshot = load_state_unlocked ~config_root in
    let* saved = decision snapshot in
    match saved with
    | Some decision -> Ok { decision; newly_routed = false }
    | None ->
        let* patches = readable_patches ~config_root in
        let needs = schedule_needs ~schedule_id ~keeper_name patches in
        let step = prepare_trigger_step ~config ~now ~subject_owner:Owner_in_backlog ~needs patches in
        let event = Patchbay_producer.envelope
            (Schedule_due { schedule_id; occurrence_id; keeper_name; message }) in
        let plan state =
          let routed, effects = step state event in
          let* selected, passive =
            E.scheduled_inbox ~due_for:(due_for ~now:due_at) ~keeper_name ~needs_reply effects
            |> Result.map_error (refused Keeper_recipient_unavailable) in
          let+ () = check selected in
          routed, selected, passive
        in
        match pass with
        | Preview ->
            let+ _, decision, _ = plan snapshot in
            { decision; newly_routed = false }
        | Claimed ->
            let* tick, passive, deliveries = with_state_lock ~config_root (fun () ->
              let* state = load_state_unlocked ~config_root in
              let* saved = decision state in
              match saved with
              | Some decision -> Ok ({ decision; newly_routed = false }, [], [])
              | None ->
                  let* routed, selected, passive = plan state in
                  let* staged, deliveries = stage_deliveries ~now routed passive in
                  let next = E.note_schedule_routed staged ~schedule_id ~occurrence_id selected in
                  let+ () = save_state_unlocked ~config_root (E.state_to_yojson next) in
                  { decision = selected; newly_routed = true }, passive, deliveries) in
            (* An unmatched tick only freezes the occurrence against rewiring.
               No cable fired and the rack has no delivery to read. *)
            let+ _ = publish_routing ~config ~config_root ~enabled_patches:patches
                (Ok (passive, deliveries, deliveries <> [])) in
            tick
  in
  (try route () with
   | Routing_input_unavailable detail -> Error (refused Routing_inputs_unavailable detail))
  |> Result.map_error emit_error_to_string

let group_all_members_idle ~base_path ~config_root ~group_id =
  let rosters = load_rosters ~base_path ~config_root in
  match
    List.find_opt
      (fun (r : Patchbay_engine.group_roster) ->
        Patchbay_first_class.equal_slug r.group_id group_id)
      rosters
  with
  | None -> false
  | Some r ->
      r.members <> []
      && List.for_all
           (fun (_, st) ->
             match st with
             | Patchbay_engine.Member_idle -> true
             | Patchbay_engine.Member_busy -> false)
           r.members

(* Workers are only wakeups. Restart reads the ordered source obligations from
   engine state. Several workers can select the same head; only its sequence
   can commit its routing decision and remove it. *)
let report_source_error ~label = function
  | Ok () -> ()
  | Error error -> Log.Keeper.warn "patchbay_runtime: %s: %s" label (emit_error_to_string error)

let drain_sources_report ~config =
  drain_sources ~config |> report_source_error ~label:"drain pending sources"

let source_workers = Hashtbl.create 0
let source_workers_mutex = Stdlib.Mutex.create ()

let schedule_source_drain ~(config : Workspace.config) =
  let start sw spawn =
    let key = config.base_path in
    let generation = ref false in
    let registered = Stdlib.Mutex.protect source_workers_mutex (fun () ->
      match Hashtbl.find_opt source_workers key with
      | Some (active, again) when active == sw -> again := true; false
      | None | Some _ -> Hashtbl.replace source_workers key (sw, generation); true) in
    let release () = Stdlib.Mutex.protect source_workers_mutex (fun () ->
      match Hashtbl.find_opt source_workers key with
      | Some (_, ours) when ours == generation -> Hashtbl.remove source_workers key
      | Some _ | None -> ()) in
    let rec work () =
      let result = drain_sources_with ~config in
      (match result with
       | Error error -> report_source_error ~label:"drain pending sources" (Error error)
       | Ok report -> List.iter (fun (event_id, error) ->
           report_source_error ~label:("held source " ^ event_id) (Error error)) report.held);
      let again = Stdlib.Mutex.protect source_workers_mutex (fun () ->
        match Hashtbl.find_opt source_workers key with
        | Some (_, ours) when ours == generation ->
            if !ours && Result.is_ok result then (ours := false; true)
            else (Hashtbl.remove source_workers key; false)
        | None | Some _ -> false) in
      if again then work () in
    if registered then
      match spawn (fun () -> Fun.protect ~finally:release (fun () -> Eio.Fiber.yield (); work ())) with
      | () -> ()
      | exception Eio.Cancel.Cancelled _ -> release ()
      | exception exn -> release (); Log.Keeper.warn "patchbay source worker: %s" (Printexc.to_string exn) in
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> start sw (fun f -> Eio.Fiber.fork ~sw f)
  | None ->
      match Eio_context.get_root_switch_opt (), Eio_context.owner_post () with
      | Some sw, Some post -> start sw post
      | Some _, None -> ()
      | None, _ -> drain_sources_report ~config

let offer_webhook_sources ~config =
  let result = sync_webhook_sources ~config in
  schedule_source_drain ~config;
  result

let persist_source ~config ?now ?idle_check ?required_task ?(required_measurements=[]) ?(required_board=[]) ?code_turn_ref ?(owner=Owner_in_backlog) envelope =
  let config_root = config_root_of config in
  let now = Option.value ~default:(Time_compat.now ()) now in
  if patches_known_absent ~config_root then Ok false else
  let open Result.Syntax in
  let* () = check_observed_at now in
  let order = match required_task with
    | None -> Patchbay_engine.Independent_source
    | Some sequence ->
        (* A temporarily unavailable Task store parks this dependent source
           in the engine. An unrelated source can still be admitted. *)
        (match sync_task_sources ~config with Ok () -> () | Error e -> report_source_error ~label:"Task source" (Error e));
        Patchbay_engine.Follows_task sequence in
  change_delivery ~config_root (fun st ->
      let st = Patchbay_engine.enqueue_source ~required_measurements ~required_board ~order ?code_turn_ref st ~now ~owner envelope in
      let st = Option.fold ~none:st ~some:(fun check -> Patchbay_engine.enqueue_idle_check st check ~now ~order
          ~required_board ~required_measurements ~code_turn_ref envelope) idle_check in
      st, true)

let emit_ordered ~config ~label ~defer ?now ?required_task ?required_measurements ?required_board ?code_turn_ref ?owner envelope =
  match persist_source ~config ?now ?required_task ?required_measurements ?required_board ?code_turn_ref ?owner envelope with
  | Ok true -> if defer then schedule_source_drain ~config else drain_sources_report ~config
  | Ok false -> ()
  | Error error -> report_source_error ~label (Error error)

let on_group_membership_changed ~config =
  match reconcile_waiting_groups ~config ~now:(Time_compat.now ()) () with
  (* A newly eligible member can take a saved close's item even when no
     exhausted item was retired by reconciliation. *)
  | Ok _ -> drain_sources_report ~config
  | Error error -> report_source_error ~label:"group membership" (Error error)

let observe_idle ~(config : Workspace.config) ?now ?required_task ?required_measurements ?required_board ~causes ~announce_idle ~keeper_name () : unit =
  let now = match now with Some t -> t | None -> Time_compat.now () in
  let base_path = config.base_path in
  let config_root = config_root_of config in
  let group_table, _ = load_group_table ~config_root in
  let snap = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  match Keeper_types_profile.snapshot_keeper_declaration snap keeper_name with
  | Error _ -> ()
  | Ok (_ : Keeper_types_profile.keeper_declaration)
    when not (engine_runs keeper_name) ->
      (* A Keeper the engine does not start now takes nothing: one whose owner
         was disabled during its turn, or any Keeper while the zone is
         uncertain. An item it took from the inbox would wake a turn the
         engine refuses, so the item stays for a member that runs. *)
      ()
  | Ok (decl : Keeper_types_profile.keeper_declaration) -> (
      match
        Keeper_group_config.resolve_membership ~groups:group_table
          ~raw_group:decl.declared_group
      with
      | Keeper_group_config.Member group -> (
          (match reconcile_waiting_groups ~config ~now ~idle_group:group.id () with
          | Ok true -> drain_sources_report ~config
          | Ok false -> ()
          | Error error -> report_source_error ~label:"group idle reconciliation" (Error error));
          let drain_res =
            with_state_lock ~config_root (fun () ->
                match load_state_unlocked ~config_root with
                | Error _ as err -> err
                | Ok prev_state -> (
                    let next_state, effect_opt =
                      Patchbay_engine.drain_group_on_member_idle
                        ~group_id:group.id ~keeper_name ~now_unix:now prev_state
                    in
                    let inbox_empty =
                      Patchbay_engine.group_inbox next_state ~group_id:group.id
                      = []
                    in
                    match effect_opt with
                    | None -> Ok (None, inbox_empty)
                    | Some eff ->
                        let open Result.Syntax in
                        let* staged, deliveries = stage_deliveries ~now next_state [eff] in
                        let+ () = save_state_unlocked ~config_root (Patchbay_engine.state_to_yojson staged) in
                        Some deliveries, inbox_empty))
          in
          match drain_res with
          | Ok (None, inbox_empty) ->
              if
                announce_idle && inbox_empty
                && group_all_members_idle ~base_path ~config_root
                     ~group_id:group.id
              then
                let envelope =
                  Patchbay_producer.envelope
                    (Patchbay_producer.Group_all_idle
                       {
                         event_id = next_event_id ~prefix:"idle";
                         group_id = group.id;
                       })
                in
                emit_ordered ~label:"group_all_idle" ~config ~now ?required_task ?required_measurements ?required_board ~defer:false { envelope with causes }
          | Ok (Some deliveries, _) ->
              (match offer_deliveries ~routing_changed:true ~config ~config_root deliveries with
               | Ok () -> ()
               | Error error -> Log.Keeper.warn "patchbay_runtime: group delivery remains pending: %s" (emit_error_to_string error))
          | Error error ->
              Log.Keeper.warn
                "patchbay_runtime: on_keeper_idle failed keeper=%s: %s"
                keeper_name (emit_error_to_string error))
      | Keeper_group_config.No_group
      | Keeper_group_config.Missing_group _
      | Keeper_group_config.Invalid_group_reference _
      | Keeper_group_config.Unreadable_group _ ->
          ())

let on_keeper_idle ~config ?now ?(causes = []) ~keeper_name () =
  observe_idle ~config ?now ~causes ~announce_idle:true ~keeper_name ()

(* ------------------------------------------------------------------------- *)
(* Lifecycle hook wiring                                                     *)
(* ------------------------------------------------------------------------- *)

(* A failed primary read has no authority to answer “no Goal”. The Task can
   commit and the outbox will retry the unresolved lookup before admission. *)
let task_links config ~task_id =
  match Workspace_goal_index.task_goals_authoritative_r config ~task_id with
  | Ok ids -> Patchbay_task_input.Known ids
  | Error reason ->
      Log.Keeper.warn "patchbay_runtime: Goal links pending task=%s: %s" task_id reason;
      Patchbay_task_input.Awaiting_index

let prepare_patchbay_task_source config observation =
  if patches_known_absent ~config_root:(config_root_of config) then None
  else
    let module Input = Patchbay_task_input in
    let actor = function
      | Some name when String.trim name <> "" -> Some name
      | Some _ | None -> None in
    let prepare ~event_id ~task_id ~work ~actor ~owner ~goal_ids ~revision_digest ~details ~started =
      let input : Input.intent =
        { event_id; observed_at=Time_compat.now (); task_id; work; actor; owner; goal_ids;
          revision_digest; canonical_details=Some (Yojson.Safe.to_string details);
          causes=Option.fold ~none:[] ~some:turn_roots started;
          turn_ref=Option.map (fun s -> Ids.Turn_ref.to_string s.turn) started } in
      Some (input, (fun (row : Input.committed) ->
        Option.iter (fun s ->
          Atomic.set s.task_barrier (Some row.sequence);
          if row.changed then record_turn_progress s ~event_id ~revision_digest) started)) in
    match observation with
    | Workspace_hooks.Transition (Task_moved m as move) ->
        let actor = actor (Some m.agent_name) in
        let started = Option.bind (Option.bind actor scope_for) (fun scope -> Atomic.get scope.current) in
        let details = Workspace_task_observation.details_json move in
        let revision_digest = task_transition_revision_digest ~task_id:m.task_id
            ~action_tag:(Masc_domain.task_action_to_string m.action) ~details in
        prepare ~event_id:(next_event_id ~prefix:"task") ~task_id:m.task_id
          ~work:(Input.move m.action) ~actor ~owner:(Masc_domain.task_performer_of_status m.to_status)
          ~goal_ids:(task_links config ~task_id:m.task_id) ~revision_digest
          ~details:(Patchbay_revision.canonicalize_json_for_digest details) ~started
    | Creation {task; goal_id} ->
        let details = `Assoc [
          "task_id", `String task.id; "title", `String task.title;
          "priority", `Int task.priority; "created_by", Json_util.string_opt_to_json task.created_by;
          "goal_id", Json_util.string_opt_to_json goal_id;
          "predecessor_task_id", Json_util.string_opt_to_json task.predecessor_task_id ] in
        prepare ~event_id:(next_event_id ~prefix:"task") ~task_id:task.id
          ~work:Created ~actor:(actor task.created_by) ~owner:None
          ~goal_ids:(Known (Option.to_list goal_id))
          ~revision_digest:(Patchbay_revision.task_created_revision_digest ~task_id:task.id)
          ~details ~started:None
    | Decision {task_id; producer; verification_id; authority; verdict; details} ->
        let work = match verdict with
          | Masc_domain.Verdict_approved -> Input.Approved producer
          | Verdict_rejected _ -> Input.Rejected producer in
        prepare ~event_id:verification_id ~task_id ~work
          ~actor:(Some (Masc_domain.completion_authority_actor authority)) ~owner:(Some producer)
          ~goal_ids:(task_links config ~task_id) ~revision_digest:verification_id ~details ~started:None

let current_keeper_safe () =
  try Dispatch_caller.current_keeper () with Effect.Unhandled _ -> None

let tool_has_subscriber ~(config : Workspace.config) envelope =
  try
    match readable_patches ~config_root:(config_root_of config) with
    | Error _ -> true
    | Ok [] -> false
    | Ok (_ :: _ as patches) ->
        let rosters,require_membership,require_roster = preload_routing_rosters ~config ~patches in
        let needs = preload_needs_of_patches patches in
        let goals = if needs.needs_goals then preload_goals ~config else Ok StringMap.empty in
        let approvals_clear = if needs.needs_approvals then preload_approvals_clear ~config else Ok false in
        let eval_gate = make_eval_gate ~require_roster ~rosters ~goals ~approvals_clear in
        Patchbay_engine.has_matching_source ~require_membership ~patches ~eval_gate ~rosters envelope
  with Routing_input_unavailable _ -> true

let dispatch_tool_envelope ~config (envelope : Patchbay_signal.trigger_envelope) =
  let now = Time_compat.now () in
  let required_measurements = Option.bind (Option.bind envelope.actor scope_for) (fun scope ->
    Option.map required_measurement_work (Atomic.get scope.current)) in
  let required_board = Option.bind (Option.bind envelope.actor scope_for) (fun scope ->
    Option.map required_board_work (Atomic.get scope.current)) in
  let required_task = Option.bind (Option.bind envelope.actor scope_for) (fun scope ->
    Option.bind (Atomic.get scope.current) required_task_revision) in
  let sampler = match Option.bind envelope.actor scope_for with
    | Some scope ->
        (match Atomic.get scope.current with
         | Some started when started.active_cable && not (turn_has_committed_progress started) ->
             Atomic.get started.tool_source_observer
         | Some _ | None -> None)
    | None -> None in
  let route = match sampler with
    | Some sample when tool_has_subscriber ~config envelope -> sample ~observed_at:now envelope
    | Some _ | None -> Admit_tool_source envelope in
  match route with
  | Tool_source_awaiting_evidence -> ()
  | Admit_tool_source accepted -> emit_ordered ~config ~now ?required_task ?required_measurements ?required_board ~label:"tool_dispatch" ~defer:true accepted
  | Admit_code_tool_source {turn_ref; event} ->
      emit_ordered ~config ~now ?required_task ?required_measurements ?required_board ~code_turn_ref:turn_ref ~label:"tool_dispatch" ~defer:true event

let observe_lane_tool_success observer_id ~config ~keeper_name ~tool_name content =
  match Json_util.assoc_member_opt "patchbay_subject" content with
  | Some (`String subject)
    when String.length subject = 64
         && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) subject ->
      let attempt =
        match Json_util.assoc_member_opt "patchbay_retry" content with
        | Some (`Bool true) -> next_event_id ~prefix:"act"
        | _ -> "initial"
      in
      let actor = Some keeper_name in
      let envelope =
        Patchbay_producer.envelope
          (Tool_settled
             { event_id = "addon-tool-" ^ tool_name ^ "-" ^ subject ^ "-" ^ attempt
             ; tool_name
             ; outcome = Succeeded
             ; actor
             })
      in
      dispatch_tool_envelope ~config
        { envelope with subject_key = subject; causes = actor_roots actor };
      Some observer_id
  | _ -> None

let observe_tool_dispatch outcome result =
  match (outcome, result) with
  | Dispatch_outcome.No_handler, _ | Dispatch_outcome.Handled, None -> ()
  | Dispatch_outcome.Handled, Some r -> (
      match Atomic.get active_config with
      | None -> ()
      | Some config -> (
          let tool_name = Tool_result.tool_name r in
          (* Do not collapse Tool_result.Deferred into Tool_succeeded
             (lib/tool_types/tool_result.mli: deferred calls have not settled). *)
          let outcome_opt =
            match r with
            | Tool_result.Completed _ -> Some Patchbay_producer.Succeeded
            | Tool_result.Deferred _ -> None
            | Tool_result.Failed _ -> Some Patchbay_producer.Failed
          in
          match outcome_opt with
          | None -> ()
          | Some outcome ->
              let actor = current_keeper_safe () in
              let event_id = next_event_id ~prefix:"tool" in
              Patchbay_producer.Tool_settled
                { event_id; tool_name; outcome; actor }
              |> Patchbay_producer.envelope
              |> (fun envelope -> { envelope with Patchbay_signal.causes = actor_roots actor })
              |> dispatch_tool_envelope ~config))

let rec chain_atomic_hook cell wrap =
  let prev = Atomic.get cell in
  if not (Atomic.compare_and_set cell prev (wrap prev)) then
    chain_atomic_hook cell wrap

let register_active_config (config : Workspace.config) =
  Atomic.set active_config (Some config)

let active_config_for ~base_path =
  match Atomic.get active_config with
  | Some cfg when String.equal cfg.base_path base_path -> Some cfg
  | Some _ | None -> None

(* The Lane add-on runtime calls its observers on the worker's own fiber, so
   the work runs on a fiber of the server instead, which yields first to let
   the worker go on. With no server switch nothing runs. *)
let fork_for_addon ~base_path (work : Workspace.config -> unit) =
  match
    (active_config_for ~base_path, Eio_context.get_owner_root_switch_opt ())
  with
  | Some config, Some sw -> (
      try
        Eio.Switch.check sw;
        Eio.Fiber.fork ~sw (fun () ->
            Eio.Fiber.yield ();
            work config)
      with Eio.Cancel.Cancelled _ -> ())
  | Some _, None | None, Some _ | None, None -> ()

(* The callback speeds up the ordinary receipt reconciliation in
   [retry_pending_deliveries]. Startup restores it from the same ledger. *)
let on_addon_action_settled ~base_path ~instance_id:_ ~request_id ~requester =
  if String.equal requester Patchbay_addon_host.requester then
    fork_for_addon ~base_path (fun config ->
        Patchbay_addon_host.settle ~config
          ~request_id)

(* The outputs some enabled patch draws a cable from. This is the source side
   of the engine's own match, without the cable's filter and gate, so an output
   left out here would have routed nowhere. An add-on commits far more often
   than a patch listens, and a routing pass takes the state lock. *)
let cabled_addon_outputs ~(config : Workspace.config) ~run_id ~installation_id
    output_ids =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  match readable_patches ~config_root:(config_root_of config) with
  | Error _ -> output_ids
  | Ok patches ->
  let listens output_id =
    let fact = Patchbay_signal.Addon_output_committed { output_id } in
    List.exists
      (fun (patch : Patchbay_toml.patch_doc) ->
        patch.enabled
        && List.exists
             (fun (cable : Patchbay_signal.cable) ->
               Patchbay_first_class.equal_module_addr cable.from_jack.owner
                 owner
               && Patchbay_signal.out_port_matches_fact cable.from_jack.port
                    fact)
             patch.cables)
      patches
  in
  List.filter listens output_ids

let on_addon_observation_committed ~base_path ~run_id ~installation_id
    ~instance_id ~seq ~output_ids =
  fork_for_addon ~base_path (fun config ->
      match cabled_addon_outputs ~config ~run_id ~installation_id output_ids with
      | [] -> ()
      | _ :: _ as output_ids ->
          Patchbay_addon_host.publish_outputs
            ~emit:(emit_for_addon_host ~config ~instance_id ~seq) ~run_id ~installation_id
            ~instance_id ~seq ~output_ids)

let resume_requested_outputs ~config ?instance_id () =
  let progress = sync_requested_outputs ~config ?instance_id () in
  drain_sources_report ~config;
  report_source_error ~label:"committed Lane output remains pending" progress

let on_output_request_committed ~base_path ~instance_id =
  fork_for_addon ~base_path (fun config -> resume_requested_outputs ~config ~instance_id ())

let output_request_accepted ~base_path ~instance_id ~sequence =
  match active_config_for ~base_path with
  | None -> false
  | Some config ->
      match load_state_unlocked ~config_root:(config_root_of config) with
      | Error _ -> false
      | Ok st -> Option.fold ~none:false ~some:(fun (through,_) -> through >= sequence)
          (Patchbay_engine.addon_observation_checkpoint st ~instance_id)

let recover_addon_acts ~(config : Workspace.config) =
  Patchbay_addon_host.recover ~config;
  resume_requested_outputs ~config ()

(* Post-commit notifications only wake the drainer. No notification can
   mint a second occurrence or replace the original producer and Goal links. *)
let publish_task_sources config =
  (* A missing link snapshot can hold a transition while an independent
     creation is already in engine custody. Route every accepted source. *)
  sync_task_sources ~config |> report_source_error ~label:"committed Task source remains pending";
  drain_sources_report ~config

let chain_task_publication prev config observation =
  let published = prev config observation in
  fun () ->
    published ();
    publish_task_sources config

let chain_task_created prev config ~created_by ~task_id ~goal_id =
  prev config ~created_by ~task_id ~goal_id;
  publish_task_sources config

let chain_verification_verdict prev config ~task_id ~producer ~authority
    ~verification_id ~decision =
  prev config ~task_id ~producer ~authority ~verification_id ~decision;
  publish_task_sources config

let install () =
  if Atomic.compare_and_set installed false true then begin
    Patchbay_addon_host.install_terminal_receiver ~receive:receive_terminal ~forget:forget_terminal
      ~after_release:acknowledge_ready_terminal;
    Patchbay_fusion_host.install_terminal_receiver ~receive:receive_terminal ~forget:forget_terminal
      ~after_release:acknowledge_ready_terminal;
    Atomic.set Workspace_hooks.prepare_patchbay_task_source_fn prepare_patchbay_task_source;
    chain_atomic_hook Workspace_hooks.prepare_task_publication_fn chain_task_publication;
    chain_atomic_hook Workspace_hooks.observe_task_created_fn chain_task_created;
    chain_atomic_hook Workspace_hooks.verification_notify_verdict_fn
      chain_verification_verdict;
    Goal_measurement.set_turn_capture capture_measurement_turn;
    Goal_measurement.set_work_observer observe_measurement_work;
    Board_dispatch.set_work_capture capture_board_work;
    Board_dispatch.set_work_resolution_observer note_board_resolution;
    Board_dispatch.set_content_creation_observer observe_board_creation;
    let observer_id = Tool_dispatch.register_identified_observer observe_tool_dispatch in
    Keeper_lane_addon_runtime.install_success_observer (observe_lane_tool_success observer_id);
    Lane_addon_runtime.install_action_settled_observer on_addon_action_settled;
    Lane_addon_runtime.install_output_request_observer ~committed:on_output_request_committed ~accepted:output_request_accepted;
    Lane_addon_runtime.install_observation_committed_observer
      on_addon_observation_committed
  end

type closed_turn = { observed_at : float; event : Patchbay_signal.trigger_envelope; profile_group : Patchbay_first_class.slug option; required_task : int option; required_board : Board_work_ref.t list; required_measurements : Patchbay_causes.Measurement.t list }
type close_route = Closure_admitted of closed_turn | Closure_awaiting_source

let prepare_turn_closure ~now ~keeper_name ~started =
  let event_id = match started with
    | Some s -> Ids.Turn_ref.to_string s.turn
    | None -> next_event_id ~prefix:"turn" in
  let causes = match started with
    | Some turn -> turn_roots turn
    | None -> Option.fold ~none:[] ~some:(fun scope -> scope.before_prompt) (scope_for keeper_name) in
  let event = Patchbay_producer.envelope (Keeper_turn_closed { event_id; keeper_name }) in
  let profile_group = match started with Some s -> s.admitted_group | None -> invocation_group keeper_name in
  { observed_at = now; event = { event with causes }; profile_group; required_task = Option.bind started required_task_revision;
    required_board = Option.fold ~none:[] ~some:required_board_work started;
    required_measurements = Option.fold ~none:[] ~some:required_measurement_work started }

let admit_turn_closure ~config ?code_turn_ref closed =
  let open Result.Syntax in
  let idle_check = group_check_for_close ~config ~profile_group:closed.profile_group closed.event in
  let+ committed = persist_source ~config ~now:closed.observed_at ?idle_check ?required_task:closed.required_task ~required_measurements:closed.required_measurements ~required_board:closed.required_board ?code_turn_ref closed.event in
  if committed then schedule_source_drain ~config

let on_keeper_turn_finished_with ~(config : Workspace.config) ~keeper_name ~started ~outcome ~publish =
  (if Atomic.get installed then
     match active_config_for ~base_path:config.base_path, Eio_context.get_root_switch_opt () with
     | Some _, Some _ ->
         let closed = prepare_turn_closure ~now:(Time_compat.now ()) ~keeper_name ~started in
         let _ : close_route = Eio.Cancel.protect (fun () -> publish closed) in ()
     | None, _ | Some _, None -> ());
  (* Settle on the turn's own fiber, with the config its first request read
     the carry file with. The Keeper's next turn starts only after this one
     returns, so it reads the file with these receipts marked. A settle cut
     off by cancellation leaves them pending, as a restart does. *)
  match started with
  | None -> ()
  | Some { carried; _ } -> (
      match
        Cancel_safe.protect
          ~on_exn:(fun exn -> Error (Printexc.to_string exn))
          (fun () ->
            settle_carry ~config ~keeper_name ~outcome ~carried
              ~now:(Time_compat.now ()))
      with
      | Ok () -> ()
      | Error detail ->
          Log.Keeper.warn "patchbay_runtime: carry settle failed keeper=%s: %s"
            keeper_name detail)

let on_keeper_turn_finished ~config ~keeper_name ~started ~outcome =
  on_keeper_turn_finished_with ~config ~keeper_name ~started ~outcome ~publish:(fun closed ->
    match admit_turn_closure ~config closed with
    | Ok () -> Closure_admitted closed
    | Error error ->
        report_source_error ~label:"turn_closed" (Error error);
        Closure_awaiting_source)


type code_source_resolution =
  | Code_proven_empty
  | Code_produced of Patchbay_signal.causal_root list
  | Code_waiting of Patchbay_code_obligation.unresolved list
  | Code_unattestable of Patchbay_code_obligation.unresolved list

let park_code_source ~config closed source =
  let open Result.Syntax in
  let* () = check_observed_at closed.observed_at in
  let idle_check = group_check_for_close ~config ~profile_group:closed.profile_group closed.event in
  let+ () = change_delivery ~config_root:(config_root_of config) (fun state ->
    let row : Patchbay_engine.pending_code_source = {
      source_event_id=closed.event.event_id; required_task=closed.required_task; required_board=closed.required_board;
      required_measurements=closed.required_measurements; observed_at=closed.observed_at; envelope=closed.event; source } in
    let already_parked = Option.is_some (Patchbay_engine.find_code_source state ~source_event_id:row.source_event_id) in
    let state = Patchbay_engine.park_code_source state row in
    let order = Option.fold ~none:Patchbay_engine.Independent_source ~some:(fun n -> Patchbay_engine.Follows_task n) closed.required_task in
    let state = if already_parked then state else Option.fold ~none:state ~some:(fun check ->
      Patchbay_engine.enqueue_idle_check state check ~now:closed.observed_at ~order
        ~required_board:closed.required_board ~required_measurements:closed.required_measurements
        ~code_turn_ref:(Some source.descriptor.turn_ref) closed.event) idle_check in
    state, ()) in
  if Option.is_some idle_check then schedule_source_drain ~config

let pending_code_sources ~config =
  Result.map Patchbay_engine.pending_code_sources
    (load_state_unlocked ~config_root:(config_root_of config))

(* A PR can change again while a reader is returning its in-window proof.
   Keep that proof if the current row differs only by resolving some of
   its Board witnesses. No other edit, including a new code status, can
   reuse the read. The current row owns the actual Board decisions. *)
let code_read_still_applies ~(expected : Patchbay_engine.pending_code_source)
    (current : Patchbay_engine.pending_code_source) resolution =
  current = expected ||
  match resolution with
  | Code_produced (_ :: _) ->
      let required_board, settled = List.partition
          (fun w -> List.mem w current.required_board) expected.required_board in
      let credited = List.filter (fun (root : Patchbay_signal.causal_root) ->
        root.visits = [] && List.exists (fun (w : Board_work_ref.t) ->
          root.root_event_id = Board_work_ref.event_id w && root.revision_digest = w.revision)
          settled) current.envelope.causes in
      let envelope = match credited with
        | [] -> expected.envelope
        | _ :: _ -> {expected.envelope with causes =
            List.sort_uniq Stdlib.compare (credited @ expected.envelope.causes)} in
      settled <> [] && current = {expected with required_board; envelope}
  | Code_produced [] | Code_proven_empty | Code_waiting _ | Code_unattestable _ -> false

let resolve_code_source ~config ~(expected : Patchbay_engine.pending_code_source) resolution =
  let open Result.Syntax in
  let* admitted = change_delivery ~config_root:(config_root_of config) (fun state ->
    match Patchbay_engine.find_code_source state ~source_event_id:expected.source_event_id with
    | None -> state,None
    | Some current when not (code_read_still_applies ~expected current resolution) -> state,None
    | Some current ->
      match resolution with
      | Code_waiting reasons ->
        Patchbay_engine.park_code_source state
          {current with source={current.source with status=Waiting_on_source reasons}},None
      | Code_unattestable reasons ->
        Patchbay_engine.park_code_source state
          {current with source={current.source with status=Unattestable reasons}},None
      | Code_proven_empty | Code_produced _ ->
        let event = match resolution with
          | Code_proven_empty -> current.envelope
          | Code_produced roots -> {current.envelope with causes=Patchbay_signal.merge_causal_roots (current.envelope.causes @ roots)}
          | Code_waiting _ | Code_unattestable _ -> current.envelope in
        let state = Patchbay_engine.remove_code_source state ~source_event_id:current.source_event_id in
        let state = Patchbay_engine.apply_closed_causes state ~close_id:current.source_event_id event.causes in
        let order = match current.required_task with
          | None -> Patchbay_engine.Independent_source
          | Some revision -> Patchbay_engine.Follows_task revision in
        Patchbay_engine.enqueue_source ~required_measurements:current.required_measurements ~required_board:current.required_board ~order ~code_turn_ref:current.source.descriptor.turn_ref
          state ~now:current.observed_at ~owner:Owner_in_backlog event,
        Some ()) in
  Option.iter (fun () -> schedule_source_drain ~config) admitted;
  Ok ()
