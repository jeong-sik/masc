module StringMap = Map.Make (String)
module StringSet = Set.Make (String)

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

let state_file_path ~config_root =
  Filename.concat config_root Patchbay_engine.state_file_name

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

let sha256_hex_parts (parts : string list) : string =
  let total =
    List.fold_left (fun acc s -> acc + String.length s + 12) 0 parts
  in
  let buf = Buffer.create total in
  List.iter
    (fun part ->
      Buffer.add_string buf (string_of_int (String.length part));
      Buffer.add_char buf ':';
      Buffer.add_string buf part;
      Buffer.add_char buf '|')
    parts;
  Agent_core_sha256.(digest_string (Buffer.contents buf) |> to_hex)

let is_volatile_digest_key = function
  | "duration_ms"
  | "timestamp"
  | "ts"
  | "ts_unix"
  | "recorded_at"
  | "updated_at"
  | "event_id"
  | "nonce" ->
      true
  | _ -> false

let rec canonicalize_json_for_digest (json : Yojson.Safe.t) : Yojson.Safe.t =
  match json with
  | `Null | `Bool _ | `Int _ | `Intlit _ | `String _ -> json
  | `Float f ->
      if not (Float.is_finite f) then `Null
      else if f = 0.0 then `Float 0.0
      else `Float f
  | `List items -> `List (List.map canonicalize_json_for_digest items)
  | `Assoc fields ->
      let kept =
        List.filter_map
          (fun (k, v) ->
            if is_volatile_digest_key k then None
            else Some (k, canonicalize_json_for_digest v))
          fields
        |> List.sort (fun (a, _) (b, _) -> String.compare a b)
      in
      `Assoc kept

let task_transition_revision_digest ~task_id ~action_tag
    ~(details : Yojson.Safe.t) : string =
  let canonical = Yojson.Safe.to_string (canonicalize_json_for_digest details) in
  action_tag ^ ":" ^ sha256_hex_parts [ task_id; action_tag; canonical ]

type emit_refusal =
  | State_lock_failed
  | State_unreadable
  | State_malformed
  | State_unsaved
[@@deriving enumerate, eq]

type emit_error = { refusal : emit_refusal; detail : string }

let emit_refusal_to_string = function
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
  Result.map_error (refused State_unsaved)
    (match ensure_dir config_root with
    | Error _ as err -> err
    | Ok () ->
        let path = state_file_path ~config_root in
        let body = Yojson.Safe.pretty_to_string state_json ^ "\n" in
        Fs_compat.save_file_atomic_strict path body)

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

(* Writes [next_state] unless it is the state read as [prev_wire]. Says
   whether it wrote. A state the decoder would refuse is not written: the
   pass fails and the file keeps the last state that reads, instead of every
   later pass failing on it. *)
let save_if_changed ~config_root ~prev_wire next_state =
  let next_json = Patchbay_engine.state_to_yojson next_state in
  if String.equal prev_wire (Yojson.Safe.to_string next_json) then Ok false
  else
    match Patchbay_engine.state_of_yojson next_json with
    | Error detail ->
        Error
          (Printf.sprintf
             "the pass made a state the decoder refuses, so it was not \
              written: %s"
             detail)
    | Ok (_ : Patchbay_engine.state) ->
        Result.map (fun () -> true) (save_state_unlocked ~config_root next_json)

(* The observers read [Query.patchbay] again. The frame names no cable and
   counts no effect: the reader takes both from its own read. A failed
   broadcast is counted and logged by [Workspace_dataset_event.announce]. *)
let broadcast_patchbay_updated () =
  Workspace_dataset_event.announce Workspace_dataset_event.Patchbay

(* Change the engine state under the state lock without routing anything. A
   state [f] hands back unchanged is not written, so an absent file stays
   absent. A write tells the observers once the lock is released. *)

let update_state ~config_root
    (f : Patchbay_engine.state -> (Patchbay_engine.state * 'a, string) result)
    : ('a, string) result =
  match
    with_durable_path_lock ~dir:config_root
      ~path:(state_file_path ~config_root) (fun () ->
        match load_state_unlocked ~config_root with
        | Error detail -> Error detail
        | Ok prev -> (
            match f prev with
            | Error detail -> Error detail
            | Ok (next, value) ->
                let prev_wire =
                  Yojson.Safe.to_string (Patchbay_engine.state_to_yojson prev)
                in
                Result.map
                  (fun changed -> (value, changed))
                  (save_if_changed ~config_root ~prev_wire next)))
  with
  | Error _ as err -> err
  | Ok (value, changed) ->
      if changed then broadcast_patchbay_updated ();
      Ok value

(* ------------------------------------------------------------------------- *)
(* Progress outside routing (RFC §7.5)                                       *)
(* ------------------------------------------------------------------------- *)

type progress_failure =
  | Not_counted of string
  | Not_forgotten of string

(* What progress bookkeeping could not do, by config root. The commit stays,
   and Query.patchbay shows it. A Keeper's entry goes when its next progress
   is counted: from then on its digest moves again. A Task's stays, as its
   content does: only the Task's end drops that. Kept in memory, so a restart
   forgets it. *)
let progress_failure_table : (string * progress_failure, string) Hashtbl.t =
  Hashtbl.create 8

let progress_failures_mutex = Stdlib.Mutex.create ()

(* [Query.patchbay] shows the table, so a change to it tells the observers,
   after the table's mutex is released. *)
let note_progress_outcome ~config_root failure outcome =
  let changed =
    Stdlib.Mutex.protect progress_failures_mutex (fun () ->
        let key = (config_root, failure) in
        let before = Hashtbl.find_opt progress_failure_table key in
        (match outcome with
        | Ok () -> Hashtbl.remove progress_failure_table key
        | Error detail -> Hashtbl.replace progress_failure_table key detail);
        not
          (Option.equal String.equal before
             (Hashtbl.find_opt progress_failure_table key)))
  in
  if changed then broadcast_patchbay_updated ()

let compare_progress_failure a b =
  match (a, b) with
  | Not_counted a, Not_counted b | Not_forgotten a, Not_forgotten b ->
      String.compare a b
  | Not_counted _, Not_forgotten _ -> -1
  | Not_forgotten _, Not_counted _ -> 1

let progress_failures ~config_root =
  Stdlib.Mutex.protect progress_failures_mutex (fun () ->
      Hashtbl.fold
        (fun (root, failure) detail acc ->
          if String.equal root config_root then (failure, detail) :: acc
          else acc)
        progress_failure_table [])
  |> List.sort (fun (a, _) (b, _) -> compare_progress_failure a b)

let progress_kind_label = function
  | Patchbay_progress.Task -> "Task"
  | Patchbay_progress.Board_post -> "Board post"
  | Patchbay_progress.Measurement -> "Goal measurement"

let record_progress ~config_root ~keeper_name ~kind ~ref_id ~content_digest
    ~forget_task =
  (* The count is a short write under the state lock. It runs with the
     caller's cancellation held off, so it is either written or refused, and
     the outcome below is noted either way: a count lost to a cancel would
     leave the next turn_closed reading no progress. *)
  let outcome =
    Eio.Cancel.protect (fun () ->
        try
          update_state ~config_root (fun st ->
              match
                Patchbay_engine.record_progress st ~keeper_name ~kind ~ref_id
                  ~content_digest
              with
              | Error detail -> Error detail
              | Ok (counted, (_ : Patchbay_wake_laws.progress_step)) ->
                  Ok
                    ( (match forget_task with
                      | Some task_id ->
                          Patchbay_engine.forget_task_progress counted ~task_id
                      | None -> counted),
                      () ))
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn))
  in
  note_progress_outcome ~config_root (Not_counted keeper_name)
    (Result.map_error
       (fun detail ->
         Printf.sprintf "%s %s: %s" (progress_kind_label kind) ref_id detail)
       outcome);
  (* The count and the forget are one write: when it fails, the ended Task's
     content stays too. *)
  Option.iter
    (fun task_id ->
      note_progress_outcome ~config_root (Not_forgotten task_id) outcome)
    forget_task;
  match outcome with
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn
        "patchbay_runtime: progress of %s on %s %s was not counted: %s"
        keeper_name
        (progress_kind_label kind)
        ref_id detail

let forget_task_progress ~config_root ~task_id =
  let outcome =
    Eio.Cancel.protect (fun () ->
        try
          update_state ~config_root (fun st ->
              Ok (Patchbay_engine.forget_task_progress st ~task_id, ()))
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn))
  in
  note_progress_outcome ~config_root (Not_forgotten task_id) outcome;
  match outcome with
  | Ok () -> ()
  | Error detail ->
      Log.Keeper.warn
        "patchbay_runtime: Task %s ended, but its kept progress content stays: \
         %s"
        task_id detail

(* What a deleted Task or Keeper left in the state goes with it (RFC §7.5).
   The write runs with cancellation held off, so the outcome is always
   noted. *)
let forget_deleted ~(config : Workspace.config) ~failure ~deleted forget =
  let config_root = config_root_of config in
  let outcome =
    Eio.Cancel.protect (fun () ->
        try update_state ~config_root (fun st -> Ok (forget st, ())) with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn))
    |> Result.map_error (fun detail ->
           Printf.sprintf "%s was deleted, but its Patchbay rows stay: %s"
             deleted detail)
  in
  note_progress_outcome ~config_root failure outcome;
  match outcome with
  | Ok () -> ()
  | Error detail -> Log.Keeper.warn "patchbay_runtime: %s" detail

(* A failure is shown under the Task, as an ended Task's kept content is. *)
let forget_deleted_task ~config ~task_id =
  forget_deleted ~config ~failure:(Not_forgotten task_id)
    ~deleted:("Task " ^ task_id) (fun st ->
      Patchbay_engine.forget_deleted_task st ~task_id)

(* A failure is shown under the Keeper's name until a Keeper of that name
   counts progress again. *)
let forget_deleted_keeper ~config ~keeper_name =
  forget_deleted ~config ~failure:(Not_counted keeper_name)
    ~deleted:("Keeper " ^ keeper_name) (fun st ->
      Patchbay_engine.forget_deleted_keeper st ~keeper_name)

(* ------------------------------------------------------------------------- *)
(* Where the sent wakes stand (RFC §7.14)                                     *)
(* ------------------------------------------------------------------------- *)

(* Wakes a pass decided whose schedule is not written yet, by config root and
   schedule id. A pass marks them before it releases the state lock and
   unmarks them once its effects ran. A pass that reads this set after taking
   the lock, and the ledger after that, misses none of them: a wake that left
   the set before the read already has its schedule in the ledger, or never
   will. A count, so two passes that send the same wake do not unmark each
   other's. *)
let wakes_on_their_way : (string * string, int) Hashtbl.t = Hashtbl.create 16
let wakes_on_their_way_mutex = Stdlib.Mutex.create ()

let scheduled_wake_ids (effects : Patchbay_engine.dispatched_effect list) =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper
          { keeper_name; wake; envelope = _; wake_id; sources = _ } -> (
          match wake with
          | Patchbay_first_class.Wake_now | Patchbay_first_class.Wake_at_tick ->
              Some (Patchbay_wake_fate.schedule_id ~keeper_name ~wake_id)
          | Patchbay_first_class.Wake_carry -> None)
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          None)
    effects

let mark_on_their_way ~config_root ids =
  Stdlib.Mutex.protect wakes_on_their_way_mutex (fun () ->
      List.iter
        (fun id ->
          let key = (config_root, id) in
          let marked =
            Option.value (Hashtbl.find_opt wakes_on_their_way key) ~default:0
          in
          Hashtbl.replace wakes_on_their_way key (marked + 1))
        ids)

let unmark_on_their_way ~config_root ids =
  Stdlib.Mutex.protect wakes_on_their_way_mutex (fun () ->
      List.iter
        (fun id ->
          let key = (config_root, id) in
          match Hashtbl.find_opt wakes_on_their_way key with
          | None -> ()
          | Some marked when marked <= 1 -> Hashtbl.remove wakes_on_their_way key
          | Some marked -> Hashtbl.replace wakes_on_their_way key (marked - 1))
        ids)

let on_their_way_wake_ids ~config_root =
  Stdlib.Mutex.protect wakes_on_their_way_mutex (fun () ->
      Hashtbl.fold
        (fun (root, id) _ acc -> if String.equal root config_root then id :: acc else acc)
        wakes_on_their_way [])
  |> List.sort_uniq String.compare

let on_their_way_now ~config_root =
  Stdlib.Mutex.protect wakes_on_their_way_mutex (fun () ->
      Hashtbl.fold
        (fun (root, id) _ acc ->
          if String.equal root config_root then StringSet.add id acc else acc)
        wakes_on_their_way StringSet.empty)

let schedule_read_of_status :
    Schedule_domain.schedule_status -> Patchbay_wake_fate.schedule_read =
  function
  | Schedule_domain.Scheduled | Schedule_domain.Due | Schedule_domain.Running ->
      Patchbay_wake_fate.Not_yet_queued
  | Schedule_domain.Succeeded -> Patchbay_wake_fate.Queued
  | Schedule_domain.Failed | Schedule_domain.Cancelled | Schedule_domain.Expired
    ->
      Patchbay_wake_fate.Never_queued

let schedule_id_of_payload : Keeper_event_queue.stimulus_payload -> string option
    = function
  | Keeper_event_queue.Schedule_due wake -> Some wake.schedule_id
  | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_routing_pending _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Bootstrap
  | Keeper_event_queue.Tool_result_ready _
  | Keeper_event_queue.Fusion_completed _
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Hitl_resolved _
  | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Owned_job_completed _
  | Keeper_event_queue.Task_outcome _ ->
      None

(* The schedules the batch of the Keeper's running turn holds. A turn that
   did not start from the queue, such as a chat turn, holds none. A registry
   read that raises counts as no running turn: the queue then says whether a
   wake still waits, and a queue that cannot be read counts it as waiting. *)
let running_turn_schedule_ids ~base_path keeper_name =
  match Keeper_registry.get ~base_path keeper_name with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
      Log.Keeper.warn
        "patchbay_runtime: the running turn of %s could not be read: %s"
        keeper_name (Printexc.to_string exn);
      StringSet.empty
  | None -> StringSet.empty
  | Some (entry : Keeper_registry.registry_entry) -> (
      match entry.current_turn_observation with
      | None -> StringSet.empty
      | Some (turn : Keeper_registry.turn_observation) -> (
          match turn.wake with
          | Keeper_registry.Woken payloads ->
              List.fold_left
                (fun ids payload ->
                  match schedule_id_of_payload payload with
                  | Some id -> StringSet.add id ids
                  | None -> ids)
                StringSet.empty payloads
          | Keeper_registry.Proactive_tick | Keeper_registry.Chat_request ->
              StringSet.empty))

(* The schedules whose wake waits in the Keeper's queue, or [None] when the
   queue could not be read. *)
let queued_schedule_ids ~base_path keeper_name =
  match
    Keeper_event_queue_persistence.observe_snapshot_with_errors ~base_path
      ~keeper_name
  with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
      Log.Keeper.warn
        "patchbay_runtime: the queue of %s could not be read, so the wakes \
         sent to it count as waiting: %s"
        keeper_name (Printexc.to_string exn);
      None
  | observed -> (
  match observed.read_errors with
  | [] ->
      Some
        (List.fold_left
           (fun ids stimulus ->
             match Keeper_event_queue.scheduled_wake stimulus with
             | Some wake -> StringSet.add wake.schedule_id ids
             | None -> ids)
           StringSet.empty
           (Keeper_event_queue.to_list observed.pending))
  | _ :: _ as errors ->
      Log.Keeper.warn
        "patchbay_runtime: the queue of %s could not be read, so the wakes \
         sent to it count as waiting: %s"
        keeper_name
        (String.concat "; "
           (List.map
              (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
                error.message)
              errors));
      None)

(* The schedule ledger as the patchbay reads it, or why it cannot. A ledger
   read from its recovery mirror can lag the primary, so it is not used. *)
let read_schedule_ledger config =
  match Schedule_store.read_state_observed config with
  | Ok (state, (Schedule_store.Primary_ledger | Schedule_store.Uninitialized)) ->
      Ok state
  | Ok (_, Schedule_store.Recovery_mirror _) ->
      Error
        "the schedule ledger was read from its recovery mirror, which can lag \
         it"
  | Error err ->
      Error
        ("the schedule ledger could not be read: "
        ^ Schedule_store.read_error_to_string err)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
      Error ("reading the schedule ledger raised " ^ Printexc.to_string exn)

(* What the engine asks about the wakes it sent, read from the server for one
   pass. Make it after taking the state lock: it reads the wakes on their way
   at once and the schedule ledger only after, at the first question. The
   ledger is read once and each Keeper's running turn and queue at most once.
   A read that fails counts as waiting ([Patchbay_wake_fate.fate]) and is
   logged once. *)
let read_wake_fates ~(config : Workspace.config) ~config_root :
    Patchbay_wake_guard.wake_fates =
  let base_path = config.base_path in
  let on_their_way = on_their_way_now ~config_root in
  let ledger =
    lazy
      (match read_schedule_ledger config with
      | Ok state -> Some state
      | Error detail ->
          Log.Keeper.warn
            "patchbay_runtime: every sent wake counts as waiting: %s" detail;
          None)
  in
  let per_keeper read =
    let table = Hashtbl.create 4 in
    fun keeper_name ->
      match Hashtbl.find_opt table keeper_name with
      | Some value -> value
      | None ->
          let value = read ~base_path keeper_name in
          Hashtbl.replace table keeper_name value;
          value
  in
  let running_turn = per_keeper running_turn_schedule_ids in
  let queued = per_keeper queued_schedule_ids in
  fun ~keeper_name ~wake_id ->
    let schedule_id = Patchbay_wake_fate.schedule_id ~keeper_name ~wake_id in
    let schedule =
      match Lazy.force ledger with
      | None -> Patchbay_wake_fate.Ledger_unreadable
      | Some state -> (
          match Schedule_store.find_schedule state ~schedule_id with
          | None -> Patchbay_wake_fate.Not_scheduled
          | Some request -> schedule_read_of_status request.status)
    in
    Patchbay_wake_fate.fate ~schedule
      ~on_its_way:(StringSet.mem schedule_id on_their_way)
      ~in_running_turn:(StringSet.mem schedule_id (running_turn keeper_name))
      ~queue:(fun () ->
        match queued keeper_name with
        | None -> Patchbay_wake_fate.Queue_unreadable
        | Some ids ->
            if StringSet.mem schedule_id ids then
              Patchbay_wake_fate.Queue_holds_it
            else Patchbay_wake_fate.Queue_lacks_it)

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

(* The rosters, and whether a group they leave out is known to have no group
   file: [Error] says why the group listing could not be read. *)
type roster_load = {
  rosters : Patchbay_engine.group_roster list;
  group_listing : (unit, string) result;
}

(* Which groups a Keeper whose declaration is refused leaves unread: the ones
   its files declare when every file says, every group otherwise. A declared
   group with no group file, or no group, takes no member, so it stays read. *)
type unread_scope = Every_group | Only_groups of Patchbay_first_class.slug list

let unread_scope_of_refused ~group_table readings =
  let declared =
    List.fold_right
      (fun reading acc ->
        match (reading, acc) with
        | _, None | Keeper_types_profile.Group_not_read, _ -> None
        | Keeper_types_profile.Group_declared raw_group, Some groups -> (
            match
              Keeper_group_config.resolve_membership ~groups:group_table
                ~raw_group
            with
            | Keeper_group_config.Member group -> Some (group.id :: groups)
            (* An unreadable group's own roster already says so. *)
            | Keeper_group_config.No_group
            | Keeper_group_config.Missing_group _
            | Keeper_group_config.Invalid_group_reference _
            | Keeper_group_config.Unreadable_group _ ->
                Some groups))
      readings (Some [])
  in
  match (readings, declared) with
  | [], _ | _, None -> Every_group
  | _ :: _, Some groups -> Only_groups groups

let scope_covers scope gid =
  match scope with
  | Every_group -> true
  | Only_groups groups -> List.exists (Patchbay_first_class.equal_slug gid) groups

(* A group whose file cannot be read has members that could not be read, and
   so has every group while the keepers directory cannot be listed. A refused
   Keeper declaration leaves unread the groups its files declare, or every
   group when a file does not say. The roster says so and why, instead of
   reading as a group with no members. A group with no file has no members
   whatever the Keepers declare, so it stays known to be empty. Only the
   snapshot's [Sys_error] is read here as an unlisted directory: other
   snapshot readers still see it raised. *)
let load_rosters ~base_path ~config_root : roster_load =
  let scan = Keeper_group_config.scan_dir ~config_root in
  let group_table = Hashtbl.create (max 4 (List.length scan.groups)) in
  List.iter (fun (gid, res) -> Hashtbl.replace group_table gid res) scan.groups;
  let keeper_listing_unread detail =
    (Every_group, "the Keeper listing: " ^ detail)
  in
  let by_group, unread =
    match Keeper_types_profile.read_keeper_profile_snapshot ~base_path with
    | exception Sys_error detail ->
        (StringMap.empty, [ keeper_listing_unread detail ])
    | snap ->
        let by_group, unread =
          List.fold_left
            (fun (acc, unread) keeper_name ->
              match
                Keeper_types_profile.snapshot_keeper_declaration snap
                  keeper_name
              with
              | Error detail ->
                  ( acc,
                    ( unread_scope_of_refused ~group_table
                        (Keeper_types_profile.snapshot_declared_groups snap
                           keeper_name),
                      Printf.sprintf "Keeper %s's declaration: %s" keeper_name
                        (Keeper_types_profile.keeper_toml_load_error_to_string
                           detail) )
                    :: unread )
              | Ok (decl : Keeper_types_profile.keeper_declaration) -> (
                  match
                    Keeper_group_config.resolve_membership ~groups:group_table
                      ~raw_group:decl.declared_group
                  with
                  | Keeper_group_config.Member group ->
                      let gid_str =
                        Patchbay_first_class.slug_to_string group.id
                      in
                      let st = keeper_status ~base_path keeper_name in
                      ( StringMap.update gid_str
                          (function
                            | None -> Some [ (keeper_name, st) ]
                            | Some prev -> Some ((keeper_name, st) :: prev))
                          acc,
                        unread )
                  (* A Keeper in an unreadable group: that group's roster
                     says its file could not be read. *)
                  | Keeper_group_config.No_group
                  | Keeper_group_config.Missing_group _
                  | Keeper_group_config.Invalid_group_reference _
                  | Keeper_group_config.Unreadable_group _ ->
                      (acc, unread)))
            (StringMap.empty, [])
            (Keeper_types_profile.snapshot_configured_keeper_names snap)
        in
        let unread = List.rev unread in
        ( by_group,
          match Keeper_types_profile.snapshot_keepers_listing snap with
          | Ok () -> unread
          | Error detail -> keeper_listing_unread detail :: unread )
  in
  let keepers_reading gid =
    match
      List.filter_map
        (fun (scope, reason) ->
          if scope_covers scope gid then Some reason else None)
        unread
    with
    | [] -> Patchbay_engine.Every_member_read
    | reasons -> Patchbay_engine.Members_unread (String.concat "; " reasons)
  in
  let rosters =
    List.map
      (fun (gid, res) ->
        match res with
        | Error detail ->
            {
              Patchbay_engine.group_id = gid;
              members = [];
              reading =
                Patchbay_engine.Members_unread
                  ("its group file: "
                  ^ Keeper_group_config.read_error_to_string detail);
            }
        | Ok (_ : Keeper_group_config.t) ->
            let gid_str = Patchbay_first_class.slug_to_string gid in
            {
              Patchbay_engine.group_id = gid;
              members =
                Option.value ~default:[] (StringMap.find_opt gid_str by_group)
                |> List.sort (fun (a, _) (b, _) -> String.compare a b);
              reading = keepers_reading gid;
            })
      scan.groups
  in
  {
    rosters;
    group_listing =
      (match scan.dir_error with
      | None -> Ok ()
      | Some detail -> Error ("the group listing: " ^ detail));
  }

type preload_needs = {
  needs_goals : bool;
  needs_approvals : bool;
  needs_tasks : bool;
}

let rec collect_gate_needs acc = function
  | Patchbay_signal.Gate_const _ | Patchbay_signal.Gate_group_has_idle _ -> acc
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
        | `Join _ | `Switch _ -> a)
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
    { needs_goals = false; needs_approvals = false; needs_tasks = false }
    patches

let preload_goals ~(config : Workspace.config) : Goal_store.goal StringMap.t =
  match Goal_store.list_goals_result config () with
  | Error _ -> StringMap.empty
  | Ok goals ->
      List.fold_left
        (fun acc (g : Goal_store.goal) -> StringMap.add g.id g acc)
        StringMap.empty goals

let preload_approvals_clear ~(config : Workspace.config) : bool =
  match
    Keeper_approval_queue.list_pending_dashboard_json_for_workspace
      ~base_path:config.base_path
  with
  | Ok [] -> true
  | Ok (_ :: _) | Error _ -> false

let preload_task_owners ~(config : Workspace.config) : string StringMap.t =
  Workspace.get_tasks_safe config
  |> List.fold_left
       (fun acc (task : Masc_domain.task) ->
         match Masc_domain.task_performer_of_status task.task_status with
         | Some performer -> StringMap.add task.id performer acc
         | None -> acc)
       StringMap.empty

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

let make_eval_gate ~(rosters : Patchbay_engine.group_roster list)
    ~(goals : Goal_store.goal StringMap.t) ~(approvals_clear : bool) :
    Patchbay_signal.gate_condition -> bool =
  let group_has_idle gid =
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
        match StringMap.find_opt goal_id goals with
        | None -> false
        | Some (goal : Goal_store.goal) ->
            Patchbay_signal.equal_goal_phase phase
              (signal_goal_phase (Goal_phase.kind goal.phase)))
    | Patchbay_signal.Gate_group_has_idle gid -> group_has_idle gid
    | Patchbay_signal.Gate_approval_clear -> approvals_clear
    | Patchbay_signal.Gate_all conds -> List.for_all eval conds
    | Patchbay_signal.Gate_not inner -> not (eval inner)
  in
  eval

let make_owner_of_subject ~(task_owners : string StringMap.t) :
    subject_key:string -> string option =
  fun ~subject_key -> StringMap.find_opt subject_key task_owners

(* ------------------------------------------------------------------------- *)
(* Effect executors (run strictly outside the durable state lock)            *)
(* ------------------------------------------------------------------------- *)

let build_wake_payload_parts ~keeper_name ~title ~message =
  let base_payload =
    `Assoc
      [ ("kind", `String Schedule_supported_kinds.keeper_wake)
      ; ( "body"
        , `Assoc
            [ ("keeper_name", `String keeper_name)
            ; ("title", `String title)
            ; ("message", `String message)
            ] )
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

(* The work [refs] name, in order: what a group's all_idle says its members
   were woken for. {!Patchbay_signal.work_refs} picks the refs, so the text
   names what the engine keeps. *)
let named_works refs =
  List.map
    (fun (r : Patchbay_first_class.payload_ref) ->
      match r.kind with
      | Patchbay_first_class.Task_ref -> "Task " ^ r.id
      | Patchbay_first_class.Goal_ref -> "Goal " ^ r.id
      | Patchbay_first_class.Verification_ref | Patchbay_first_class.Artifact_ref
      | Patchbay_first_class.Addon_output_ref
      | Patchbay_first_class.Board_post_ref
      | Patchbay_first_class.Turn_receipt_ref
      | Patchbay_first_class.Fusion_run_ref
      | Patchbay_first_class.Schedule_occurrence_ref
      | Patchbay_first_class.Connector_message_ref
      | Patchbay_first_class.Candle_event_ref ->
          Patchbay_first_class.payload_ref_kind_to_string r.kind ^ " " ^ r.id)
    (Patchbay_signal.work_refs refs)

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

let keeper_note ~(fact : Patchbay_signal.trigger_fact) ~refs ~subject ~actor =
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
  | Patchbay_signal.Turn_opened -> seen (subject ^ " started a turn")
  | Patchbay_signal.Turn_closed -> seen (subject ^ " finished a turn")
  | Patchbay_signal.Tool_called { tool_name } ->
      seen (Printf.sprintf "A %s call%s started" tool_name by)
  | Patchbay_signal.Tool_succeeded { tool_name } ->
      seen (Printf.sprintf "A %s call%s succeeded" tool_name by)
  | Patchbay_signal.Tool_failed { tool_name } ->
      seen (Printf.sprintf "A %s call%s failed" tool_name by)
  | Patchbay_signal.Artifact_published ->
      seen
        (Printf.sprintf "An artifact was published for %s%s"
           (named_work ~refs ~subject) by)
  | Patchbay_signal.Addon_output_committed { output_id } ->
      seen (Printf.sprintf "Add-on output %s was updated" output_id)
  | Patchbay_signal.Addon_action_completed { action_id } ->
      seen
        (Printf.sprintf "Add-on action %s finished for %s" action_id
           (named_work ~refs ~subject))
  | Patchbay_signal.Group_all_idle -> (
      match named_works refs with
      | [] -> seen (Printf.sprintf "Every Keeper in group %s is idle" subject)
      | works ->
          seen
            (Printf.sprintf "Every Keeper in group %s is idle. They were woken \
                             for %s"
               subject (String.concat ", " works)))
  | Patchbay_signal.Patch_stalled ->
      seen (Printf.sprintf "No progress on %s%s" (named_work ~refs ~subject) by)
  | Patchbay_signal.Barrier_released ->
      seen
        (Printf.sprintf "Everything %s was waiting for has arrived"
           (named_work ~refs ~subject))
  | Patchbay_signal.Quorum_settled ->
      seen
        (Printf.sprintf "A quorum on %s was reached" (named_work ~refs ~subject))

let keeper_note_title = function
  | Work_changed { work; change = _ } -> work
  | Event_seen { what = _ } -> "Check for work"

let keeper_note_sentence = function
  | Work_changed { work; change } -> work ^ " " ^ change ^ "."
  | Event_seen { what } -> what ^ ". Check whether there is work for you."

let envelope_note (envelope : Patchbay_signal.trigger_envelope) =
  keeper_note ~fact:envelope.fact ~refs:envelope.refs
    ~subject:envelope.subject_key ~actor:envelope.actor

let build_wake_payload ~keeper_name
    ~(envelope : Patchbay_signal.trigger_envelope) =
  let note = envelope_note envelope in
  build_wake_payload_parts ~keeper_name ~title:(keeper_note_title note)
    ~message:(keeper_note_sentence note)

(* A schedule id names one Keeper and one wake id: the envelope's for a wake
   a cable sent, the inbox item's for a wake handed from a group inbox. A
   schedule already under it is this Keeper's earlier wake by the same id,
   and this wake is not sent. A finished schedule stays in the ledger for
   [schedule.terminal_retention_days] (seven by default). The engine sends no
   wake to a Keeper that holds the envelope through a wake that waits or was
   taken, so the earlier wake ended without a turn: the same envelope routed
   again, as an add-on signal sent again after a restart is, or the same
   group item queued and handed to the Keeper again.

   The earlier wake's fate says how loud that is. It waits or was taken: the
   Keeper has the envelope, and this is the same wake again. It ended without
   a turn (failed, cancelled or expired): it is not sent again, as the
   patchbay never sends a failed wake again under the same id, and its ledger
   row keeps that fate. Only a ledger that cannot be read, or that lacks the
   schedule it was refused for, leaves the refusal unexplained. *)
let report_existing_wake config ~keeper_name ~cable_id ~wake_id ~schedule_id =
  match read_schedule_ledger config with
  | Error detail ->
      Log.Keeper.error
        "patchbay_runtime: wake not sent keeper=%s cable=%s wake=%s: \
         schedule %s already exists, and %s"
        keeper_name cable_id wake_id schedule_id detail
  | Ok state -> (
      match Schedule_store.find_schedule state ~schedule_id with
      | None ->
          Log.Keeper.error
            "patchbay_runtime: wake not sent keeper=%s cable=%s wake=%s: \
             schedule %s was refused as existing, but the ledger has no such \
             schedule"
            keeper_name cable_id wake_id schedule_id
      | Some (request : Schedule_domain.schedule_request) -> (
          let status = Schedule_domain.schedule_status_to_string request.status in
          match request.status with
          | Schedule_domain.Scheduled | Schedule_domain.Due
          | Schedule_domain.Running | Schedule_domain.Succeeded ->
              Log.Keeper.debug
                "patchbay_runtime: keeper=%s already has wake=%s (schedule \
                 %s is %s), so cable=%s sends no second wake"
                keeper_name wake_id schedule_id status cable_id
          | Schedule_domain.Failed | Schedule_domain.Cancelled
          | Schedule_domain.Expired ->
              Log.Keeper.info
                "patchbay_runtime: wake not sent again keeper=%s cable=%s \
                 wake=%s: schedule %s ended %s without a turn"
                keeper_name cable_id wake_id schedule_id status))

let enqueue_keeper_wake ~(config : Workspace.config) ~now ~due_at ~keeper_name
    ~cable_id ~wake_id ~(envelope : Patchbay_signal.trigger_envelope) =
  match build_wake_payload ~keeper_name ~envelope with
  | Error detail ->
      Log.Keeper.warn
        "patchbay_runtime: invalid wake payload keeper=%s cable=%s: %s"
        keeper_name cable_id detail
  | Ok payload -> (
      let actor : Schedule_domain.actor =
        {
          id = "patchbay:" ^ cable_id;
          kind = Schedule_domain.System;
          display_name = Some "Patchbay Runtime";
        }
      in
      let schedule_id = Patchbay_wake_fate.schedule_id ~keeper_name ~wake_id in
      let runner_tick_sec =
        Env_config_runtime_services.ScheduleRunner.interval_sec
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
      | Ok (_ : Schedule_domain.schedule_request) -> ()
      | Error ((Schedule_service.Store_error store_err) as err) -> (
          match store_err with
          | Schedule_store.Schedule_already_exists ->
              report_existing_wake config ~keeper_name ~cable_id ~wake_id
                ~schedule_id
          | Schedule_store.Schedule_not_found
          | Schedule_store.Not_schedule_owner _
          | Schedule_store.Invalid_initial_status _
          | Schedule_store.Transition_refused _
          | Schedule_store.Changed_due_already_past _
          | Schedule_store.Interval_below_runner_tick _
          | Schedule_store.Expiry_before_reachable_due _
          | Schedule_store.Running_wake_absent _
          | Schedule_store.Running_wake_settled _
          | Schedule_store.Schedule_not_due_candidate
          | Schedule_store.Running_attempt_superseded _
          | Schedule_store.Running_attempt_unavailable _
          | Schedule_store.Stale_instance _
          | Schedule_store.Queued_wake_withdrawal_failed _
          | Schedule_store.Persistence_failed _
          | Schedule_store.Primary_ledger_unavailable _
          | Schedule_store.Corrupt_ledger _ ->
              Log.Keeper.warn
                "patchbay_runtime: wake schedule failed keeper=%s cable=%s \
                 schedule_id=%s: %s"
                keeper_name cable_id schedule_id
                (Schedule_service.service_error_to_string err))
      | Error
          (( Schedule_service.Invalid_request _
           | Schedule_service.Creation_rejected _
           | Schedule_service.Due_already_past _ ) as err) ->
          Log.Keeper.warn
            "patchbay_runtime: wake schedule failed keeper=%s cable=%s \
             schedule_id=%s: %s"
            keeper_name cable_id schedule_id
            (Schedule_service.service_error_to_string err))

let carry_entry_matches ~cable_id ~event_id entry =
  match json_assoc_opt entry with
  | None -> false
  | Some fields -> (
      match
        ( Option.bind (List.assoc_opt "cable_id" fields) json_string_opt
        , Option.bind (List.assoc_opt "event_id" fields) json_string_opt )
      with
      | Some c, Some e -> String.equal c cable_id && String.equal e event_id
      | Some _, None | None, Some _ | None, None -> false)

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
  Fs_compat.save_file_atomic_strict path
    (Yojson.Safe.pretty_to_string doc ^ "\n")

let persist_carry_receipt ~config_root ~now ~keeper_name ~cable_id
    ~(envelope : Patchbay_signal.trigger_envelope) : (unit, string) result =
  match carry_file_path ~config_root ~keeper_name with
  | Error _ as err -> err
  | Ok path ->
      with_durable_path_lock ~dir:(carry_dir_path ~config_root) ~path (fun () ->
          match read_carry_items ~path with
          | Error _ as err -> err
          | Ok existing ->
              if
                List.exists
                  (carry_entry_matches ~cable_id ~event_id:envelope.event_id)
                  existing
              then Ok ()
              else
                let entry : Yojson.Safe.t =
                  `Assoc
                    [ ("cable_id", `String cable_id)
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
                    ]
                in
                save_carry_items ~path ~keeper_name (existing @ [ entry ]))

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

type carry_key = { carried_cable_id : string; carried_event_id : string }

let equal_carry_key a b =
  String.equal a.carried_cable_id b.carried_cable_id
  && String.equal a.carried_event_id b.carried_event_id

(* What the patchbay saw of one Keeper turn's start: the turn's ref and the
   receipts its first request names, none when nothing was pending. *)
type started_turn = { turn : Ids.Turn_ref.t; carried : carry_key list }

let carry_entry_key entry =
  match
    ( carry_field_string entry "cable_id"
    , carry_field_string entry "event_id" )
  with
  | Some cable_id, Some event_id ->
      Some { carried_cable_id = cable_id; carried_event_id = event_id }
  | Some _, None | None, Some _ | None, None -> None

(* One pending receipt as the Keeper reads it: the sentence its event's wake
   would send. Two receipts can read the same, so the carry section is sent
   on every resume ({!Keeper_context_layers.resend_on_resume}). An entry
   [persist_carry_receipt] could not have written has no line. *)
let carry_line entry =
  match
    ( carry_entry_key entry,
      Option.bind
        (carry_field_string entry "fact")
        Patchbay_signal.trigger_fact_of_string,
      carry_refs entry,
      carry_field_string entry "subject_key" )
  with
  | Some key, Some fact, Some refs, Some subject ->
      let note =
        keeper_note ~fact ~refs ~subject
          ~actor:(carry_field_string entry "actor")
      in
      Some (key, "- " ^ keeper_note_sentence note)
  | (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None) -> None

(* The Keeper's pending receipts with their lines, in recorded order.
   Writers replace the file by atomic rename under the lock, so this read sees
   one whole version without taking the lock, and a Keeper with no file gets
   no directory or lock file from it. *)
let pending_carry ~(config : Workspace.config) ~keeper_name =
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
          let lines = List.filter_map carry_line pending in
          (match List.length pending - List.length lines with
           | 0 -> ()
           | unreadable ->
               Log.Keeper.warn
                 "patchbay_runtime: carry skipped %d unreadable receipts \
                  keeper=%s"
                 unreadable keeper_name);
          lines)

let carry_block_heading = "--- Since your last turn ---"

let on_keeper_turn_started ~(config : Workspace.config) ~keeper_name ~turn =
  let lines =
    Cancel_safe.protect
      ~on_exn:(fun exn ->
        Log.Keeper.warn "patchbay_runtime: carry read raised keeper=%s: %s"
          keeper_name (Printexc.to_string exn);
        [])
      (fun () -> pending_carry ~config ~keeper_name)
  in
  match lines with
  | [] -> ({ turn; carried = [] }, None)
  | _ :: _ ->
      ( { turn; carried = List.map fst lines },
        Some
          (String.concat "\n" (carry_block_heading :: List.map snd lines)) )

(* Only a turn that did its work consumes what it carried. A rested, deferred
   or failed turn, and a turn with no outcome, hand the receipts to the next
   turn (stages RFC §7.7). *)
let carry_consumed_by
    (outcome : Keeper_transition_audit.completed_turn_outcome option) =
  match outcome with
  | Some Keeper_transition_audit.Turn_substantive -> true
  | Some
      ( Keeper_transition_audit.Turn_deferred
      | Keeper_transition_audit.Turn_rested
      | Keeper_transition_audit.Turn_failed )
  | None -> false

(* Marks the receipts [carried] names consumed at [now]. Receipts recorded
   after the turn's request was built are not in [carried] and stay pending. *)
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
                    &&
                    match carry_entry_key entry with
                    | Some key -> List.exists (equal_carry_key key) carried
                    | None -> false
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

let trigger_addon_refresh ~(config : Workspace.config) ~run_id ~installation_id
    ~cable_id =
  try
    match
      Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
        ~access:Lane_addon_sources.Operator_configuration ~config
        ~operation:Lane_addon_runtime.Inspect (`Assoc [])
    with
    | Error err ->
        Log.Keeper.info
          "patchbay_runtime: addon refresh inspect skipped cable=%s %s/%s: %s"
          cable_id run_id installation_id
          (Lane_addon_runtime.error_to_string err)
    | Ok snap_json -> (
        match
          Patchbay_addon_chain.resolve_live_instances ~run_id ~installation_id
            snap_json
        with
        | Error detail ->
            Log.Keeper.warn
              "patchbay_runtime: addon refresh inspect unreadable cable=%s \
               %s/%s: %s"
              cable_id run_id installation_id detail
        | Ok [] ->
            Log.Keeper.info
              "patchbay_runtime: addon refresh target not live cable=%s %s/%s"
              cable_id run_id installation_id;
            Lane_addon_runtime.notify_activity ~config
              ~activity:Lane_addon_sources.Tool_completed
        | Ok ids ->
            List.iter
              (fun instance_id ->
                match
                  Lane_addon_runtime.dispatch ~caller:"patchbay_runtime"
                    ~access:Lane_addon_sources.Operator_configuration ~config
                    ~operation:Lane_addon_runtime.Observe
                    (`Assoc [ ("instance_id", `String instance_id) ])
                with
                | Ok _ -> ()
                | Error err ->
                    Log.Keeper.warn
                      "patchbay_runtime: addon refresh observe failed cable=%s \
                       instance=%s: %s"
                      cable_id instance_id
                      (Lane_addon_runtime.error_to_string err))
              ids)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn
        "patchbay_runtime: addon refresh raised cable=%s %s/%s: %s" cable_id
        run_id installation_id (Printexc.to_string exn)

let execute_effect ~(config : Workspace.config) ~config_root ~now
    ~(emit : Patchbay_addon_host.emit)
    (effect_ : Patchbay_engine.dispatched_effect) =
  match effect_ with
  | Patchbay_engine.Wake_keeper
      { keeper_name; wake; envelope; wake_id; sources = first, _ } -> (
      (* A schedule and a carry receipt name one cable: the first that made
         the wake. *)
      let cable_id = first.cable_id in
      match wake with
      | Patchbay_first_class.Wake_now ->
          enqueue_keeper_wake ~config ~now ~due_at:now ~keeper_name ~cable_id
            ~wake_id ~envelope
      | Patchbay_first_class.Wake_at_tick ->
          enqueue_keeper_wake ~config ~now
            ~due_at:(Keeper_keepalive_signal.next_turn_tick ~now ~keeper_name)
            ~keeper_name ~cable_id ~wake_id ~envelope
      | Patchbay_first_class.Wake_carry -> (
          match
            persist_carry_receipt ~config_root ~now ~keeper_name ~cable_id
              ~envelope
          with
          | Ok () -> ()
          | Error detail ->
              Log.Keeper.warn
                "patchbay_runtime: carry receipt failed keeper=%s cable=%s: %s"
                keeper_name cable_id detail))
  | Patchbay_engine.Enqueued_group_inbox item ->
      let first, _ = item.sources in
      Log.Keeper.debug
        "patchbay_runtime: enqueued group inbox group=%s item=%s cable=%s"
        (Patchbay_first_class.slug_to_string item.group_id)
        (Patchbay_engine.inbox_item_id ~group_id:item.group_id
           ~event_id:item.envelope.event_id)
        first.cable_id
  | Patchbay_engine.Announce_stall { envelope; stalled = first, others } ->
      Log.Keeper.info
        "patchbay_runtime: stalled patch=%s cables=%s subject=%s event=%s"
        first.patch_id
        (String.concat ","
           (List.map
              (fun (source : Patchbay_engine.cable_source) -> source.cable_id)
              (first :: others)))
        envelope.subject_key envelope.event_id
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
  | Patchbay_engine.Trigger_addon_refresh
      { run_id; installation_id; envelope = _; cable_id } ->
      trigger_addon_refresh ~config ~run_id ~installation_id ~cable_id
  | Patchbay_engine.Trigger_addon_act
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; run_id
      ; installation_id
      ; action_id
      ; subject_key
      ; revision_digest
      ; request_id
      ; envelope
      ; cable_id
      } ->
      Patchbay_addon_host.dispatch_act ~config ~emit
        { Patchbay_addon_driver.request_id
        ; patch_id
        ; cable_id
        ; run_id
        ; installation_id
        ; action_id
        ; subject_key
        ; input_revision_digest = revision_digest
        ; source_event_id = envelope.event_id
        ; refs = envelope.refs
        }
  | Patchbay_engine.Trigger_fusion_deliberate
      { patch_id
      ; authority = Patchbay_engine.Operator_declared
      ; preset
      ; subject_key
      ; revision_digest
      ; envelope = _
      ; cable_id
      } ->
      Log.Keeper.info
        "patchbay_runtime: operator-declared fusion deliberate recorded \
         patch=%s cable=%s preset=%s subject=%s digest=%s"
        patch_id cable_id
        (Patchbay_first_class.slug_to_string preset)
        subject_key revision_digest

(* The effects of a saved pass are what the saved state says was sent, so
   they run to the end even when the caller is cancelled: a wake the state
   holds as sent but whose schedule was never written reads as taken, and
   the next same value would stall with no turn behind it. On the server's
   domain they run on a fiber of the server and the caller waits for them;
   a cancelled caller stops waiting, not the effects. Elsewhere they run on
   the caller's fiber with its cancellation held off. Call it only from an
   Eio fiber: it uses [Eio.Cancel.protect] and [Eio.Fiber.fork]. *)
let run_saved_effects (work : unit -> unit) =
  let guarded () =
    try work () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
        Log.Keeper.warn "patchbay_runtime: effects of a saved pass raised: %s"
          (Printexc.to_string exn)
  in
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception (Eio.Cancel.Cancelled _ | Invalid_argument _) ->
          Eio.Cancel.protect guarded
      | () ->
          let ran, finish = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
              Fun.protect
                ~finally:(fun () -> Eio.Promise.resolve finish ())
                guarded);
          Eio.Promise.await ran)
  | None -> Eio.Cancel.protect guarded

(* One routing pass: [pass] runs under the state lock and returns the
   effects it decided once their state is saved. The wakes among them are
   marked as on their way before the lock is released, so a pass that takes
   the lock next counts them as waiting, and they leave the mark once their
   schedules are written or refused. Until the effects start, a protect
   here takes the mark away on any exit; from then on the effects do, when
   they end.

   No cancel lands between the rename that saves the state and the hand-on:
   the save's last steps run in the same thread job as the rename, which the
   caller awaits without a check, and the lock's release is a plain system
   call. The runtime suite cancels the caller as soon as the state file
   appears and checks that the wake's schedule is written. *)
let run_pass ~(config : Workspace.config) ~config_root ~now ~emit
    (pass :
      unit ->
      (Patchbay_engine.dispatched_effect list * bool * 'a, string) result) =
  let marked = ref [] in
  let handed_on = ref false in
  Fun.protect
    ~finally:(fun () ->
      if not !handed_on then unmark_on_their_way ~config_root !marked)
    (fun () ->
      match
        with_durable_path_lock ~dir:config_root
          ~path:(state_file_path ~config_root) (fun () ->
            match pass () with
            | Error _ as err -> err
            | Ok (effects, changed, extra) ->
                let ids = scheduled_wake_ids effects in
                mark_on_their_way ~config_root ids;
                marked := ids;
                Ok (effects, changed, extra))
      with
      | Error _ as err -> err
      | Ok (effects, changed, extra) ->
          let ids = !marked in
          handed_on := true;
          (* The rack shows the saved state, so it hears of a pass that
             changed it or fired before the effects run: a slow effect does
             not hold the news back, and a cancel while they run does not
             drop it. Announcing does not yield. A pass an effect starts
             saves and announces on its own. *)
          if changed || effects <> [] then broadcast_patchbay_updated ();
          run_saved_effects (fun () ->
              Fun.protect
                ~finally:(fun () -> unmark_on_their_way ~config_root ids)
                (fun () ->
                  List.iter (execute_effect ~config ~config_root ~now ~emit)
                    effects));
          Ok (effects, extra))

type drained = {
  sent : Patchbay_engine.dispatched_effect list;
      (** The wakes handed: [carry] ones, then at most one that starts a
          turn. *)
  inbox_empty : bool;  (** The group's inbox after the turn. *)
}

(* One member takes its turn at its group's inbox: [carry] items handed until
   one item hands it a turn, and every item whose envelope it already holds
   taken in. *)
let drain_group_once ~(config : Workspace.config) ~config_root ~now ~emit
    ~rosters ~group_id ~keeper_name =
  Result.map
    (fun (effects, inbox_empty) -> { sent = effects; inbox_empty })
    (run_pass ~config ~config_root ~now ~emit (fun () ->
         match load_state_unlocked ~config_root with
         | Error _ as err -> err
         | Ok prev_state ->
             let prev_wire =
               Yojson.Safe.to_string (Patchbay_engine.state_to_yojson prev_state)
             in
             let wakes = read_wake_fates ~config ~config_root in
             let next_state, handed =
               Patchbay_engine.drain_group_on_member_idle ~group_id ~keeper_name
                 ~rosters ~wakes ~now_unix:now prev_state
             in
             Result.map
               (fun changed ->
                 ( handed,
                   changed,
                   Patchbay_engine.group_inbox next_state ~group_id = [] ))
               (save_if_changed ~config_root ~prev_wire next_state)))

(* Keepers a pass sent a wake that starts a turn. *)
let woken_by (effects : Patchbay_engine.dispatched_effect list) =
  List.fold_left
    (fun acc -> function
      | Patchbay_engine.Wake_keeper
          {
            keeper_name;
            wake = Patchbay_first_class.Wake_now | Patchbay_first_class.Wake_at_tick;
            _;
          } ->
          StringSet.add keeper_name acc
      | Patchbay_engine.Wake_keeper
          { wake = Patchbay_first_class.Wake_carry; _ }
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          acc)
    StringSet.empty effects

(* Routing read the roster before it took the state lock and queued an item
   because no member was idle then. A member that went idle in between ran
   its idle drain before the item was there, so the item would wait for that
   member's next turn end. Each member idle now drains once, except a Keeper
   the pass itself just woke: its turn is coming, and its idle drain after
   that turn takes the next item. *)
let drain_for_idle_members ~(config : Workspace.config) ~config_root ~now ~emit
    ~woken ~group_id =
  let { rosters; group_listing = _ } =
    load_rosters ~base_path:config.base_path ~config_root
  in
  match
    List.find_opt
      (fun (r : Patchbay_engine.group_roster) ->
        Patchbay_first_class.equal_slug r.group_id group_id)
      rosters
  with
  | None -> ()
  | Some roster ->
      let rec drain = function
        | [] -> ()
        | (_, Patchbay_engine.Member_busy) :: rest -> drain rest
        | (keeper_name, Patchbay_engine.Member_idle) :: rest -> (
            if StringSet.mem keeper_name woken then drain rest
            else
              match
                drain_group_once ~config ~config_root ~now ~emit ~rosters
                  ~group_id ~keeper_name
              with
              | Error detail ->
                  Log.Keeper.warn
                    "patchbay_runtime: idle member %s did not drain group %s: %s"
                    keeper_name
                    (Patchbay_first_class.slug_to_string group_id)
                    detail
              | Ok { sent = _; inbox_empty } ->
                  if not inbox_empty then drain rest)
      in
      drain roster.members

let drain_enqueued_groups ~config ~config_root ~now ~emit effects =
  let woken = woken_by effects in
  effects
  |> List.filter_map (function
       | Patchbay_engine.Enqueued_group_inbox item -> Some item.group_id
       | Patchbay_engine.Wake_keeper _
       | Patchbay_engine.Announce_stall _
       | Patchbay_engine.Emit_derived_trigger _
       | Patchbay_engine.Quorum_understaffed _
       | Patchbay_engine.Trigger_addon_refresh _
       | Patchbay_engine.Trigger_addon_act _
       | Patchbay_engine.Trigger_fusion_deliberate _ ->
           None)
  |> List.sort_uniq (fun a b ->
         String.compare
           (Patchbay_first_class.slug_to_string a)
           (Patchbay_first_class.slug_to_string b))
  |> List.iter (fun group_id ->
         drain_for_idle_members ~config ~config_root ~now ~emit ~woken
           ~group_id)

(* ------------------------------------------------------------------------- *)
(* Public routing entrypoints                                                *)
(* ------------------------------------------------------------------------- *)

let enabled_patches ~config_root =
  List.filter
    (fun (p : Patchbay_toml.patch_doc) -> p.enabled)
    (Patchbay_toml.scan_dir ~config_root).active_patches

(* Who owns the routed envelope's subject, for a cable into a group's
   [route_owner] jack. *)
type subject_owner =
  | Owner_in_backlog
      (** The performer the backlog names when routing runs. *)
  | Owner_at_event of string option
      (** The performer the event itself names: a Task move's, as the move
          committed it. [None] when it names none. *)

let rec route_trigger ~(config : Workspace.config) ?now ~subject_owner
    (envelope : Patchbay_signal.trigger_envelope) :
    (Patchbay_engine.dispatched_effect list, emit_error) result =
  let config_root = config_root_of config in
  match enabled_patches ~config_root with
  | [] -> Ok []
  | _ :: _ as enabled_patches -> (
      let now = match now with Some t -> t | None -> Time_compat.now () in
      (* Preload all external workspace reads strictly outside the durable
         patchbay-state lock to avoid nested I/O or lock-order inversion. *)
      let roster_load = load_rosters ~base_path:config.base_path ~config_root in
      let rosters = roster_load.rosters in
      let needs = preload_needs_of_patches enabled_patches in
      let goals =
        if needs.needs_goals then preload_goals ~config else StringMap.empty
      in
      let approvals_clear =
        if needs.needs_approvals then preload_approvals_clear ~config else false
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
                 else StringMap.empty)
      in
      let eval_gate = make_eval_gate ~rosters ~goals ~approvals_clear in
      let emit = emit_for_addon_host ~config in
      match
        run_pass ~config ~config_root ~now ~emit (fun () ->
            match load_state_unlocked ~config_root with
            | Error _ as err -> err
            | Ok prev_state ->
                let prev_wire =
                  Yojson.Safe.to_string
                    (Patchbay_engine.state_to_yojson prev_state)
                in
                let wakes = read_wake_fates ~config ~config_root in
                (* With the group listing unread, a group it leaves out is
                   not known to be gone, so its waiting items stay. *)
                let rosters =
                  match roster_load.group_listing with
                  | Ok () -> rosters
                  | Error reason ->
                      Patchbay_engine.with_unlisted_inbox_groups ~reason rosters
                        prev_state
                in
                List.iter
                  (fun (group_id, reason) ->
                    Log.Keeper.warn
                      "patchbay_runtime: group %s keeps its waiting items: \
                       its members could not all be read: %s"
                      (Patchbay_first_class.slug_to_string group_id)
                      reason)
                  (Patchbay_engine.waiting_on_unread_rosters ~rosters
                     prev_state);
                let next_state, effects =
                  Patchbay_engine.step_trigger ~patches:enabled_patches
                    ~eval_gate ~rosters ~owner_of_subject ~wakes ~now_unix:now
                    prev_state envelope
                in
                Result.map
                  (fun changed -> (effects, changed, ()))
                  (save_if_changed ~config_root ~prev_wire next_state))
      with
      | Error _ as err -> err
      | Ok (effects, ()) ->
          drain_enqueued_groups ~config ~config_root ~now ~emit effects;
          Ok effects)

(* What an add-on act publishes when it completes. It starts a routing pass of
   its own, taken after the pass that dispatched the act has released the
   state lock. *)
and emit_for_addon_host ~config envelope =
  Result.fold
    ~ok:(fun (_ : Patchbay_engine.dispatched_effect list) -> Ok ())
    ~error:(fun error -> Error (emit_error_to_string error))
    (route_trigger ~config ~subject_owner:Owner_in_backlog envelope)

let emit_trigger ~config ?now envelope =
  route_trigger ~config ?now ~subject_owner:Owner_in_backlog envelope

let emit_best_effort ~label ~config ?now ?(subject_owner = Owner_in_backlog)
    envelope =
  try
    match route_trigger ~config ?now ~subject_owner envelope with
    | Ok _ -> ()
    | Error error ->
        Log.Keeper.warn "patchbay_runtime: %s emit_trigger failed: %s" label
          (emit_error_to_string error)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Keeper.warn "patchbay_runtime: %s raised: %s" label
        (Printexc.to_string exn)

(* The envelope of [event], or [None] once the producer's refusal is
   logged. *)
let produced ~label event =
  match Patchbay_producer.envelope event with
  | Ok envelope -> Some envelope
  | Error detail ->
      Log.Keeper.warn "patchbay_runtime: %s not routed: %s" label detail;
      None

let emit_produced ~label ~config ?now event =
  Option.iter (emit_best_effort ~label ~config ?now) (produced ~label event)

(* Every member idle can only be said of a group whose members were all
   read: [Error] says why they were not. *)
let group_all_members_idle ~base_path ~config_root ~group_id =
  let { rosters; group_listing = _ } = load_rosters ~base_path ~config_root in
  match
    List.find_opt
      (fun (r : Patchbay_engine.group_roster) ->
        Patchbay_first_class.equal_slug r.group_id group_id)
      rosters
  with
  | None -> Ok false
  | Some { reading = Patchbay_engine.Members_unread reason; _ } -> Error reason
  | Some ({ reading = Patchbay_engine.Every_member_read; _ } as r) ->
      Ok
        (r.members <> []
        && List.for_all
             (fun (_, st) ->
               match st with
               | Patchbay_engine.Member_idle -> true
               | Patchbay_engine.Member_busy -> false)
             r.members)

let on_keeper_idle ~(config : Workspace.config) ?now ~keeper_name () : unit =
  let now = match now with Some t -> t | None -> Time_compat.now () in
  let base_path = config.base_path in
  let config_root = config_root_of config in
  let group_table, _ = load_group_table ~config_root in
  let snap = Keeper_types_profile.read_keeper_profile_snapshot ~base_path in
  match Keeper_types_profile.snapshot_keeper_declaration snap keeper_name with
  | Error _ -> ()
  | Ok (decl : Keeper_types_profile.keeper_declaration) -> (
      match
        Keeper_group_config.resolve_membership ~groups:group_table
          ~raw_group:decl.declared_group
      with
      | Keeper_group_config.Member group -> (
          let { rosters; group_listing = _ } =
            load_rosters ~base_path ~config_root
          in
          match
            drain_group_once ~config ~config_root ~now
              ~emit:(emit_for_addon_host ~config) ~rosters ~group_id:group.id
              ~keeper_name
          with
          | Ok { sent; inbox_empty } ->
              (* A [carry] wake starts no turn: a member handed only those
                 is still idle. *)
              if StringSet.is_empty (woken_by sent) && inbox_empty then (
                match
                  group_all_members_idle ~base_path ~config_root
                    ~group_id:group.id
                with
                | Ok false -> ()
                | Ok true ->
                    emit_produced ~label:"group_all_idle" ~config ~now
                      (Patchbay_producer.Group_all_idle
                         {
                           event_id = next_event_id ~prefix:"idle";
                           group_id = group.id;
                         })
                | Error reason ->
                    Log.Keeper.warn
                      "patchbay_runtime: group %s does not say all_idle: its \
                       members could not all be read: %s"
                      (Patchbay_first_class.slug_to_string group.id)
                      reason)
          | Error detail ->
              Log.Keeper.warn
                "patchbay_runtime: on_keeper_idle failed keeper=%s: %s"
                keeper_name detail)
      | Keeper_group_config.No_group
      | Keeper_group_config.Missing_group _
      | Keeper_group_config.Invalid_group_reference _
      | Keeper_group_config.Unreadable_group _ ->
          ())

(* ------------------------------------------------------------------------- *)
(* Lifecycle hook wiring                                                     *)
(* ------------------------------------------------------------------------- *)

let task_move_of_action = function
  | Masc_domain.Submit_for_verification -> Patchbay_producer.Submitted
  | Masc_domain.Claim ->
      Patchbay_producer.Transitioned Patchbay_signal.Task_claimed
  | Masc_domain.Start ->
      Patchbay_producer.Transitioned Patchbay_signal.Task_started
  | Masc_domain.Done_action ->
      Patchbay_producer.Transitioned Patchbay_signal.Task_done
  | Masc_domain.Cancel ->
      Patchbay_producer.Transitioned Patchbay_signal.Task_cancelled
  | Masc_domain.Release ->
      Patchbay_producer.Transitioned Patchbay_signal.Task_released

(* What a Task move says (RFC §2.3, §7.5): the status it goes to and that
   status's performer, the notes, the reason, the handoff's content and the
   verdict's authority, each part in a fixed order. An absent part and a
   present one never read alike. Where the Task came from and how long its
   phase took are left out, so the same submission sent again after a
   rejection, or in place of one still waiting, says the same thing. Every
   field of the move is named here, so a field added to it has to be placed
   (warning 9 in the dev build). *)
let task_move_revision_digest
    (Workspace_hooks.Task_moved
       {
         task_id;
         agent_name = _;
         action;
         from_status = _;
         to_status;
         notes;
         reason;
         handoff;
         duration_ms = _;
         authority;
       }) =
  let action_tag = Masc_domain.task_action_to_string action in
  let optional = function None -> [ "absent" ] | Some value -> [ "present"; value ] in
  action_tag ^ ":"
  ^ Patchbay_progress.digest_parts
      ([ task_id; action_tag; Masc_domain.task_status_to_string to_status ]
      @ optional (Masc_domain.task_performer_of_status to_status)
      @ optional notes
      @ optional reason
      @ optional
          (Option.map Workspace_task_observation.handoff_content_digest handoff)
      @ optional (Option.map Masc_domain.completion_authority_actor authority))

(* A created Task says only that it exists. *)
let task_created_revision_digest ~task_id ~action_tag =
  action_tag ^ ":" ^ Patchbay_progress.digest_parts [ task_id; action_tag ]

(* What a Task move leaves as progress (RFC §7.5). The Keeper that submitted
   or finished a Task counts the move, with what the move says as content
   ([task_move_revision_digest]): a Keeper that submits the same thing
   again has not moved. The state keeps one content per Keeper and Task, and
   a Task that ends takes its rows with it. With no enabled patch nothing
   reads progress, so a move counts for no Keeper; an ended Task still drops
   the rows an earlier patch left. *)
let record_task_progress ~(config : Workspace.config) ~actor ~task_id
    ~transition ~revision_digest =
  let config_root = config_root_of config in
  let count ~keeper_name ~forget_task =
    match enabled_patches ~config_root with
    | [] ->
        Option.iter
          (fun task_id -> forget_task_progress ~config_root ~task_id)
          forget_task
    | _ :: _ ->
        record_progress ~config_root ~keeper_name ~kind:Patchbay_progress.Task
          ~ref_id:task_id ~content_digest:revision_digest ~forget_task
  in
  match (transition, actor) with
  | Masc_domain.Submit_for_verification, Some keeper_name ->
      count ~keeper_name ~forget_task:None
  | Masc_domain.Done_action, Some keeper_name ->
      count ~keeper_name ~forget_task:(Some task_id)
  | Masc_domain.Done_action, None | Masc_domain.Cancel, (Some _ | None) ->
      forget_task_progress ~config_root ~task_id
  | Masc_domain.Submit_for_verification, None
  | (Masc_domain.Claim | Masc_domain.Start | Masc_domain.Release), (Some _ | None)
    ->
      ()

let observe_task_transition config
    (observation : Workspace_hooks.task_observation) =
  match observation with
  | Workspace_hooks.Task_moved
      { task_id; agent_name; action = transition; to_status; _ } ->
      let event_id = next_event_id ~prefix:"task" in
      let revision_digest = task_move_revision_digest observation in
      let envelope =
        produced ~label:"task_transition"
          (Patchbay_producer.Task_moved
             {
               event_id;
               task_id;
               move = task_move_of_action transition;
               revision_digest;
               actor = Some agent_name;
             })
      in
      (* Before the event goes out, so a cable it wakes already compares with
         this progress, and so does the turn_closed of the turn that made it.
         A move the producer refused counts for no Keeper, and a Task it ends
         still drops its kept content. *)
      record_task_progress ~config
        ~actor:
          (Option.bind envelope (fun (e : Patchbay_signal.trigger_envelope) ->
               e.actor))
        ~task_id ~transition ~revision_digest;
      (* The owner is the one this move committed. A later move of the Task
         may have changed the backlog before this one is observed. *)
      Option.iter
        (emit_best_effort ~label:"task_transition" ~config
           ~subject_owner:
             (Owner_at_event (Masc_domain.task_performer_of_status to_status)))
        envelope

(* A Board post counts as its author's progress (RFC §7.5). It is counted
   every time and never kept: a post id is new every time, so the same row can
   never come again. Edits, comments, reactions and votes are not progress.
   With no enabled patch nothing reads progress, so a post counts nothing
   and waits for no state lock. *)
let observe_board_signal ~(config : Workspace.config)
    (addressed : Board_dispatch.addressed_board_signal) =
  let signal = addressed.signal in
  let config_root = config_root_of config in
  match signal.kind with
  | Board_dispatch.Board_post_created
    when List.is_empty (enabled_patches ~config_root) ->
      ()
  | Board_dispatch.Board_post_created ->
      let content_digest =
        Patchbay_progress.digest_parts
          ([ "board-post"; signal.post_id; signal.author; signal.title;
             signal.content ]
          @ Option.to_list signal.hearth)
      in
      record_progress ~config_root ~keeper_name:signal.author
        ~kind:Patchbay_progress.Board_post
        ~ref_id:signal.post_id ~content_digest ~forget_task:None
  | Board_dispatch.Board_post_updated _
  | Board_dispatch.Board_comment_added _
  | Board_dispatch.Board_reaction_changed _
  | Board_dispatch.Board_vote_cast _ ->
      ()

(* The revision tag of a Task's creation. No task action is named this
   ([Masc_domain.task_action_to_string]), so a creation's revision never
   equals a move's. *)
let task_created_action_tag = "created"

(* A new Task has no transition details, so its revision is the Task itself. *)
let observe_task_created config ~created_by ~task_id ~goal_id =
  let actor =
    match created_by with
    | Some name when not (String.equal (String.trim name) "") -> Some name
    | Some _ | None -> None
  in
  Patchbay_producer.Task_moved
    {
      event_id = next_event_id ~prefix:"task";
      task_id;
      move = Patchbay_producer.Created { goal_id };
      revision_digest =
        task_created_revision_digest ~task_id
          ~action_tag:task_created_action_tag;
      actor;
    }
  |> emit_produced ~label:"task_created" ~config

let observe_verification_verdict config ~task_id ~producer ~authority
    ~verification_id ~decision =
  let verdict =
    match decision with
    | `Approve _ -> Patchbay_signal.Verdict_approved
    | `Reject _ -> Patchbay_signal.Verdict_rejected
  in
  let producer =
    if String.equal (String.trim producer) "" then None else Some producer
  in
  let actor =
    match authority with
    | Masc_domain.System_llm_agent { agent_run_id } -> Some agent_run_id
    | Masc_domain.Human_operator { operator_id } -> Some operator_id
  in
  (* A verification is answered at most once: a verdict is admitted only while
     the task awaits that verification, and a resubmission opens a new one. So
     its id names this event. *)
  emit_produced ~label:"verification_verdict" ~config
    (Patchbay_producer.Verdict_given
       {
         event_id = verification_id;
         task_id;
         verification_id;
         verdict;
         producer;
         actor;
       })

let current_keeper_safe () =
  try Dispatch_caller.current_keeper () with Effect.Unhandled _ -> None

(* Pure in-memory bounded queue decoupling observe_tool_dispatch from file I/O
   on the tool-dispatch caller fiber when a server Eio root switch is active.
   [tool_queue_mutex] only guards non-yielding Queue/ref operations — never I/O,
   logging, or Eio suspension. *)
let max_tool_dispatch_queue = 256
let tool_queue_mutex = Stdlib.Mutex.create ()

let tool_queue : (Workspace.config * Patchbay_signal.trigger_envelope) Queue.t =
  Queue.create ()

let tool_drainer_sw : Eio.Switch.t option ref = ref None

type tool_enqueue_outcome =
  | Enqueued of { spawn : bool }
  | Dropped_full of { spawn : bool }

let clear_tool_drainer ~sw =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      match !tool_drainer_sw with
      | Some active when active == sw -> tool_drainer_sw := None
      | Some _ | None -> ())

let enqueue_tool_item ~sw item : tool_enqueue_outcome =
  Stdlib.Mutex.protect tool_queue_mutex (fun () ->
      let spawn =
        match !tool_drainer_sw with
        | Some active when active == sw -> false
        | Some _ | None ->
            tool_drainer_sw := Some sw;
            true
      in
      if Queue.length tool_queue >= max_tool_dispatch_queue then
        Dropped_full { spawn }
      else begin
        Queue.push item tool_queue;
        Enqueued { spawn }
      end)

let drain_tool_queue ~sw =
  Fun.protect
    ~finally:(fun () -> clear_tool_drainer ~sw)
    (fun () ->
      (* Yield first so observe_tool_dispatch returns before any I/O runs. *)
      Eio.Fiber.yield ();
      let rec loop () =
        let next_opt =
          Stdlib.Mutex.protect tool_queue_mutex (fun () ->
              match Queue.take_opt tool_queue with
              | Some item -> Some item
              | None ->
                  (match !tool_drainer_sw with
                  | Some active when active == sw -> tool_drainer_sw := None
                  | Some _ | None -> ());
                  None)
        in
        match next_opt with
        | None -> ()
        | Some (config, envelope) ->
            emit_best_effort ~label:"tool_dispatch" ~config envelope;
            loop ()
      in
      loop ())

let handle_tool_enqueue ~(envelope : Patchbay_signal.trigger_envelope) ~spawn_fn
    = function
  | Enqueued { spawn } -> if spawn then spawn_fn ()
  | Dropped_full { spawn } ->
      if spawn then spawn_fn ();
      Log.Keeper.warn
        "patchbay_runtime: tool_dispatch queue full (capacity=%d), dropping \
         event=%s tool=%s"
        max_tool_dispatch_queue envelope.event_id envelope.subject_key

let fork_tool_drainer ~sw =
  try Eio.Fiber.fork ~sw (fun () -> drain_tool_queue ~sw) with
  | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
  | exn ->
      clear_tool_drainer ~sw;
      Log.Keeper.warn "patchbay_runtime: tool_dispatch fork failed: %s"
        (Printexc.to_string exn)

let dispatch_tool_envelope ~config envelope =
  match Eio_context.get_owner_root_switch_opt () with
  | Some sw -> (
      match Eio.Switch.check sw with
      | exception Eio.Cancel.Cancelled _ -> ()
      | exception Invalid_argument _ -> ()
      | () ->
          let outcome = enqueue_tool_item ~sw (config, envelope) in
          handle_tool_enqueue ~envelope
            ~spawn_fn:(fun () -> fork_tool_drainer ~sw)
            outcome)
  | None -> (
      match (Eio_context.get_root_switch_opt (), Eio_context.owner_post ()) with
      | Some sw, Some post ->
          let outcome = enqueue_tool_item ~sw (config, envelope) in
          handle_tool_enqueue ~envelope
            ~spawn_fn:(fun () ->
              try post (fun () -> drain_tool_queue ~sw) with
              | Eio.Cancel.Cancelled _ -> clear_tool_drainer ~sw
              | exn ->
                  clear_tool_drainer ~sw;
                  Log.Keeper.warn
                    "patchbay_runtime: tool_dispatch owner_post failed: %s"
                    (Printexc.to_string exn))
            outcome
      | Some _, None ->
          (* Root switch exists on this domain but is no longer live; drop
             without blocking the tool-dispatch caller during shutdown. *)
          ()
      | None, (Some _ | None) ->
          (* Standalone / unit-test context with no active server root switch. *)
          emit_best_effort ~label:"tool_dispatch" ~config envelope)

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
              Option.iter
                (dispatch_tool_envelope ~config)
                (produced ~label:"tool_dispatch"
                   (Patchbay_producer.Tool_settled
                      { event_id; tool_name; outcome; actor }))))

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

(* A settle that does not run leaves the receipt owing it until
   [recover_addon_acts]. *)
let on_addon_action_settled ~base_path ~instance_id:_ ~request_id ~requester =
  if String.equal requester Patchbay_addon_host.requester then
    fork_for_addon ~base_path (fun config ->
        Patchbay_addon_host.settle ~config ~emit:(emit_for_addon_host ~config)
          ~request_id)

(* The outputs some enabled patch draws a cable from. This is the source side
   of the engine's own match, without the cable's filter and gate, so an output
   left out here would have routed nowhere. An add-on commits far more often
   than a patch listens, and a routing pass takes the state lock. *)
let cabled_addon_outputs ~(config : Workspace.config) ~run_id ~installation_id
    output_ids =
  let owner = Patchbay_first_class.Mod_addon { run_id; installation_id } in
  let scan = Patchbay_toml.scan_dir ~config_root:(config_root_of config) in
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
      scan.active_patches
  in
  List.filter listens output_ids

let on_addon_observation_committed ~base_path ~run_id ~installation_id
    ~instance_id ~seq ~output_ids =
  fork_for_addon ~base_path (fun config ->
      match cabled_addon_outputs ~config ~run_id ~installation_id output_ids with
      | [] -> ()
      | _ :: _ as output_ids ->
          Patchbay_addon_host.publish_outputs
            ~emit:(emit_for_addon_host ~config) ~run_id ~installation_id
            ~instance_id ~seq ~output_ids)

let recover_addon_acts ~(config : Workspace.config) =
  Patchbay_addon_host.recover ~config ~emit:(emit_for_addon_host ~config)

let chain_task_transition prev config observation =
  prev config observation;
  observe_task_transition config observation

(* A Goal measurement a Keeper recorded is its progress (RFC §7.5), counted
   by the call that recorded it, so the turn_closed of that turn already
   compares with it. The content is the observed value and the evidence. With
   no enabled patch nothing reads progress. *)
let observe_goal_measurement (config : Workspace.config) ~keeper_name ~goal_id
    ~observed_value ~evidence =
  let config_root = config_root_of config in
  match enabled_patches ~config_root with
  | [] -> ()
  | _ :: _ ->
      record_progress ~config_root ~keeper_name
        ~kind:Patchbay_progress.Measurement ~ref_id:goal_id
        ~content_digest:
          (Patchbay_progress.digest_parts [ observed_value; evidence ])
        ~forget_task:None

let chain_goal_measurement prev config ~keeper_name ~goal_id ~observed_value
    ~evidence =
  prev config ~keeper_name ~goal_id ~observed_value ~evidence;
  observe_goal_measurement config ~keeper_name ~goal_id ~observed_value
    ~evidence

let chain_task_created prev config ~created_by ~task_id ~goal_id =
  prev config ~created_by ~task_id ~goal_id;
  observe_task_created config ~created_by ~task_id ~goal_id

let chain_verification_verdict prev config ~task_id ~producer ~authority
    ~verification_id ~decision =
  prev config ~task_id ~producer ~authority ~verification_id ~decision;
  observe_verification_verdict config ~task_id ~producer ~authority
    ~verification_id ~decision

let install () =
  if Atomic.compare_and_set installed false true then begin
    chain_atomic_hook Workspace_hooks.observe_task_fn chain_task_transition;
    chain_atomic_hook Workspace_hooks.observe_task_created_fn chain_task_created;
    chain_atomic_hook Workspace_hooks.verification_notify_verdict_fn
      chain_verification_verdict;
    chain_atomic_hook Goal_measurement.observe_recorded_fn
      chain_goal_measurement;
    Tool_dispatch.register_dispatch_observer observe_tool_dispatch;
    Lane_addon_runtime.install_action_settled_observer on_addon_action_settled;
    Lane_addon_runtime.install_observation_committed_observer
      on_addon_observation_committed
  end

let on_keeper_turn_finished ~(config : Workspace.config) ~keeper_name ~started
    ~outcome =
  (* Route first, onto the root switch, so a settle that cancellation cuts off
     does not take the closed turn's routing with it. Routing never touches
     the receipts this turn carried: a receipt it records is a new one, and
     both writers take the carry lock. *)
  (if Atomic.get installed then
     match
       ( active_config_for ~base_path:config.base_path,
         Eio_context.get_root_switch_opt () )
     with
     | Some active, Some sw -> (
         try
           Eio.Switch.check sw;
           Eio.Fiber.fork ~sw (fun () ->
               Eio.Fiber.yield ();
               (* A turn that built its first request is named by its ref,
                  the join key its turn record carries. One that ended before
                  then passed no ref and gets a minted id. *)
               let event_id =
                 match started with
                 | Some { turn; carried = _ } -> Ids.Turn_ref.to_string turn
                 | None -> next_event_id ~prefix:"turn"
               in
               emit_produced ~label:"turn_closed" ~config:active
                 (Patchbay_producer.Keeper_turn_closed { event_id; keeper_name });
               try on_keeper_idle ~config:active ~keeper_name () with
               | Eio.Cancel.Cancelled _ as exn -> raise exn
               | exn ->
                   Log.Keeper.warn
                     "patchbay_runtime: on_keeper_idle raised keeper=%s: %s"
                     keeper_name (Printexc.to_string exn))
         with Eio.Cancel.Cancelled _ -> ())
     | Some _, None | None, Some _ | None, None -> ());
  (* Settle on the turn's own fiber, with the config its first request read
     the carry file with. The Keeper's next turn starts only after this one
     returns, so it reads the file with these receipts marked. A settle cut
     off by cancellation leaves them pending, as a restart does. *)
  match started with
  | None -> ()
  | Some { carried; turn = _ } -> (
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
