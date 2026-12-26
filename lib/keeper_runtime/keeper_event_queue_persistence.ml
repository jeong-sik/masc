module Owner_lock = Keeper_event_queue_owner_lock
module State = Keeper_event_queue_state
module Quarantine = Keeper_event_queue_quarantine

let state_change_observer :
  (base_path:string -> keeper_name:string -> schedule_changed:bool -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ ~keeper_name:_ ~schedule_changed:_ -> ())

let install_state_change_observer
      ?(on_scheduled_change = fun ~base_path:_ -> ()) observer =
  Atomic.set state_change_observer (fun ~base_path ~keeper_name ~schedule_changed ->
    observer ~base_path ~keeper_name;
    if schedule_changed then on_scheduled_change ~base_path)
;;

let notify_state_change_observer ?(schedule_changed = false) owner =
  let base_path = Owner_lock.base_path owner in
  let keeper_name = Owner_lock.keeper_name owner |> Keeper_id.Keeper_name.to_string in
  try (Atomic.get state_change_observer) ~base_path ~keeper_name ~schedule_changed with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Keeper.warn
      "event queue state-change observer failed keeper=%s: %s"
      keeper_name
      (Printexc.to_string exn)
;;

let is_scheduled_source stimulus =
  Option.is_some (Keeper_event_queue.scheduled_wake stimulus)
;;

let is_scheduled_transition (receipt : State.transition_receipt) =
  is_scheduled_source (State.transition_source receipt.transition)
;;

type owner_identity = Owner_lock.t
type owner_identity_error = Owner_lock.resolve_error

let resolve_owner_identity = Owner_lock.resolve
let owner_identity_error_to_string = Owner_lock.resolve_error_to_string
let owner_identity_equal = ( == )

let owner_identity_hash owner =
  Hashtbl.hash
    ( Owner_lock.base_path owner
    , Owner_lock.keeper_name owner |> Keeper_id.Keeper_name.to_string )
;;

let owner_identity_base_path = Owner_lock.base_path

let owner_identity_keeper_name owner =
  Owner_lock.keeper_name owner |> Keeper_id.Keeper_name.to_string
;;

type exact_write_outcome =
  | Fsync_completed
  | Visible_sync_unconfirmed of string

type accepted_cancellation = State.accepted_cancellation =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; reason : string
  }

type accepted_transfer = State.accepted_transfer =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; from_keeper : string
  ; to_keeper : string
  ; target_trace_id : Keeper_id.Trace_id.t
  }

type source_terminal_receipt = State.source_terminal_receipt =
  | Hitl_terminal of Keeper_event_queue.hitl_resolution
  | Turn_completed

type accepted_source_terminal = State.accepted_source_terminal =
  { source : Keeper_event_queue.stimulus
  ; source_incarnation : int64
  ; operator_operation_id : string
  ; source_receipt : source_terminal_receipt
  }

type transition = State.transition =
  | Cancel_accepted of accepted_cancellation
  | Transfer_accepted of accepted_transfer
  | Ack_source_terminal of accepted_source_terminal

type transition_receipt = State.transition_receipt
type outbox_entry = State.outbox_entry

type followup_stage = [ `Checkpoint | `Wal_compaction | `Projection ]

let followup_stage_to_string : followup_stage -> string = function
  | `Checkpoint -> "checkpoint"
  | `Wal_compaction -> "wal_compaction"
  | `Projection -> "projection"
;;

type transition_result =
  | Transition_applied of transition_receipt
  | Transition_already_applied of transition_receipt
  | Transition_committed_followup_failed of
      { receipt : transition_receipt
      ; stage : followup_stage
      ; detail : string
      }

type pending_turn_terminal_result =
  | Turn_terminal_committed of transition_result
  | Turn_selection_withdrawn

type pending_cancellation_result =
  | Cancellation_committed of transition_result
  | Cancellation_source_withdrawn

type transfer_projection_result = State.transfer_projection_result =
  | Transfer_projected
  | Transfer_already_projected


(* v19 adds [checkpoint_retentions] to every pending entry: a checkpoint-yield
   turn's retention of a Connector_attention wake is durable delivery bookkeeping
   (see [retain_checkpoint_batch_result]), so a restart must not reset it and
   v18 snapshots cannot supply it. The transition WAL carries a full pre-state,
   so both files hard-cut together; there is no compatibility decoder. *)
let snapshot_filename = Keeper_event_queue_schema.snapshot_filename
let transition_wal_filename = Keeper_event_queue_schema.transition_wal_filename

let owner_error_to_string = Owner_lock.resolve_error_to_string

let resolve_owner ~base_path ~keeper_name =
  match Owner_lock.resolve ~base_path ~keeper_name with
  | Ok owner -> Ok owner
  | Error error -> Error (owner_error_to_string error)
;;

let keeper_name_of_owner owner =
  Owner_lock.keeper_name owner |> Keeper_id.Keeper_name.to_string
;;

let keeper_runtime_dir_of_owner owner =
  Filename.concat
    (Common.keepers_runtime_dir_of_base ~base_path:(Owner_lock.base_path owner))
    (keeper_name_of_owner owner)
;;

let snapshot_path_of_owner owner =
  Filename.concat (keeper_runtime_dir_of_owner owner) snapshot_filename
;;

let transition_wal_path_of_owner owner =
  Filename.concat (keeper_runtime_dir_of_owner owner) transition_wal_filename
;;

let inspect_path_kind ?(follow = false) path =
  try
    match Fs_compat.exact_path_kind ~follow path with
    | Fs_compat.Exact_unknown -> Error ("could not inspect event queue path: " ^ path)
    | (Fs_compat.Exact_missing | Fs_compat.Exact_kind _) as kind -> Ok kind
  with
  | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
    Error (Printf.sprintf "could not inspect event queue path %s: %s" path (Printexc.to_string exn))
;;

let path_exists_exact path =
  match inspect_path_kind path with
  | Ok Fs_compat.Exact_missing -> Ok false
  | Ok (Fs_compat.Exact_kind _) -> Ok true
  | Ok Fs_compat.Exact_unknown -> Error ("could not inspect event queue path: " ^ path)
  | Error _ as error -> error
;;

let durable_paths_exist snapshot wal =
  let open Result.Syntax in
  let* snapshot_exists = path_exists_exact snapshot in
  let* wal_exists = path_exists_exact wal in
  let* intent_exists = path_exists_exact (Quarantine.path ~snapshot) in
  Ok (snapshot_exists || wal_exists || intent_exists)
;;

let durable_state_exists_unlocked owner =
  durable_paths_exist (snapshot_path_of_owner owner) (transition_wal_path_of_owner owner)
;;

(* Whether the Keeper has a durable queue at all. A missing queue loads as the
   empty queue, so a caller that must not read "no queue" as "nothing queued"
   asks this first. *)
let durable_state_exists_result ~base_path ~keeper_name =
  match Owner_lock.resolve ~base_path ~keeper_name with
  | Error error -> Error (owner_error_to_string error)
  | Ok owner -> durable_state_exists_unlocked owner
;;

module Checkpoint = Keeper_event_queue_transition_laws.Checkpoint

(* The strict rename syncs the file and its immediate directory. The
   directory itself can be new, including on a retry after a visible rename.
   [sync] also syncs the parent of its argument, so these two directory
   checks cover the Keeper, keepers, .masc and the existing workspace. *)
let confirm_checkpoint ~sync path operation =
  let directory = Filename.dirname path in
  let check boundary =
    let target = match boundary with
      | Checkpoint.Snapshot -> path
      | Checkpoint.Keeper_directory -> directory
      | Checkpoint.Workspace_directory -> Filename.dirname (Filename.dirname directory)
    in
    match sync target with
    | Ok () -> None
    | Error detail -> Some (Printf.sprintf "queue checkpoint sync failed at %s: %s" target detail)
  in
  match Checkpoint.confirm check operation with None -> Ok () | Some detail -> Error detail
;;

(* A different producer or projection can absorb all rows. The caller
   already holds the owner lock. Recheck under the WAL writer's mutex
   before offering any replacement bytes, including on read-time cleanup. *)
let compact_wal_unlocked ~sync ~surface ~path owner =
  let decide existing =
    if String.equal existing "" then None, Ok ()
    else
      match confirm_checkpoint ~sync (snapshot_path_of_owner owner) Checkpoint.Retire_wal with
      | Error _ as error -> None, error
      | Ok () -> Some "", Ok ()
  in
  match Result.join (Fs_compat.rewrite_private_file_durable_locked_result ~strict:true path decide) with
  | Ok () -> Ok ()
  | Error detail ->
    Error
      (Printf.sprintf
         "failed to compact checkpointed %s keeper=%s path=%s: %s"
         surface
         (keeper_name_of_owner owner)
         path
         detail)
;;

let compact_transition_wals_unlocked ~sync owner =
  compact_wal_unlocked ~sync
    ~surface:"transition WAL"
    ~path:(transition_wal_path_of_owner owner)
    owner
;;

(* Encoding holds the owner's lock. The snapshot codec uses its own executor,
   which cannot be occupied by a recovery job waiting for this same lock. *)
let save_snapshot_atomic_with ?(before_write = fun () -> ()) ~strict_parent_sync path state =
  match
    try Ok (Fs_compat.mkdir_p (Filename.dirname path)) with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> Error (Printexc.to_string exn)
  with
  | Error _ as error -> error
  | Ok () ->
    let content = Keeper_event_queue_snapshot_codec.encode_state state in
    before_write ();
    if strict_parent_sync
    then Fs_compat.save_file_atomic_strict path content
    else Fs_compat.save_file_atomic path content
;;

let save_snapshot_atomic_strict_with ~before_write ~sync path state =
  let open Result.Syntax in
  let* () = save_snapshot_atomic_with ~before_write ~strict_parent_sync:true path state in
  confirm_checkpoint ~sync path Checkpoint.Strict_rename
;;

let save_snapshot_atomic_strict = save_snapshot_atomic_strict_with ~before_write:(fun () -> ())

(* The decoded snapshot, against the file it was decoded from.

   The queue snapshot is rewritten whole rather than appended to, so the file
   identity and its size and mtime together say whether the bytes on disk are
   the bytes this state came from. Under a durable lock no writer can move
   them between the stat and the read.

   Measured 2026-09-05: an idle fleet of eighteen keepers re-read and
   re-parsed all 6.3 MB of these snapshots about 1.5 times a second, 282 MB
   in thirty seconds, and did the parse holding the owner's lock -- so every
   other reader of that keeper waited behind a JSON parse of up to a
   megabyte. The state does not change on most of those passes.

   Keyed by path rather than by owner: the path is what was read, and two
   owner values naming one file must not disagree about it. *)
type snapshot_cache_entry =
  { sce_stat : Unix.stats
  ; sce_state : State.t
  }

let snapshot_cache : (string, snapshot_cache_entry) Hashtbl.t = Hashtbl.create 32
let snapshot_cache_mutex = Stdlib.Mutex.create ()
let snapshot_cache_hit_counter = Atomic.make 0
let snapshot_cache_read_counter = Atomic.make 0

let same_snapshot_file (left : Unix.stats) (right : Unix.stats) =
  left.Unix.st_dev = right.Unix.st_dev
  && left.Unix.st_ino = right.Unix.st_ino
  && left.Unix.st_size = right.Unix.st_size
  && Float.equal left.Unix.st_mtime right.Unix.st_mtime
  && Float.equal left.Unix.st_ctime right.Unix.st_ctime
;;

let cached_snapshot path =
  match Unix.lstat path with
  | exception (Unix.Unix_error _ | Sys_error _) -> None
  | stat when stat.Unix.st_kind <> Unix.S_REG -> None
  | stat ->
    Stdlib.Mutex.protect snapshot_cache_mutex (fun () ->
      match Hashtbl.find_opt snapshot_cache path with
      | Some entry when same_snapshot_file entry.sce_stat stat -> Some entry.sce_state
      | None | Some _ -> None)
;;

let remember_snapshot ~stat path state =
  (* Bind only the identity sampled around the bytes that were decoded.
     Re-statting here could attach the old state to a concurrent replacement. *)
  Stdlib.Mutex.protect snapshot_cache_mutex (fun () ->
    Hashtbl.replace snapshot_cache path { sce_stat = stat; sce_state = state })
;;

(* What a strict commit left on disk once it crossed the durability barrier
   and published its pending queue: the revision, and the identities of the
   snapshot and the transition WAL. They are sampled right after the barrier
   and the WAL compaction, under the owner lock, and kept only once
   [after_commit] has returned, so a publication that raised is published by
   the next replay.

   The maintenance tick delivers answered Asks and finished compositions
   through [enqueue_stimulus_once_result], and its Ask pass replays every
   answered Ask whose Keeper is not running, on every tick. A replay that
   finds its source queued changes nothing, but the strict path could not tell bytes this process confirmed from bytes that followed a
   failed parent fsync. So it rewrote the snapshot with both fsyncs and
   published the pending queue to the SSE clients and the Librarian once per
   source per tick: 94 sources of twelve stopped Keepers on 2026-10-16, 940
   publications and 779 pairs of Librarian warnings in ten minutes (#43350).

   Every write that reaches the snapshot is a rename, so it changes the
   snapshot's identity, and a transition WAL that gained or lost rows changes
   its size or mtime. While both still match and the loaded state carries the
   recorded revision, the snapshot holds the bytes this process confirmed and
   announced and the WAL has not changed since, so a replay has nothing left
   to do. A write that reached either file, another writer and a restart all
   leave a mismatch, and the replay crosses the barrier again as before. A
   write that failed before its rename left the confirmed snapshot in place.
   This rests on what [snapshot_cache] rests on: under the owner lock no other
   writer replaces these files, and a freed inode is not reused with identical
   [size], [mtime] and [ctime] (ABA).

   Keyed by snapshot path like [snapshot_cache], and cleared alongside it by
   [forget_snapshot]. *)
type durable_confirmation =
  { dc_revision : int64
  ; dc_snapshot : Unix.stats
  ; dc_wal : Unix.stats option
  }

let durable_confirmations : (string, durable_confirmation) Hashtbl.t = Hashtbl.create 32
let durable_confirmations_mutex = Stdlib.Mutex.create ()

let forget_snapshot path =
  Stdlib.Mutex.protect snapshot_cache_mutex (fun () -> Hashtbl.remove snapshot_cache path);
  Stdlib.Mutex.protect durable_confirmations_mutex (fun () ->
    Hashtbl.remove durable_confirmations path)
;;

(* [Ok None] is an absent file. A path that cannot be inspected, or is not a
   regular file, says nothing about what was confirmed. *)
let regular_file_identity path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; _ } as stat -> Ok (Some stat)
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Error ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception (Unix.Unix_error _ | Sys_error _) -> Error ()
;;

let durable_identity owner =
  match
    ( regular_file_identity (snapshot_path_of_owner owner)
    , regular_file_identity (transition_wal_path_of_owner owner) )
  with
  | Ok (Some snapshot), Ok wal -> Some (snapshot, wal)
  | (Ok None | Error ()), (Ok _ | Error ()) | Ok (Some _), Error () -> None
;;

let same_file_identity recorded current =
  match recorded, current with
  | None, None -> true
  | Some recorded, Some current -> same_snapshot_file recorded current
  | None, Some _ | Some _, None -> false
;;

let sample_durable_confirmation owner state =
  Option.map
    (fun (snapshot, wal) ->
       { dc_revision = State.revision state; dc_snapshot = snapshot; dc_wal = wal })
    (durable_identity owner)
;;

(* [None] is a sample that could not be taken: the files just changed, so an
   earlier record no longer describes them either. *)
let keep_durable_confirmation owner confirmation =
  let path = snapshot_path_of_owner owner in
  Stdlib.Mutex.protect durable_confirmations_mutex (fun () ->
    match confirmation with
    | Some confirmation -> Hashtbl.replace durable_confirmations path confirmation
    | None -> Hashtbl.remove durable_confirmations path)
;;

let durably_confirmed owner state =
  match
    Stdlib.Mutex.protect durable_confirmations_mutex (fun () ->
      Hashtbl.find_opt durable_confirmations (snapshot_path_of_owner owner))
  with
  | None -> false
  | Some confirmation ->
    Int64.equal confirmation.dc_revision (State.revision state)
    &&
    (match durable_identity owner with
     | None -> false
     | Some (snapshot, wal) ->
       same_snapshot_file confirmation.dc_snapshot snapshot
       && same_file_identity confirmation.dc_wal wal)
;;

let save_state_unlocked_with ?(notify = true) ~save_snapshot owner state =
  let keeper_name = keeper_name_of_owner owner in
  let path = snapshot_path_of_owner owner in
  match
    save_snapshot path state
  with
  | Ok () ->
    (* The atomic writer does not return the written descriptor identity.
       Re-read once before caching; a post-write stat could name a replacement. *)
    forget_snapshot path;
    if notify then notify_state_change_observer owner;
    Ok ()
  | Error message ->
    (* The file may be half-written, gone, or untouched -- unknown is not a
       state to answer future reads from. *)
    forget_snapshot path;
    Error
      (Printf.sprintf
         "failed to persist keeper=%s path=%s: %s"
         keeper_name
         path
         message)
;;

let save_state_unlocked ?(notify = true) ?(before_write = fun () -> ()) owner state =
  save_state_unlocked_with
    ~notify
    ~save_snapshot:(save_snapshot_atomic_with ~before_write ~strict_parent_sync:false)
    owner
    state
;;

type snapshot_read_error_kind =
  | Invalid_path
  | Read_failed
  | Parse_failed
  | Incoherent_read

type snapshot_read_error =
  { kind : snapshot_read_error_kind
  ; path : string option
  ; message : string
  }

let snapshot_read_error_kind_to_string = function
  | Invalid_path -> "invalid_path"
  | Read_failed -> "read_failed"
  | Parse_failed -> "parse_failed"
  | Incoherent_read -> "incoherent_read"
;;

let undecodable_message ~path ~surface detail =
  Printf.sprintf "%s at %s cannot be decoded: %s" surface path detail
;;

type file_failure_cause =
  | Io_failure
  | Inspection_failure
  | Coherence_failure
  | Invalid_json
  | Invalid_content
  | Invalid_entry
  | Incomplete_wal_tail
  | Quarantine_incomplete

type read_failure =
  { cause : file_failure_cause
  ; detail : string
  ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
  }

let read_failure cause detail = { cause; detail; cleanup_failure = None }
let failure_detail_to_string ~detail ~cleanup_failure =
  match cleanup_failure with
  | None -> detail
  | Some cleanup -> Printf.sprintf "%s; descriptor cleanup failed: %s"
      detail (Fs_compat.private_jsonl_operation_failure_to_string cleanup)
;;

let read_failure_to_string (failure : read_failure) =
  failure_detail_to_string ~detail:failure.detail ~cleanup_failure:failure.cleanup_failure
;;

(* The parse and [of_json] run on the codec worker. A queue commit replaces
   the whole snapshot, so the next load of that owner decodes it again. The
   file's identity is checked before that wait: a commit that lands during the
   decode does not make the bytes already read incoherent. *)
let read_decoded_if_present ~of_json ~after_read path =
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
    | stat when stat.Unix.st_kind <> Unix.S_REG ->
        Error (read_failure Invalid_entry
          (Printf.sprintf "event queue snapshot at %s is not a regular file" path))
    | before ->
      (match Safe_ops.read_file_safe path with
       | Error message ->
         Error (read_failure Io_failure (Printf.sprintf "failed to read %s: %s" path message))
       | Ok bytes ->
         after_read ();
         let after = Unix.lstat path in
         if not (after.Unix.st_kind = Unix.S_REG && same_snapshot_file before after)
         then Error (read_failure Coherence_failure
           (Printf.sprintf "event queue snapshot changed while reading %s" path))
         else
           (match
              Keeper_event_queue_snapshot_codec.decode
                (fun bytes ->
                   match Yojson.Safe.from_string bytes with
                   | json -> Ok (of_json json)
                   | exception Yojson.Json_error detail -> Error detail)
                bytes
            with
            | Ok decoded -> Ok (Some (decoded, before))
            | Error detail ->
              Error
                (read_failure Invalid_json
                   (Printf.sprintf "event queue snapshot at %s contains invalid JSON: %s"
                      path detail))))
  with
  | (Unix.Unix_error _ | Sys_error _ | Eio.Io _) as exn ->
    Error (read_failure Inspection_failure
      (Printf.sprintf "failed to inspect %s: %s" path (Printexc.to_string exn)))
;;

let schema_field = function
  | `Assoc fields ->
    (match List.assoc_opt "schema" fields with
     | Some (`String schema) ->
       (* #25867: the payload marker IS the store generation. Read it into
          the registry type and compare against what this binary writes, so
          a foreign-generation store fails here with the two generations
          named — not as a generic shape error rows later, and not as a
          silent discard of current bytes. *)
       if String.equal schema Keeper_event_queue_schema.state
       then Ok ()
       else
         Error
           (Keeper_event_queue_schema.describe_mismatch
              { store = "snapshot"
              ; path = "state payload"
              ; actual = schema
              ; expected = Keeper_event_queue_schema.state
              })
     | Some _ -> Error "snapshot schema must be a string"
     | None -> Error "snapshot missing required field schema")
  | _ -> Error "snapshot must be a JSON object"
;;

type primary_snapshot =
  | Primary_absent
  | Primary_current of State.t

module Transfer_owner = Keeper_event_queue_transition_laws.TransferOwner

let accepts_transfer owner side (transfer : State.accepted_transfer) =
  Transfer_owner.accepts String.equal side (keeper_name_of_owner owner)
    transfer.from_keeper transfer.to_keeper
;;

let transition_belongs_to owner =
  Keeper_event_queue_operation_owner.receipt ~keeper_name:(keeper_name_of_owner owner)
;;

let projected_belongs_to owner = function
  | State.Current_receipt receipt -> transition_belongs_to owner receipt
  | State.Projected_witness witness ->
    Keeper_event_queue_operation_owner.witness ~keeper_name:(keeper_name_of_owner owner) witness
;;

(* Bind the decoded state to its storage owner before caching it or using
   a WAL pre-state. Accepted target projections retain the original source
   Keeper and must be checked in the opposite direction. *)
let owned_state_of_yojson owner json =
  let open Result.Syntax in
  let* state = State.of_yojson json in
  if List.for_all (projected_belongs_to owner) (State.projected_dispositions state)
     && List.for_all (fun (entry : State.outbox_entry) -> transition_belongs_to owner entry.receipt)
          (State.transition_outbox state)
     && List.for_all (accepts_transfer owner Incoming) (State.accepted_transfer_projections state)
  then Ok state
  else Error "event queue operation does not belong to this Keeper or source"
;;

let read_primary_current_unlocked ?(after_read = fun () -> ()) owner =
  let path = snapshot_path_of_owner owner in
  Atomic.incr snapshot_cache_read_counter;
  match cached_snapshot path with
  | Some state ->
    Atomic.incr snapshot_cache_hit_counter;
    Ok (Primary_current state)
  | None ->
  let of_json json =
    Result.bind (schema_field json) (fun () -> owned_state_of_yojson owner json)
  in
  match read_decoded_if_present ~of_json ~after_read path with
  | Error _ as error -> error
  | Ok None ->
    forget_snapshot path;
    Ok Primary_absent
  | Ok (Some (decoded, stat)) ->
    (* A present snapshot remains authoritative even when this binary cannot
       decode it. Only physical absence permits WAL-only reconstruction.
       Returning an error prevents any later transform from overwriting its
       pending sources and disposition evidence with an empty state. *)
    (match decoded with
     | Error detail ->
       Error (read_failure Invalid_content
         (Printf.sprintf "event queue snapshot at %s cannot be decoded; \
                         snapshot and transition WAL retained: %s" path detail))
     | Ok state ->
       remember_snapshot ~stat path state;
       Ok (Primary_current state))
;;

let read_primary_unlocked ?after_read owner =
  let open Result.Syntax in
  let* () = Quarantine.guard ~snapshot:(snapshot_path_of_owner owner)
    |> Result.map_error Quarantine.guard_failure_to_string in
  read_primary_current_unlocked ?after_read owner
  |> Result.map_error read_failure_to_string
;;

let bump_revision state =
  if Int64.equal (State.revision state) Int64.max_int
  then Error "event queue revision exhausted"
  else Ok (State.with_revision (Int64.succ (State.revision state)) state)
;;

let transition_wal_schema = Keeper_event_queue_schema.transition_wal

type transition_wal_row =
  { pre_state : State.t
  ; outbox_entry : State.outbox_entry
  }

let transition_wal_entry_to_line owner ~pre_state outbox_entry =
  `Assoc
    [ "schema", `String transition_wal_schema
    ; "base_path", `String (Owner_lock.base_path owner)
    ; "keeper_name", `String (keeper_name_of_owner owner)
    ; "pre_state", State.to_yojson pre_state
    ; "outbox_entry", State.outbox_entry_to_yojson outbox_entry
    ]
  |> Keeper_event_queue_encoding.line
  |> fun row -> row ^ "\n"
;;

(* Readback must preserve field order, signed zero and damaged siblings.
   A NaN already present in an unrelated row can survive a round trip. *)
let same_snapshot first second =
  let rec same (a : Yojson.Safe.t) (b : Yojson.Safe.t) =
    match a, b with
    | `Assoc left, `Assoc right ->
      List.equal (fun (k, x) (l, y) -> String.equal k l && same x y) left right
    | `List left, `List right -> List.equal same left right
    | `Float x, `Float y -> Keeper_event_queue_time.same_clock x y
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `String _), _ -> a = b
    | (`Assoc _ | `List _ | `Float _), _ -> false
  in
  first == second || same (State.to_yojson first) (State.to_yojson second)
;;

let same_entry (a : State.outbox_entry) (b : State.outbox_entry) =
  State.transition_receipt_equal a.receipt b.receipt
  && List.equal Keeper_event_queue_time.exact a.stimuli b.stimuli
;;

let validate_transition_wal_row pre_state outbox_entry =
  let prior_outbox = State.transition_outbox pre_state in
  if
    List.exists
      (fun (existing : State.outbox_entry) ->
         String.equal existing.receipt.transition_id outbox_entry.State.receipt.transition_id)
      prior_outbox
  then Error "transition WAL pre-state already contains this outbox entry"
  else
    match State.replay_transition_outbox_entry outbox_entry pre_state with
    | Ok replayed
      when List.equal same_entry (State.transition_outbox replayed) (prior_outbox @ [ outbox_entry ]) ->
      Ok { pre_state; outbox_entry }
    | Ok _ -> Error "transition WAL pre-state does not produce its exact outbox entry"
    | Error detail -> Error ("transition WAL pre-state is invalid: " ^ detail)
;;

let transition_wal_entry_of_json owner = function
  | `Assoc fields ->
    (match List.assoc_opt "schema" fields with
     | Some (`String schema) when String.equal schema transition_wal_schema ->
       let open Result.Syntax in
       let* () =
         Json_decode_fields.object_members
           ~context:"transition WAL row"
           ~required:[ "schema"; "base_path"; "keeper_name"; "pre_state"; "outbox_entry" ]
           fields
       in
       let names key expected =
         match List.assoc key fields with
         | `String value -> String.equal value expected
         | _ -> false
       in
       if
         not
           (names "base_path" (Owner_lock.base_path owner)
            && names "keeper_name" (keeper_name_of_owner owner))
       then Error "transition WAL row owner does not match its Keeper lane"
       else
         let* pre_state = owned_state_of_yojson owner (List.assoc "pre_state" fields) in
         let* outbox_entry = State.outbox_entry_of_yojson (List.assoc "outbox_entry" fields) in
         if transition_belongs_to owner outbox_entry.receipt
         then validate_transition_wal_row pre_state outbox_entry
         else Error "transition WAL operation does not belong to this Keeper or source"
     | Some (`String schema) ->
       Error (Printf.sprintf "unsupported transition WAL schema: %s" schema)
     | Some _ | None -> Error "transition WAL schema must be a string")
  | _ -> Error "transition WAL row must be a JSON object"
;;

let replay_transition_wal_bytes ~wal_only owner state bytes =
  let row_in_outbox (entry : State.outbox_entry) st =
    List.exists
      (same_entry entry)
      (State.transition_outbox st)
  in
  let row_is_already_projected (entry : State.outbox_entry) st =
    not
      (List.exists
         (fun (existing : State.outbox_entry) ->
            State.transition_receipt_equal existing.receipt entry.receipt)
         (State.transition_outbox st))
    && State.transition_receipt_is_projected entry.receipt st
  in
  let rec parse_rows acc = function
    | [] | [ "" ] -> Ok (List.rev acc)
    | "" :: _ -> Error (read_failure Invalid_content "transition WAL contains an empty row")
    | line :: rest ->
      (match
         try Ok (Yojson.Safe.from_string line) with
         | Yojson.Json_error detail -> Error detail
       with
       | Error detail ->
         Error (read_failure Invalid_json ("invalid transition WAL JSON: " ^ detail))
       | Ok json ->
         (match transition_wal_entry_of_json owner json with
          | Error detail -> Error (read_failure Invalid_content detail)
          | Ok row -> parse_rows (row :: acc) rest))
  in
  match parse_rows [] (String.split_on_char '\n' bytes) with
  | Error _ as error -> error
  | Ok [] -> Ok (state, false)
  | Ok rows ->
    let module Coverage = Keeper_event_queue_transition_laws.Coverage in
    (* Coverage is relative to the snapshot we opened. A copy reconstructed
       earlier in this replay cannot justify retiring anything on disk.
       An unprojected entry already copied into that snapshot can. *)
    let annotate row =
      let entry = row.outbox_entry in
      let older = Int64.compare (State.revision row.pre_state) (State.revision state) < 0 in
      let projected = row_is_already_projected entry state in
      let copied = row_in_outbox entry state in
      let retained_id = older && not (projected || copied)
        && State.transition_id_is_evicted entry.receipt.transition_id state in
      row, Coverage.classify (not wal_only) projected copied older retained_id
    in
    let annotated = List.map annotate rows in
    let rec replay ~first current = function
      | [] -> Ok (current, Coverage.may_retire snd annotated)
      | (_, (Coverage.Copied | Coverage.Projected | Coverage.Displaced)) :: rest ->
        replay ~first:false current rest
      | ({pre_state; outbox_entry = entry}, Coverage.Replay) :: rest ->
        let current = if wal_only && first then pre_state else current in
        if not (row_is_already_projected entry current || row_in_outbox entry current
                || same_snapshot current pre_state)
        then Error (read_failure Invalid_content
          "transition WAL pre-state conflicts with its durable snapshot")
        else
          match State.replay_transition_outbox_entry entry current with
          | Error detail -> Error (read_failure Invalid_content detail)
          | Ok next_state -> replay ~first:false next_state rest
    in
    replay ~first:true state annotated
;;

let read_and_replay_wal_unlocked ~wal_only ~path ~surface owner state =
  (* The generic JSONL reader follows paths and treats ENOENT at offset zero
     as an empty stream. Queue state instead rejects a present indirect or
     non-regular entry, including a dangling link, before that reader runs. *)
  match inspect_path_kind path with
  | Ok Fs_compat.Exact_missing when not wal_only -> Ok (state, false)
  | Ok (Fs_compat.Exact_missing | Fs_compat.Exact_kind Unix.S_REG) ->
    let replay_slice slice =
      match slice.Fs_compat.Private_jsonl_slice.bytes with
      | "" -> Ok (state, false)
      | bytes ->
         (* Each row carries the whole queue it was written against. *)
         (match
            Keeper_event_queue_snapshot_codec.decode
              (replay_transition_wal_bytes ~wal_only owner state) bytes
          with
          | Error failure ->
            Error
              { failure with detail = undecodable_message ~path ~surface failure.detail }
          | Ok replayed -> Ok replayed)
    in
    let slice_failure ?cleanup_failure error =
      let cause = match error with
        | Fs_compat.Private_jsonl_slice.Incomplete_tail _ -> Incomplete_wal_tail
        | Non_regular_file _ -> Invalid_entry
        | Io_failed _ -> Io_failure
        | Negative_offset _ | Missing_file_after_offset _ | Offset_beyond_end _
        | Offset_not_at_row_boundary _ -> Coherence_failure
      in
      let detail = Printf.sprintf "failed to read %s keeper=%s path=%s: %s"
        surface (keeper_name_of_owner owner) path
        (Fs_compat.Private_jsonl_slice.error_to_string error) in
      Error { cause; detail; cleanup_failure }
    in
    (match Fs_compat.read_private_jsonl_slice_locked_result path ~from:0 with
     | Private_file_failed error -> slice_failure error
     | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
       slice_failure ~cleanup_failure error
     | Private_file_succeeded slice -> replay_slice slice
     | Private_file_succeeded_with_cleanup_failure
         { value = slice; cleanup_failure } ->
       Log.Keeper.error
         "%s read succeeded with descriptor cleanup failure keeper=%s path=%s: %s"
         surface
         (keeper_name_of_owner owner)
         path
         (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
       replay_slice slice
       |> Result.map_error (fun failure -> { failure with cleanup_failure = Some cleanup_failure }))
  | Ok (Fs_compat.Exact_kind
          (Unix.S_DIR | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK)) ->
    Error (read_failure Invalid_entry (Printf.sprintf "%s at %s is not a regular file" surface path))
  | Ok Fs_compat.Exact_unknown ->
    Error (read_failure Inspection_failure ("could not inspect event queue path: " ^ path))
  | Error detail -> Error (read_failure Inspection_failure detail)
;;

let replay_wal_unlocked ~sync ~wal_only ~path ~surface owner state =
  match read_and_replay_wal_unlocked ~wal_only ~path ~surface owner state with
  | Error failure -> Error (read_failure_to_string failure)
  | Ok (replayed, all_rows_covered) ->
    if all_rows_covered
    then
      (* A snapshot containing every transition, including entries still
         awaiting projection, may follow a failed sync. Confirm it before
         retiring the log or allowing another mutation to extend it. *)
      compact_wal_unlocked ~sync ~surface ~path owner |> Result.map (fun () -> replayed)
    else Ok replayed
;;

let replay_wal_read_only_unlocked ~wal_only ~path ~surface owner state =
  read_and_replay_wal_unlocked ~wal_only ~path ~surface owner state |> Result.map fst
;;

let replay_transition_wal_unlocked ~sync ?(wal_only = false) owner state =
  replay_wal_unlocked ~sync
    ~wal_only
    ~path:(transition_wal_path_of_owner owner)
    ~surface:"transition WAL"
    owner
    state
;;

let replay_transition_wal_read_only_unlocked ?(wal_only = false) owner state =
  replay_wal_read_only_unlocked
    ~wal_only
    ~path:(transition_wal_path_of_owner owner)
    ~surface:"transition WAL"
    owner
    state
;;

let load_state_unlocked ?after_read ?(sync = Fs_compat.sync_file_and_parent_strict) owner =
  match read_primary_unlocked ?after_read owner with
  | Error _ as error -> error
  | Ok (Primary_current state) -> replay_transition_wal_unlocked ~sync owner state
  | Ok Primary_absent ->
      replay_transition_wal_unlocked ~sync ~wal_only:true owner State.empty
;;

let load_exception owner = function
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "event queue state load raised keeper=%s path=%s: %s"
         (keeper_name_of_owner owner)
         (snapshot_path_of_owner owner)
         (Printexc.to_string exn))
;;

let load_state_result ~base_path ~keeper_name =
  match resolve_owner ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok owner ->
    (try Owner_lock.with_durable_lock owner (fun () -> load_state_unlocked owner) with
     | exn -> load_exception owner exn)
;;

type durable_file =
  | Snapshot
  | Transition_wal
  | Quarantine_intent

type file_failure =
  { file : durable_file
  ; path : string
  ; cause : file_failure_cause
  ; detail : string
  ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
  }

type state_failure =
  | State_missing of string
  | File_rejected of file_failure

type read_only_failure =
  | Owner_unresolved of string
  | Read_raised of string
  | State_failed of state_failure

type recovery_decision =
  | Refuse_recovery
  | Start_quarantine
  | Resume_quarantine

let recovery_decision = function
  | Owner_unresolved _ | Read_raised _ | State_failed (State_missing _) -> Refuse_recovery
  | State_failed (File_rejected { cleanup_failure = Some _; _ }) -> Refuse_recovery
  | State_failed (File_rejected { file; cause; cleanup_failure = None; _ }) ->
    match file, cause with
    | Quarantine_intent, Quarantine_incomplete -> Resume_quarantine
    | (Snapshot | Transition_wal),
        (Invalid_json | Invalid_content | Invalid_entry | Incomplete_wal_tail) -> Start_quarantine
    | Quarantine_intent,
        (Io_failure | Inspection_failure | Coherence_failure | Invalid_json
        | Invalid_content | Invalid_entry | Incomplete_wal_tail)
    | (Snapshot | Transition_wal),
        (Io_failure | Inspection_failure | Coherence_failure | Quarantine_incomplete) -> Refuse_recovery
;;

let state_failure_to_string = function
  | State_missing detail -> detail
  | File_rejected { detail; cleanup_failure; _ } ->
    failure_detail_to_string ~detail ~cleanup_failure
;;

let read_only_failure_to_string = function
  | Owner_unresolved detail | Read_raised detail -> detail
  | State_failed failure -> state_failure_to_string failure
;;

(* The one read-only read. A failure names its file or incomplete quarantine
   record, so boot and preflight share the same recovery authority. *)
let read_state_read_only_classified_unlocked ?after_read ~require_existing owner =
  let rejected file path (failure : read_failure) =
    File_rejected { file; path; cause = failure.cause; detail = failure.detail;
      cleanup_failure = failure.cleanup_failure } in
  let wal_rejected failure =
    rejected Transition_wal (transition_wal_path_of_owner owner) failure
  in
  let guard_rejected failure =
    let cause = match failure with
      | Quarantine.Intent_present _ -> Quarantine_incomplete
      | Quarantine.Inspection_failed _ -> Inspection_failure in
    rejected Quarantine_intent (Quarantine.path ~snapshot:(snapshot_path_of_owner owner))
      (read_failure cause (Quarantine.guard_failure_to_string failure))
  in
  let read () =
    match Quarantine.guard ~snapshot:(snapshot_path_of_owner owner) with
    | Error failure -> Error (guard_rejected failure)
    | Ok () ->
  match read_primary_current_unlocked ?after_read owner with
    | Error failure -> Error (rejected Snapshot (snapshot_path_of_owner owner) failure)
    | Ok (Primary_current state) ->
    replay_transition_wal_read_only_unlocked owner state |> Result.map_error wal_rejected
    | Ok Primary_absent ->
    (match path_exists_exact (transition_wal_path_of_owner owner) with
     | Error detail -> Error (wal_rejected (read_failure Inspection_failure detail))
     | Ok false when require_existing ->
       Error
         (State_missing
            (Printf.sprintf
               "event queue durable state is missing keeper=%s snapshot_path=%s wal_path=%s"
               (keeper_name_of_owner owner)
               (snapshot_path_of_owner owner)
               (transition_wal_path_of_owner owner)))
     | Ok false | Ok true ->
       replay_transition_wal_read_only_unlocked
         ~wal_only:true
         owner
         State.empty
       |> Result.map_error wal_rejected)
  in
  let result = read () in
  (* Lock-free observers may overlap a quarantine beginning after the first
     guard check. Do not publish that sample as ordinary queue authority. *)
  match result, Quarantine.guard ~snapshot:(snapshot_path_of_owner owner) with
  | (Ok _ | Error _), Ok () -> result
  | Ok _, Error failure -> Error (guard_rejected failure)
  | Error original, Error failure ->
    (* A journal appearing after an operational/cleanup failure cannot
       erase that failure and promote this observation to explicit resume. *)
    (match recovery_decision (State_failed original) with
     | Refuse_recovery -> Error original
     | Start_quarantine | Resume_quarantine -> Error (guard_rejected failure))
;;

let read_state_read_only_unlocked ~require_existing owner =
  read_state_read_only_classified_unlocked ~require_existing owner
  |> Result.map_error state_failure_to_string
;;

(* Cross-process read-only validation retries a bounded number of times when a
   concurrent OS process moves the specific file that failed (or replaces the
   snapshot before WAL pre-state replay). Each attempt acquires and releases
   the in-process owner lock independently, and Eio callers cooperatively yield
   between retries so sibling fibers and cancellation remain responsive. *)
let max_settled_read_retries = 8

let settled_failure_may_reflect_concurrent_write ~snapshot_changed ~wal_changed = function
  | State_missing _ -> snapshot_changed || wal_changed
  | File_rejected { cleanup_failure = Some _; _ } -> false
  | File_rejected { file; cause; cleanup_failure = None; _ } ->
    (match file, cause with
     | Quarantine_intent,
         ( Io_failure | Inspection_failure | Coherence_failure | Invalid_json
         | Invalid_content | Invalid_entry | Incomplete_wal_tail
         | Quarantine_incomplete ) -> false
     | Snapshot, Quarantine_incomplete -> false
     | Snapshot,
         ( Io_failure | Inspection_failure | Coherence_failure | Invalid_json
         | Invalid_content | Invalid_entry | Incomplete_wal_tail ) ->
       snapshot_changed
     | Transition_wal, Quarantine_incomplete -> false
     | Transition_wal, Invalid_content -> wal_changed || snapshot_changed
     | Transition_wal,
         ( Io_failure | Inspection_failure | Coherence_failure | Invalid_json
         | Invalid_entry | Incomplete_wal_tail ) ->
       wal_changed)
;;

let settled_retry_exhausted_failure ~attempts owner failure =
  let file, path =
    match failure with
    | File_rejected { file; path; _ } -> file, path
    | State_missing _ -> Snapshot, snapshot_path_of_owner owner
  in
  File_rejected
    { file
    ; path
    ; cause = Coherence_failure
    ; detail =
        Printf.sprintf
          "event queue state kept changing during read-only validation keeper=%s after %d attempts; try again once the other process stops writing: %s"
          (keeper_name_of_owner owner)
          attempts
          (state_failure_to_string failure)
    ; cleanup_failure = None
    }
;;

type settled_read_step =
  | Settled of (State.t, state_failure) result
  | Retry_after_concurrent_change of state_failure

let read_existing_attempt_unlocked ?after_read owner =
  let sample () =
    regular_file_identity (snapshot_path_of_owner owner),
    regular_file_identity (transition_wal_path_of_owner owner)
  in
  let same_file before after =
    match before, after with
    | Ok before, Ok after -> same_file_identity before after
    | Error (), Error () -> true
    | Ok _, Error () | Error (), Ok _ -> false
  in
  let snapshot_before, wal_before = sample () in
  match read_state_read_only_classified_unlocked ?after_read ~require_existing:true owner with
  | Ok _ as read -> Settled read
  | Error failure ->
    let snapshot_after, wal_after = sample () in
    let snapshot_changed = not (same_file snapshot_before snapshot_after) in
    let wal_changed = not (same_file wal_before wal_after) in
    if settled_failure_may_reflect_concurrent_write ~snapshot_changed ~wal_changed failure
    then Retry_after_concurrent_change failure
    else Settled (Error failure)
;;

let read_existing_settled ?after_read ~before_reread owner =
  let max_attempts = max_settled_read_retries + 1 in
  let rec loop attempt =
    match
      Owner_lock.with_durable_lock owner (fun () ->
        read_existing_attempt_unlocked ?after_read owner)
    with
    | Settled result -> result
    | Retry_after_concurrent_change failure ->
      if attempt >= max_attempts
      then Error (settled_retry_exhausted_failure ~attempts:attempt owner failure)
      else (
        (match Eio_guard.execution_context () with
         | Eio_guard.Eio_fiber -> Eio.Fiber.yield ()
         | Eio_guard.Non_eio -> ());
        before_reread ();
        loop (attempt + 1))
  in
  loop 1
;;

let validate_existing_state_with ?after_read ~before_reread ~base_path ~keeper_name () =
  match resolve_owner ~base_path ~keeper_name with
  | Error detail -> Error (Owner_unresolved detail)
  | Ok owner ->
    (try
       read_existing_settled ?after_read ~before_reread owner
       |> Result.map_error (fun failure -> State_failed failure)
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Error
         (Read_raised
            (Printf.sprintf
               "event queue read-only validation raised keeper=%s path=%s: %s"
               (keeper_name_of_owner owner)
               (snapshot_path_of_owner owner)
               (Printexc.to_string exn))))
;;

let validate_existing_state_read_only_classified_result ~base_path ~keeper_name =
  validate_existing_state_with ~before_reread:ignore ~base_path ~keeper_name ()
;;

let validate_existing_state_read_only_result ~base_path ~keeper_name =
  validate_existing_state_read_only_classified_result ~base_path ~keeper_name
  |> Result.map_error read_only_failure_to_string
;;

type read_only_observation_error =
  | Observation_read_failed of string
  | Observation_changed of
      { keeper_name : string
      ; first_revision : int64
      ; second_revision : int64
      }

let read_only_observation_error_to_string = function
  | Observation_read_failed message -> message
  | Observation_changed { keeper_name; first_revision; second_revision } ->
    Printf.sprintf
      "event queue changed during lock-free observation keeper=%s first_revision=%Ld second_revision=%Ld"
      keeper_name
      first_revision
      second_revision
;;

let stable_read_only_observation ~keeper_name first second =
  if same_snapshot first second
  then Ok second
  else
    Error
      (Observation_changed
         { keeper_name
         ; first_revision = State.revision first
         ; second_revision = State.revision second
         })
;;

let observe_state_read_only_typed_with ~between_samples ~base_path ~keeper_name =
  match resolve_owner ~base_path ~keeper_name with
  | Error message -> Error (Observation_read_failed message)
  | Ok owner ->
    (try
       Result.bind
         (read_state_read_only_unlocked ~require_existing:false owner
          |> Result.map_error (fun message -> Observation_read_failed message))
         (fun first ->
            between_samples ();
            Result.bind
              (read_state_read_only_unlocked ~require_existing:false owner
               |> Result.map_error (fun message -> Observation_read_failed message))
              (stable_read_only_observation ~keeper_name first))
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Error
         (Observation_read_failed
            (Printf.sprintf
               "event queue lock-free observation raised keeper=%s path=%s: %s"
               (keeper_name_of_owner owner)
               (snapshot_path_of_owner owner)
               (Printexc.to_string exn))))
;;

type moved_aside =
  { path : string
  ; rejected_path : string
  ; moved_with : (string * string) option
  }

(* The durable intent is the refusal authority across every partial move,
   including a crash after both originals disappeared. Only explicit quarantine
   enters this recovery path; ordinary loaders never complete it implicitly. *)
let move_aside_with ~after_read ~sync_intent ~rename ~before_clear ~base_path ~keeper_name ~rejected_path_of =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  let snapshot = snapshot_path_of_owner owner in
  let wal = transition_wal_path_of_owner owner in
  try
    Owner_lock.with_durable_lock owner (fun () ->
      let* intent =
        match read_state_read_only_classified_unlocked ?after_read ~require_existing:true owner with
        | Ok (_ : State.t) -> Error "the event queue decodes now; it was left in place"
        | Error failure ->
          match recovery_decision (State_failed failure) with
          | Refuse_recovery -> Error (state_failure_to_string failure)
          | Resume_quarantine ->
            let* existing = Quarantine.read ~snapshot ~wal in
            (match existing with
             | Some intent -> Ok intent
             | None -> Error "the event queue quarantine intent disappeared; nothing was moved")
          | Start_quarantine ->
            (match failure with
             | File_rejected {file=Snapshot; _} ->
               Quarantine.start ~snapshot ~wal ~rejected:Quarantine.Snapshot ~rejected_path_of
             | File_rejected {file=Transition_wal; _} ->
               Quarantine.start ~snapshot ~wal ~rejected:Quarantine.Transition_wal ~rejected_path_of
             | State_missing _ | File_rejected {file=Quarantine_intent; _} ->
               Error (state_failure_to_string failure))
      in
      forget_snapshot snapshot;
      let* moved = Quarantine.finish ~sync_intent ~rename ~before_clear ~snapshot ~wal intent in
      Ok {path=moved.path; rejected_path=moved.rejected_path; moved_with=moved.moved_with})
    |> Result.map_error (fun detail -> Printf.sprintf "event queue quarantine keeper=%s intent=%s: %s"
      keeper_name (Quarantine.path ~snapshot) detail)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printf.sprintf "event queue quarantine failed keeper=%s intent=%s: %s"
      keeper_name (Quarantine.path ~snapshot) (Printexc.to_string exn))
;;

let move_aside_undecodable_result ~base_path ~keeper_name ~rejected_path_of =
  move_aside_with ~after_read:None ~sync_intent:Fs_compat.sync_file_and_parent_strict
    ~rename:Fs_compat.rename_noreplace ~before_clear:(fun () -> ())
    ~base_path ~keeper_name ~rejected_path_of
;;

let load_with_projection ~projection ~base_path ~keeper_name =
  load_state_result ~base_path ~keeper_name |> Result.map projection
;;

(* Every commit runs its [after_commit] under the owner lock, so [f] sees the
   durable pending queue with no commit between the read and [f]. *)
let with_pending_locked_for_owner owner f =
  Owner_lock.with_durable_lock owner (fun () ->
      let read =
        try load_state_unlocked owner |> Result.map State.pending with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Error
            (Printf.sprintf
               "event queue locked pending read raised keeper=%s path=%s: %s"
               (keeper_name_of_owner owner)
               (snapshot_path_of_owner owner)
               (Printexc.to_string exn))
      in
      Result.map f read)
;;

let load_result ~base_path ~keeper_name =
  load_with_projection ~projection:State.pending ~base_path ~keeper_name
;;

let load_pending_result ~base_path ~keeper_name =
  load_result ~base_path ~keeper_name
;;

type 'pending with_read_errors =
  { pending : 'pending
  ; read_errors : snapshot_read_error list
  }

type snapshot_with_errors = Keeper_event_queue.t with_read_errors
type selections_with_errors = State.pending_selection list with_read_errors

let diagnose_snapshot_read_error ~base_path ~keeper_name message =
  match resolve_owner ~base_path ~keeper_name with
  | Error invalid -> [ { kind = Invalid_path; path = None; message = invalid } ]
  | Ok owner ->
    let primary = snapshot_path_of_owner owner in
    let inspect path =
      try
        if not (Sys.file_exists path)
        then None
        else
          match Safe_ops.read_json_file_safe path with
          | Error read_message ->
            Some { kind = Read_failed; path = Some path; message = read_message }
          | Ok _ -> Some { kind = Parse_failed; path = Some path; message }
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Some
          { kind = Read_failed
          ; path = Some path
          ; message = Printexc.to_string exn
          }
    in
    (match inspect primary with
     | Some error -> [ error ]
     | None -> [ { kind = Parse_failed; path = None; message } ])
;;

let selections_of_load ~base_path ~keeper_name = function
  | Ok state -> { pending = State.pending_selections state; read_errors = [] }
  | Error message ->
    { pending = []
    ; read_errors = diagnose_snapshot_read_error ~base_path ~keeper_name message
    }
;;

let load_selections_with_errors ~base_path ~keeper_name =
  load_state_result ~base_path ~keeper_name
  |> selections_of_load ~base_path ~keeper_name
;;

(* Never park the batch worker on a queue owner. Return the unread suffix
   at the first contested lock so the calling fiber can wait cooperatively.
   Check cancellation between owners, never in the middle of WAL retirement. *)
let load_selections_with_contention ~on_contention ~base_path names =
  let try_read keeper_name =
    match resolve_owner ~base_path ~keeper_name with
    | Error _ as error -> Some error
    | Ok owner ->
      (try Owner_lock.try_with_durable_lock owner (fun () -> load_state_unlocked owner) with
       | exn -> Some (load_exception owner exn))
  in
  let rec scan ~check rev names =
    check ();
    match names with
    | [] -> rev, []
    | keeper_name :: rest ->
      (match try_read keeper_name with
       | None -> rev, names
       | Some state ->
         let result = selections_of_load ~base_path ~keeper_name state in
         scan ~check (result :: rev) rest)
  in
  let one keeper_name = load_selections_with_errors ~base_path ~keeper_name in
  let rec collect rev names =
    Eio_guard.check_if_ready ();
    match names with
    | [] -> List.rev rev
    | [ keeper_name ] -> collect (one keeper_name :: rev) []
    | _ :: _ :: _ ->
      let rev, remaining =
        Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__
          (fun ~check -> scan ~check rev names)
      in
      (match remaining with
       | [] -> List.rev rev
       | keeper_name :: rest ->
         on_contention keeper_name;
         collect (one keeper_name :: rev) rest)
  in
  match Eio_guard.execution_context () with
  | Non_eio -> List.map one names
  | Eio_fiber -> collect [] names
;;

let load_selections_for_keepers ~base_path names =
  load_selections_with_contention ~on_contention:ignore ~base_path names
;;

let observe_state_result_with ~between_samples ~base_path ~keeper_name =
  match
    observe_state_read_only_typed_with
      ~between_samples
      ~base_path
      ~keeper_name
  with
  | Ok state -> Ok state
  | Error (Observation_read_failed message) ->
    Error (diagnose_snapshot_read_error ~base_path ~keeper_name message)
  | Error (Observation_changed _ as error) ->
    Error
      [ { kind = Incoherent_read
        ; path = None
        ; message = read_only_observation_error_to_string error
        }
      ]
;;

let observe_state_result ~base_path ~keeper_name =
  observe_state_result_with ~between_samples:(fun () -> ()) ~base_path ~keeper_name
;;

let observe_snapshot_with_errors_with ~between_samples ~base_path ~keeper_name =
  match observe_state_result_with ~between_samples ~base_path ~keeper_name with
  | Ok state -> { pending = State.pending state; read_errors = [] }
  | Error read_errors -> { pending = Keeper_event_queue.empty; read_errors }
;;

let observe_snapshot_with_errors ~base_path ~keeper_name =
  observe_snapshot_with_errors_with
    ~between_samples:(fun () -> ())
    ~base_path
    ~keeper_name
;;


type durable_discovery_issue =
  | Discovery_unavailable of { directory_entry : string option; detail : string }
  | Invalid_keeper_directory of { directory_entry : string; detail : string }

type durable_state_discovery =
  { keeper_names : string list
  ; read_error : string option
  ; issues : durable_discovery_issue list
  }

let durable_state_discovery keeper_names issues =
  let describe = function
    | Discovery_unavailable { detail; _ } -> detail
    | Invalid_keeper_directory { directory_entry; detail } ->
      Printf.sprintf
        "invalid Keeper directory %S with durable event queue state (stop the server, \
         then move it, %s.json beside it and config/keepers/%s.toml out of the .masc \
         directory): %s"
        directory_entry
        directory_entry
        directory_entry
        detail
  in
  let read_error =
    match issues with
    | [] -> None
    | _ :: _ -> Some (String.concat "; " (List.map describe issues))
  in
  { keeper_names; read_error; issues }
;;

(* One listing asks the disk about every entry of the keepers directory and
   about three files of every Keeper: about 390 [lstat] calls for 201 entries
   and 61 Keepers (2026-12-22). They go as one blocking job. Asked one by one
   from a fiber, each was its own trip to a system thread and back, and the
   dashboard, health and recovery loops all take this listing. *)
let discover_keeper_names_with_durable_state ~base_path =
  let unavailable detail =
    durable_state_discovery [] [ Discovery_unavailable { directory_entry = None; detail } ]
  in
  let directory_kind path =
    match inspect_path_kind path with
    | Error _ as error -> error
    | Ok Fs_compat.Exact_missing -> Ok Fs_compat.Missing
    | Ok (Fs_compat.Exact_kind Unix.S_DIR) -> Ok Fs_compat.Directory
    | Ok (Fs_compat.Exact_kind Unix.S_LNK) ->
      (match inspect_path_kind ~follow:true path with
       | Ok (Fs_compat.Exact_kind Unix.S_DIR) -> Ok Fs_compat.Directory
       | Ok (Fs_compat.Exact_kind
               (Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK)) -> Ok Fs_compat.Other
       | Ok Fs_compat.Exact_missing | Ok Fs_compat.Exact_unknown ->
         Error ("could not follow event queue directory: " ^ path)
       | Error _ as error -> error)
    | Ok (Fs_compat.Exact_kind
            (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK)) -> Ok Fs_compat.Other
    | Ok Fs_compat.Exact_unknown -> Error ("could not inspect event queue directory: " ^ path)
  in
  let holds_durable_state keeper_dir =
    Result.bind (directory_kind keeper_dir) (function
      | Fs_compat.Missing | Fs_compat.Other -> Ok false
      | Fs_compat.Directory ->
        durable_paths_exist
          (Filename.concat keeper_dir snapshot_filename)
          (Filename.concat keeper_dir transition_wal_filename))
  in
  let discover_entry ~keepers_dir (names, issues) name =
    match holds_durable_state (Filename.concat keepers_dir name) with
    | Error detail ->
      names, Discovery_unavailable { directory_entry = Some name; detail } :: issues
    | Ok false -> names, issues
    | Ok true ->
      (match Keeper_id.Keeper_name.of_string name with
       | Ok keeper_name -> Keeper_id.Keeper_name.to_string keeper_name :: names, issues
       | Error detail ->
         names, Invalid_keeper_directory { directory_entry = name; detail } :: issues)
  in
  let discover ~keepers_dir ~check =
    match directory_kind keepers_dir with
    | Error error -> unavailable error
    | Ok Fs_compat.Missing -> durable_state_discovery [] []
    | Ok Fs_compat.Other ->
      unavailable ("keepers runtime path is not a directory: " ^ keepers_dir)
    | Ok Fs_compat.Directory ->
      let entries = Sys.readdir keepers_dir in
      Array.sort String.compare entries;
      let names, issues =
        Array.fold_left
          (fun found name ->
             check ();
             discover_entry ~keepers_dir found name)
          ([], [])
          entries
      in
      durable_state_discovery (List.sort_uniq String.compare names) (List.rev issues)
  in
  match Owner_lock.canonical_base_path base_path with
  | Error error -> unavailable (owner_error_to_string error)
  | Ok base_path ->
    let keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
    (try
       Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__
         (discover ~keepers_dir)
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       unavailable
         (Printf.sprintf
            "failed to discover durable event queue state under %s: %s"
            keepers_dir
            (Printexc.to_string exn)))
;;

module Publication = Keeper_event_queue_transition_laws.Publication

let commit_loaded_unlocked
      ?(refresh = ignore)
      ?(before_snapshot_write = fun () -> ())
      ?(sync = Fs_compat.sync_file_and_parent_strict)
      ?confirm_snapshot
      ?(strict_snapshot_durability = false)
      ?(schedule_changed = false)
      owner
      ~after_commit ~current ~next value
  =
  let open Result.Syntax in
  let unchanged = next == current in
  let confirmed = unchanged && strict_snapshot_durability && durably_confirmed owner current in
  let checkpoint ~receipt_written next =
    let* () =
      if strict_snapshot_durability || receipt_written then
        let save_snapshot = Option.value confirm_snapshot
            ~default:(save_snapshot_atomic_strict_with ~before_write:before_snapshot_write ~sync) in
        save_state_unlocked_with ~notify:false ~save_snapshot owner next
      else save_state_unlocked ~notify:false ~before_write:before_snapshot_write owner next
    in
    let* () = compact_transition_wals_unlocked ~sync owner in
    notify_state_change_observer ~schedule_changed owner;
    let confirmation =
      if strict_snapshot_durability then sample_durable_confirmation owner next else None in
    after_commit (State.pending next);
    if strict_snapshot_durability then keep_durable_confirmation owner confirmation;
    Ok value
  in
  match Publication.plan unchanged strict_snapshot_durability confirmed with
  | Keep -> Ok value
  | Refresh ->
    refresh (State.pending current);
    Ok value
  | Reconfirm ->
    (* A retry can see an unconfirmed rename. Keep the original revision,
       selection and arrival metadata through the entire durability check. *)
    checkpoint ~receipt_written:false current
  | Write ->
    let* next = bump_revision next in
    let directory = keeper_runtime_dir_of_owner owner in
    let* board = Keeper_board_attention_receipt.record_removed ~owner ~directory ~current ~next in
    let* fork = Keeper_fork_receipt.record_removed ~owner ~directory ~current ~next in
    checkpoint ~receipt_written:(board || fork) next
;;

let commit_transform_unlocked ?refresh ?before_snapshot_write
      ?(sync = Fs_compat.sync_file_and_parent_strict) ?confirm_snapshot
      ?strict_snapshot_durability ?schedule_changed owner ~after_commit transform =
  let open Result.Syntax in
  let* current = load_state_unlocked ~sync owner in
  let* next, value = transform current in
  commit_loaded_unlocked ?refresh ?before_snapshot_write ~sync ?confirm_snapshot
    ?strict_snapshot_durability ?schedule_changed owner ~after_commit ~current ~next value
;;

let with_commit_lock owner apply =
  try Owner_lock.with_durable_lock owner apply with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error (Printf.sprintf "event queue transaction raised keeper=%s path=%s: %s"
      (keeper_name_of_owner owner) (snapshot_path_of_owner owner) (Printexc.to_string exn))
;;

let commit_transform_for_owner
      ?refresh
      ?before_snapshot_write
      ?confirm_snapshot
      ?(strict_snapshot_durability = false)
      ?schedule_changed
      owner
      ~after_commit
      transform
  =
  with_commit_lock owner (fun () ->
    commit_transform_unlocked ?refresh ?before_snapshot_write ?confirm_snapshot
      ~strict_snapshot_durability ?schedule_changed owner ~after_commit transform)
;;

(* Durable checks and pending transitions resolve the owner, take its
   durable lock, load the state under the lock, and run [f] on it. An
   exception other than a cancellation comes back as an [Error] that names
   [what]. *)
let with_locked_state ~base_path ~keeper_name ~what f =
  match resolve_owner ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok owner ->
    (try
       Owner_lock.with_durable_lock owner (fun () ->
         match load_state_unlocked owner with
         | Error _ as error -> error
         | Ok state -> f owner state)
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Error
         (Printf.sprintf
            "event queue %s raised keeper=%s: %s"
            what
            (keeper_name_of_owner owner)
            (Printexc.to_string exn)))
;;

let schedule_standing owner state =
  let base_path = Owner_lock.base_path owner and keeper_name = keeper_name_of_owner owner in
  Keeper_schedule_generation.pending_checker ~base_path ~keeper_name ~state
    ~receipt:(Keeper_queue_receipt_store.schedule ~base_path ~keeper_name)
;;

let schedule_checker owner state =
  let classify = schedule_standing owner state in
  fun source revision ->
    match classify source revision with
    | Keeper_schedule_generation.Deliverable -> Ok ()
    | Retired_duplicate -> Error "scheduled occurrence is already terminal"
    | Uncertain detail -> Error detail
;;

let standing check state (selection : State.pending_selection) =
  let open Result.Syntax in
  let* status = State.admitted_selection_standing ~selection state in
  match status with
  | State.Admitted_selection_withdrawn -> Ok status
  | State.Admitted_selection_pending ->
    let+ () = check selection.source selection.admitted_revision in
    status
;;

let confirm_pending_transform owner ~source_incarnation (source : Keeper_event_queue.stimulus) state =
  let module Laws = Keeper_event_queue_transition_laws in
  let scheduled = is_scheduled_source source in
  let matching = State.pending_selections state
    |> List.filter (fun (entry : State.pending_selection) ->
      String.equal entry.source.post_id source.post_id
      && (if scheduled then is_scheduled_source entry.source else Keeper_event_queue_time.exact entry.source source)) in
  (* The post identifies a scheduled occurrence across priority changes.
     Count before checking the observed source and admission generation:
     multiple priorities are ambiguous. Never serialize unrelated entries. *)
  let count, same_source, same_generation =
    match matching with
    | [] -> Laws.CC_Zero, false, false
    | [entry] -> Laws.CC_One, Keeper_event_queue_time.exact entry.source source,
                 Int64.equal entry.admitted_revision source_incarnation
    | _ :: _ :: _ -> Laws.CC_Many, false, false
  in
  match Laws.Occurrence.select count same_source same_generation with
  | SEL_Exact ->
    Result.map (fun () -> state, ()) (schedule_checker owner state source source_incarnation)
  | SEL_Not_pending -> Error "pending source was withdrawn"
  | SEL_Ambiguous -> Error "ambiguous pending occurrence"
  | SEL_Incarnation_changed -> Error "pending source or its admission revision changed"
;;

let confirm_pending_result ~after_commit ~refresh ~base_path ~keeper_name
      ~source_incarnation source =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~strict_snapshot_durability:true ~after_commit ~refresh owner
    (confirm_pending_transform owner ~source_incarnation source)
;;

(* Called only on new ordinary admissions while holding this owner's
   durable lock. A dispatch can have observed absence before another
   writer finished the same occurrence. Only the transfer projector
   can introduce a returning generation. *)
let check_schedule_admissions owner state = function
  | [] -> Ok ()
  | additions ->
    let open Result.Syntax in
    let base_path = Owner_lock.base_path owner and keeper_name = keeper_name_of_owner owner in
    let module Posts = Set.Make (String) in
    let occupied = List.fold_left
        (fun posts (row : State.schedule_occurrence) -> Posts.add row.occurrence_id posts)
        Posts.empty (State.schedule_occurrences state) in
    let rec check posts = function
      | [] -> Ok ()
      | (source : Keeper_event_queue.stimulus) :: rest ->
        let* () = Keeper_schedule_generation.validate_address source in
        let occurrence_id = source.post_id in
        let archive () = Keeper_queue_receipt_store.schedule ~base_path ~keeper_name ~occurrence_id in
        let* fresh = Keeper_event_queue_transition_laws.Generation.ordinary
            archive (Posts.mem occurrence_id posts) in
        if fresh then check (Posts.add occurrence_id posts) rest
        else Error ("scheduled occurrence already belongs to the queue history: " ^ occurrence_id)
    in
    check occupied additions
;;

(* The general update callback may add several entries at once.
   Reconciliation preserves the local arrival of every retained entry. *)
let check_schedule_update owner current next =
  let module Arrivals = Set.Make (Int64) in
  let arrivals state = List.fold_left
      (fun seen (entry : State.pending_selection) ->
        if is_scheduled_source entry.source then Arrivals.add entry.arrival seen else seen)
      Arrivals.empty (State.pending_selections state) in
  let prior = arrivals current in
  let present = lazy (arrivals next) in
  if not (Keeper_event_queue_transition_laws.Generation.retained
            (fun k -> Arrivals.mem k (Lazy.force present)) (Arrivals.elements prior))
  then Error "removing a scheduled occurrence requires a disposition receipt"
  else
    let additions = List.filter_map (fun (entry : State.pending_selection) ->
        if is_scheduled_source entry.source && not (Arrivals.mem entry.arrival prior)
        then Some entry.source else None) (State.pending_selections next) in
    check_schedule_admissions owner current additions
;;

let update_checked_for_owner owner ~after_commit f =
  commit_transform_for_owner owner ~after_commit (fun state ->
    let open Result.Syntax in
    let* pending = f (State.pending state) in
    let* next = State.with_pending_at ~admitted_at:(Unix.gettimeofday ()) pending state in
    let* () = Keeper_fork_receipt.validate_replacement ~current:state ~next in
    let+ () = check_schedule_update owner state next in
    next, ())
;;

let update_checked_result ?(after_commit = fun () -> ()) ~base_path ~keeper_name f =
  Result.bind (resolve_owner ~base_path ~keeper_name) (fun owner ->
    update_checked_for_owner owner ~after_commit:(fun _ -> after_commit ()) f)
;;

let reprioritize_pending_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~selection
      ~urgency
      ()
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner owner ~after_commit (fun state ->
    let* () = schedule_checker owner state selection.State.source selection.admitted_revision in
    State.reprioritize_pending ~selection ~urgency state)
;;

type checkpoint_retention =
  { withdrawn : State.pending_selection list
  ; failures : (State.pending_selection * string) list
  }

let retain_checkpoint_batch_report
      ?(after_commit = fun _ -> ())
      ~base_path ~keeper_name ~selections () =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~strict_snapshot_durability:true owner ~after_commit (fun state ->
      let check = schedule_checker owner state in
      let state, retained, withdrawn, failures = List.fold_left
        (fun (current, retained, withdrawn, failures) selection ->
          match standing check current selection with
          | Ok State.Admitted_selection_withdrawn ->
            current, retained, selection :: withdrawn, failures
          | Error detail ->
            current, retained, withdrawn, (selection, detail) :: failures
          | Ok State.Admitted_selection_pending ->
            (match State.note_checkpoint_retention ~selection current with
             | Ok (updated, (selection, _)) ->
               updated, selection :: retained, withdrawn, failures
             | Error detail ->
               current, retained, withdrawn, (selection, detail) :: failures))
        (state, [], [], []) selections in
      let failed_channels = List.filter_map (fun (selection, _) ->
        Keeper_event_queue.connector_attention_channel
          selection.State.source.Keeper_event_queue.payload) failures in
      let rotatable = List.rev retained |> List.filter (fun selection ->
        match Keeper_event_queue.connector_attention_channel
                selection.State.source.Keeper_event_queue.payload with
        | None -> true
        | Some channel ->
          (* A stale member cannot authorize changing its current incarnation.
             Keep that entire conversation in place rather than breaking its
             FIFO by rotating only the healthy admitted prefix/suffix. *)
          not (List.exists (Keeper_continuation_channel.same_conversation channel) failed_channels)) in
      match State.defer_pending_batch ~selections:rotatable state with
      | Error _ as error -> error
      | Ok (state, _) ->
        Ok (state, { withdrawn = List.rev withdrawn; failures = List.rev failures }))
;;

let retain_checkpoint_batch_result ?after_commit ~base_path ~keeper_name ~selections () =
  retain_checkpoint_batch_report ?after_commit ~base_path ~keeper_name ~selections ()
  |> Result.map (fun report -> report.failures)
;;

type enqueue_stimulus_result =
  | Enqueued
  | Already_present

let recorded ~owner state source otherwise =
  Keeper_fork_receipt.consumed ~owner ~state ~directory:(keeper_runtime_dir_of_owner owner)
    ~source ~otherwise
;;

let check_ordinary owner state stimulus =
  if is_scheduled_source stimulus then check_schedule_admissions owner state [stimulus]
  else Ok ()
;;

let enqueue_stimulus_if_absent_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      stimulus
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~strict_snapshot_durability:true owner ~after_commit (fun state ->
    let* () = Keeper_schedule_generation.validate_address stimulus in
    let identity = if Option.is_some (Keeper_event_queue.fork_completion stimulus)
      then State.Unique_post_id else State.By_event in
    let* plan = State.plan_admission identity stimulus state in
    match plan with
    | Accounted_for -> Ok (state, Already_present)
    | Admit insert ->
      let* seen = recorded ~owner state stimulus (fun () -> Ok false) in
      if seen then Ok (state,Already_present)
      else
        let* () = check_ordinary owner state stimulus in
        let+ next = insert ~admitted_at:(Unix.gettimeofday ()) in
        next, Enqueued)
;;

let enqueue_tool_results ~after_commit ~base_path ~keeper_name results =
  let open Result.Syntax in
  let arrived_at = Time_compat.now () in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~strict_snapshot_durability:true owner ~after_commit (fun state ->
    State.admit_tool_results ~arrived_at ~admitted_at:(Unix.gettimeofday ()) results state)
;;

module Admission = Keeper_event_queue_transition_laws.Admission

(* Both group routing and intake consult the same pending entries,
   transition outbox and earlier receipts. Only intake can exercise
   the insertion closure, after rechecking under the owner lock. *)
let unique_admission ~owner ~already_delivered stimulus state =
  let open Result.Syntax in
  let* () = Keeper_schedule_generation.validate_address stimulus in
  let queue =
    let+ plan = State.plan_admission Unique_post_id stimulus state in
    match plan with
    | Accounted_for -> None
    | Admit insert -> Some insert
  in
  Admission.available queue (fun () -> recorded ~owner state stimulus already_delivered)
;;

let unique_delivery_seen_result ~already_delivered ~base_path ~keeper_name stimulus =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  with_commit_lock owner (fun () ->
    (* Planning can visit unselected members. Replay their WAL in
       memory, leaving checkpoint and retirement to intake. *)
    let* state = read_state_read_only_unlocked ~require_existing:false owner in
    Admission.held (unique_admission ~owner ~already_delivered stimulus state))
;;

let unique_transform ~owner ~already_delivered ~queued ~absent stimulus state =
  let open Result.Syntax in
  let* plan = unique_admission ~owner ~already_delivered stimulus state in
  match plan with
  | None -> Ok (state, queued Already_present)
  | Some insert ->
    (* An alternate owner can commit in [absent] without calling
       the insertion closure. Validate the schedule before either
       owner can accept the work. *)
    let* () = check_ordinary owner state stimulus in
    absent state (fun () ->
      let+ next = insert ~admitted_at:(Unix.gettimeofday ()) in
      next, queued Enqueued)
;;

let enqueue_once_transform ~owner ~already_delivered stimulus =
  unique_transform ~owner ~already_delivered ~queued:Fun.id
    ~absent:(fun _state enqueue -> enqueue ()) stimulus
;;

let enqueue_or_claim_once_result ~already_delivered ~claim ~after_commit
    ~base_path ~keeper_name stimulus =
  let absent state enqueue =
    match claim () with
    | Error _ as failed -> failed
    | Ok None -> enqueue ()
    | Ok (Some receipt) -> Ok (state, Either.Right receipt)
  in
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~strict_snapshot_durability:true owner ~after_commit
    (unique_transform ~owner ~already_delivered ~queued:Either.left ~absent stimulus)
;;

let enqueue_stimulus_once_with
      ?confirm_snapshot
      ~already_delivered
      ~after_commit
      ~base_path
      ~keeper_name
      stimulus
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ?confirm_snapshot ~strict_snapshot_durability:true
    owner ~after_commit (enqueue_once_transform ~owner ~already_delivered stimulus)
;;

(* The caller's work after [admit] runs inside the same owner lock as the
   admission, so no other queue transaction for this Keeper (an ACK included)
   lands between the durable pointer and what the caller writes next. The
   pointer carries no evidence check: the caller's own record, written under
   this lock, is what makes the pointer meaningful. *)
let with_stimulus_admission ?(after_commit = fun _ -> ()) ~base_path ~keeper_name f =
  match resolve_owner ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok owner ->
    (try
       Owner_lock.with_durable_lock owner (fun () ->
         let lock_held = ref true in
         let admit stimulus =
           if !lock_held
           then
             commit_transform_unlocked ~strict_snapshot_durability:true owner ~after_commit
               (enqueue_once_transform ~owner ~already_delivered:(fun () -> Ok false) stimulus)
           else
             Error
               (Printf.sprintf
                  "stimulus admission called after its owner lock was released keeper=%s post_id=%s"
                  (keeper_name_of_owner owner)
                  stimulus.Keeper_event_queue.post_id)
         in
         Fun.protect ~finally:(fun () -> lock_held := false) (fun () -> Ok (f admit)))
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Error
         (Printf.sprintf
            "event queue admission raised keeper=%s path=%s: %s"
            (keeper_name_of_owner owner)
            (snapshot_path_of_owner owner)
            (Printexc.to_string exn)))
;;

let enqueue_stimulus_once_result
      ~already_delivered ?(after_commit = fun _ -> ())
      ~base_path ~keeper_name stimulus =
  enqueue_stimulus_once_with ~already_delivered ~after_commit
    ~base_path ~keeper_name stimulus
;;

type verdict_admission = Verdict_pending | Verdict_settled

type retained_verdict = Keeper_verdict_receipt.retained_verdict = No_record | Forwarded_only | Incomplete_transfers | Delivered

type transfer_history =
  { retained_verdict : Keeper_event_queue.stimulus -> (retained_verdict, string) result
  ; schedule_receipt : occurrence_id:string ->
      (Keeper_event_queue_state.projected_disposition_witness option, string) result
  ; source_finished : Keeper_event_queue.stimulus -> (bool, string) result
  }


type board_admission =
  | Board_enqueued
  | Board_present
  | Board_retired
  | Board_conflict
  | Board_receipt_unavailable of string

let board_identity = Keeper_board_attention_receipt.identity

let enqueue_board_result ~retained_board ~after_commit ~refresh ~base_path ~keeper_name ~event_id stimulus =
  let open Result.Syntax in
  let module Board = Keeper_board_attention_receipt in
  let* owner = resolve_owner ~base_path ~keeper_name in
  let directory = keeper_runtime_dir_of_owner owner in
  with_commit_lock owner (fun () ->
    let* current = load_state_unlocked owner in
    let commit next result =
      commit_loaded_unlocked ~strict_snapshot_durability:true ~refresh owner
        ~after_commit ~current ~next result in
    let fresh () =
      let* plan = State.plan_admission By_event stimulus current in
      match plan with
      | State.Accounted_for -> Ok Board_conflict
      | State.Admit insert ->
        let* next = insert ~admitted_at:(Unix.gettimeofday ()) in
        commit next Board_enqueued in
    match Board.classify ~owner ~directory ~event_id stimulus current with
    | Error detail -> Ok (Board_receipt_unavailable detail)
    | Ok Withhold -> Ok Board_conflict
    | Ok Confirm -> commit current Board_retired
    | Ok Resume -> commit current Board_present
    | Ok Insert ->
      (* An older binary may have displaced the last full transition
         without writing a digest. Import only an exact retained receipt. *)
      let* prior = retained_board stimulus in
      match Keeper_event_queue_transition_laws.BoardDelivery.recover prior with
      | Fresh -> fresh ()
      | Refuse -> Ok Board_conflict
      | Unavailable -> Error "Board admission history is incomplete"
      | Restore ->
        let* () = Board.record ~owner ~directory stimulus in
        commit current Board_retired)
;;

let verdict_fingerprint = Keeper_verdict_receipt.fingerprint

let enqueue_verdict_with ?confirm_snapshot ?save_receipt ?sync_receipt
      ~retained_verdict ~after_commit ~base_path ~keeper_name stimulus =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  let directory = keeper_runtime_dir_of_owner owner in
  commit_transform_for_owner ?confirm_snapshot ~strict_snapshot_durability:true
    owner ~after_commit (fun state ->
      let* action = Keeper_verdict_receipt.classify ?sync_receipt ~owner ~directory stimulus state in
      match action with
      | Keeper_verdict_receipt.Confirm -> Ok (state, Verdict_settled)
      | Keeper_verdict_receipt.Resume -> Ok (state, Verdict_pending)
      | Keeper_verdict_receipt.Insert ->
        let* retained = retained_verdict stimulus in
        match retained with
        | Forwarded_only | Incomplete_transfers | Delivered ->
          let+ () = Keeper_verdict_receipt.import_history ?save:save_receipt ~owner ~directory stimulus retained in
          state, Verdict_settled
        | No_record ->
          let* plan = State.plan_admission Unique_post_id stimulus state in
          match plan with
          | State.Accounted_for -> Error "Task verdict conflicts with queue admission"
          | State.Admit insert ->
            let+ next = insert ~admitted_at:(Unix.gettimeofday ()) in
            next, Verdict_pending)
;;

let enqueue_verdict_result ~retained_verdict ?(after_commit = ignore) ~base_path ~keeper_name stimulus =
  enqueue_verdict_with ~retained_verdict ~after_commit ~base_path ~keeper_name stimulus
;;

type 'authorization_error guarded_transfer_projection_result =
  | Transfer_projection_result of transfer_projection_result
  | First_projection_rejected of 'authorization_error

let with_transfer_target ~base_path ~keeper_name ~(transfer : accepted_transfer) f =
  let open Result.Syntax in
  if not (Transfer_owner.accepts String.equal Incoming keeper_name transfer.from_keeper
            transfer.to_keeper)
  then Error "target transfer projection owner does not match the durable queue owner"
  else
    let* owner = resolve_owner ~base_path ~keeper_name in
    with_commit_lock owner (fun () ->
      (* A refusal must not checkpoint or compact an unrelated WAL. *)
      let* current = read_state_read_only_unlocked ~require_existing:false owner in
      let* next, result =
        State.project_accepted_transfer ~admitted_at:(Unix.gettimeofday ()) transfer current in
      f owner current next result)
;;

let patchbay_event_finished_at_target =
  "target already finished or cancelled this patchbay event"

(* An entry of the target's outbox that finished or cancelled the same
   Patchbay event. A handover away from the target is not one. *)
let finishes_patchbay_event (source : Keeper_event_queue.stimulus) (entry : State.outbox_entry) =
  (match entry.receipt.transition with
   | State.Ack_source_terminal _ | State.Cancel_accepted _ -> true
   | State.Transfer_accepted _ -> false)
  && List.exists (fun (candidate : Keeper_event_queue.stimulus) ->
       String.equal candidate.post_id source.post_id
       && Option.is_some (Keeper_event_queue.patchbay_event candidate))
       entry.stimuli

let plan_first_projection ~owner ~history ~current ~next ~result (transfer : accepted_transfer) =
  let open Result.Syntax in
  let inserted = result = Transfer_projected in
  match transfer.source.payload with
  | Schedule_due _ ->
    let* receipt = history.schedule_receipt ~occurrence_id:transfer.source.post_id in
    Keeper_schedule_generation.plan_incoming ~base_path:(Owner_lock.base_path owner)
      ~keeper_name:(keeper_name_of_owner owner) ~current ~next ~inserted ~receipt transfer
  | Patchbay_event _ ->
    let+ () =
      (* A cable gives a Keeper an event once, and a handover must not give
         it the same event a second time. A row for the event that the target
         still holds is attached or refused by the projection itself. A
         finish or cancel reaches the target's outbox before its ledger row
         is written, and this lock can be taken in between, so both are read,
         the outbox first, as the queue admission reads it. *)
      if not inserted then Ok ()
      else if List.exists (finishes_patchbay_event transfer.source) (State.transition_outbox current)
      then Error patchbay_event_finished_at_target
      else
        let* finished = history.source_finished transfer.source in
        if finished then Error patchbay_event_finished_at_target else Ok ()
    in
    (fun () -> Ok ())
  | Task_outcome _ | Completion_authority_rejected _ ->
    Keeper_verdict_receipt.plan_incoming ~owner ~directory:(keeper_runtime_dir_of_owner owner)
      ~retained_verdict:history.retained_verdict ~current ~next ~inserted transfer
  | Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
  | Tool_result_ready _ | Connector_attention _ | Hitl_resolved _
  | Ask_answered _ | Task_cancelled _ | Workspace_message _ | Delegate_completed _
  | Composition_completed _ | Check_run_finished _ | Fork_completed _ -> Ok (fun () -> Ok ())
;;

let check_fresh_transfer_result ~history ~base_path ~keeper_name ~transfer =
  with_transfer_target ~base_path ~keeper_name ~transfer (fun owner current next result ->
    if next == current then Error "target operation already exists without a replayable source"
    else plan_first_projection ~owner ~history ~current ~next ~result transfer
         |> Result.map (fun _ -> ()))
;;

let project_accepted_transfer_guarded_result
      ~history ~authorize_first_projection ~after_commit ~base_path ~keeper_name ~transfer =
  let open Result.Syntax in
  with_transfer_target ~base_path ~keeper_name ~transfer (fun owner current next result ->
    (* A preflight cannot certify the later queue generation. Check again
       under the same lock that will install this binding. *)
    let replay = next == current in
    match Keeper_event_queue_transition_laws.Handoff.authorize replay authorize_first_projection with
    | Error error -> Ok (First_projection_rejected error)
    | Ok () ->
      let* () =
        if replay then Ok ()
        else
          let* prepare = plan_first_projection ~owner ~history ~current ~next ~result transfer in
          prepare ()
      in
      commit_loaded_unlocked ~strict_snapshot_durability:true
        ~schedule_changed:(is_scheduled_source transfer.source)
        ~refresh:after_commit owner ~after_commit ~current ~next
        (Transfer_projection_result result))
;;

let update_result ?after_commit ~base_path ~keeper_name f =
  update_checked_result ?after_commit ~base_path ~keeper_name (fun queue -> Ok (f queue))
;;

let update ~base_path ~keeper_name f =
  match update_result ~base_path ~keeper_name f with
  | Ok () -> ()
  | Error message ->
    Log.Keeper.error "event_queue_snapshot: update failed keeper=%s: %s" keeper_name message
;;

let persist ~base_path ~keeper_name queue =
  update ~base_path ~keeper_name (fun _ -> queue)
;;

type delivery_view =
  { state : State.t
  ; deliverable : State.pending_selection list
  ; held : (State.pending_selection * string) list
  }

let outstanding view = view.deliverable @ List.map fst view.held

let delivery_view_result ~base_path ~keeper_name ~order =
  with_locked_state ~base_path ~keeper_name ~what:"delivery history" (fun owner state ->
    let classify = schedule_standing owner state in
    let selections = match order with
      | `Queue -> State.pending_selections state
      | `Intake -> State.intake_ordered_selections state in
    let ready, blocked = List.fold_left (fun (ready, blocked) (s : State.pending_selection) ->
      match classify s.source s.admitted_revision with
      | Keeper_schedule_generation.Deliverable -> s :: ready, blocked
      | Retired_duplicate -> ready, blocked
      | Uncertain detail -> ready, (s, detail) :: blocked) ([], []) selections in
    Ok { state; deliverable = List.rev ready; held = List.rev blocked })
;;

(* The supplied predicate can do its own reads. It runs after the lock
   has been released, in the same order the heartbeat uses for intake. *)
let peek_when_result ~base_path ~keeper_name ~now:_ ~ready =
  let open Result.Syntax in
  let+ view = delivery_view_result ~base_path ~keeper_name ~order:`Intake in
  List.find_map (fun (s : State.pending_selection) ->
    if ready s.source then Some s.source else None) view.deliverable
;;

let pending_selections_result ~base_path ~keeper_name =
  match load_state_result ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok state -> Ok (State.pending_selections state)
;;

let admitted_selection_standing_result ~base_path ~keeper_name ~selection =
  with_locked_state ~base_path ~keeper_name ~what:"selection standing" (fun owner state ->
    standing (schedule_checker owner state) state selection)
;;

let ack_selection ~selection state =
  let open Result.Syntax in
  let* next = State.ack_pending ~selection state in
  if is_scheduled_source selection.source then
    Error "acknowledging a scheduled occurrence requires a terminal receipt"
  else Ok (next, ())

(* The state is loaded and written once for all of them. One row that cannot
   leave keeps them all, so the error names it. *)
let ack_all_pending_result ?(after_commit = fun _ -> ()) ~base_path ~keeper_name ~selections () =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner owner ~after_commit (fun state ->
    List.fold_left
      (fun acked (selection : State.pending_selection) ->
         let* state, () = acked in
         ack_selection ~selection state
         |> Result.map_error (fun detail -> selection.source.post_id ^ ": " ^ detail))
      (Ok (state, ()))
      selections)
;;

let ack_pending_with ~before_write
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~selection
      ()
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner ~before_snapshot_write:before_write owner ~after_commit
    (ack_selection ~selection)
;;

let ack_pending_result = ack_pending_with ~before_write:(fun () -> ())
;;

type 'kept guarded_ack =
  | Ack_committed
  | Ack_withheld of 'kept

let ack_pending_unless_result ?(after_commit = fun _ -> ()) ~base_path ~keeper_name ~selection
      ~withhold () =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  commit_transform_for_owner owner ~after_commit (fun state ->
    match withhold () with
    | Error _ as error -> error
    | Ok (Some kept) -> Ok (state, Ack_withheld kept)
    | Ok None ->
      let+ state, () = ack_selection ~selection state in
      state, Ack_committed)
;;

(* A legacy snapshot may contain nonfinite numbers. They can survive
   unchanged in siblings, but a new transition must be writable to the
   compact reaction ledger, including any timestamps inside its payload. *)
let ledger_compatible (receipt : State.transition_receipt) =
  let rec finite : Yojson.Safe.t -> bool = function
    | `Float value -> Float.is_finite value
    | `List items -> List.for_all finite items
    | `Assoc fields -> List.for_all (fun (_, value) -> finite value) fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `String _ -> true
  in
  finite (State.transition_receipt_to_yojson receipt)
;;

let commit_transition_unlocked_with
      ?(before_wal_write = fun () -> ())
      ~save_checkpoint
      ~compact_wal
      owner
      ~after_commit
      transition
      current
  =
  match transition current with
  | Error _ as error -> error
  | Ok (state, State.Transition_already_applied receipt) ->
    Ok (Transition_already_applied receipt, State.pending state)
  | Ok (_, State.Transition_applied receipt) when not (transition_belongs_to owner receipt) ->
    Error "transition does not belong to this Keeper or source"
  | Ok (_, State.Transition_applied receipt) when not (ledger_compatible receipt) ->
    Error "nonfinite transition cannot enter the reaction ledger"
  | Ok (state, State.Transition_applied receipt) ->
    (* Only a fresh transition can spend a pending occurrence. Check
       the pre-state before appending the WAL. A replay above does not
       require its already consumed source to be pending again. *)
    let open Result.Syntax in
    let* () = schedule_checker owner current
        (State.transition_source receipt.transition)
        (State.transition_source_incarnation receipt.transition) in
    (match
       List.find_opt
         (fun (entry : State.outbox_entry) ->
            State.transition_receipt_equal receipt entry.receipt)
         (State.transition_outbox state)
     with
     | Some entry ->
       (match bump_revision state with
     | Error _ as error -> error
     | Ok checkpoint ->
       let suffix =
         Keeper_event_queue_snapshot_codec.encode_row (fun () ->
           transition_wal_entry_to_line owner ~pre_state:current entry)
       in
       let path = transition_wal_path_of_owner owner in
       let continue_after_commit () =
         let pending = State.pending checkpoint in
         match save_checkpoint owner checkpoint with
         | Error detail ->
           Ok
             ( Transition_committed_followup_failed
                 { receipt; stage = `Checkpoint; detail }
             , pending )
         | Ok () ->
           (match compact_wal owner with
            | Error detail ->
              Ok
                ( Transition_committed_followup_failed
                    { receipt; stage = `Wal_compaction; detail }
                , pending )
            | Ok () ->
              (match
                 try
                   after_commit pending;
                   Ok ()
                 with
                 | Eio.Cancel.Cancelled _ as exn ->
                   Error
                     ("pending projection cancelled after transition commit: "
                      ^ Printexc.to_string exn)
                 | exn -> Error (Printexc.to_string exn)
               with
               | Ok () -> Ok (Transition_applied receipt, pending)
               | Error detail ->
                 Ok
                   ( Transition_committed_followup_failed
                       { receipt; stage = `Projection; detail }
                   , pending )))
       in
       let continue_after_wal_commit () =
         notify_state_change_observer ~schedule_changed:(is_scheduled_transition receipt) owner;
         continue_after_commit ()
       in
       before_wal_write ();
       let wal_append_result =
         match State.transition_outbox current with
         | [] ->
           Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result
             path
             ~expected_end_offset:0
             suffix
         | _ :: _ ->
           (* Concurrent transition while an earlier entry awaits projection:
              append durably to the live WAL rather than failing on offset 0. *)
           Fs_compat.append_private_jsonl_durable_locked_with_end_offset_result
             path
             suffix
       in
       (match wal_append_result with
        | Private_file_failed error ->
          Error
            (Printf.sprintf
               "transition WAL commit failed keeper=%s path=%s: %s"
               (keeper_name_of_owner owner)
               path
               (Fs_compat.private_jsonl_append_error_to_string error))
        | Private_file_failed_with_cleanup_failure
            { error; cleanup_failure } ->
          Error
            (Printf.sprintf
               "transition WAL commit failed keeper=%s path=%s: %s; descriptor cleanup failed: %s"
               (keeper_name_of_owner owner)
               path
               (Fs_compat.private_jsonl_append_error_to_string error)
               (Fs_compat.private_jsonl_operation_failure_to_string
                  cleanup_failure))
        | Private_file_succeeded _committed_end_offset ->
          continue_after_wal_commit ()
        | Private_file_succeeded_with_cleanup_failure
            { value = _committed_end_offset; cleanup_failure } ->
          Log.Keeper.error
            "transition WAL commit succeeded with descriptor cleanup failure keeper=%s path=%s: %s"
            (keeper_name_of_owner owner)
            path
            (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
          continue_after_wal_commit ()))
     | None ->
       Error "transition commit did not produce its canonical outbox entry")
;;

let commit_transition_unlocked =
  commit_transition_unlocked_with
    (* The transition WAL is the commit record. The projector checkpoints the
       post-transition pending state only after its reaction-ledger append
       succeeds. *)
    ~save_checkpoint:(fun _owner _state -> Ok ())
    ~compact_wal:(fun _owner -> Ok ())
;;

(* The snapshot turns control characters into spaces, and the journal keeps a
   text as it came. Both are given the reason in the words of the snapshot:
   after a stop between the two writes, a line with other words is taken for a
   conflict and closes the queue. *)
let in_stored_words (cancellation : State.accepted_cancellation) =
  { cancellation with reason = Safe_ops.sanitize_text_utf8 cancellation.reason }
;;

let cancel_pending_accepted_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~applied_at
      ~cancellation
      ()
  =
  let cancellation = in_stored_words cancellation in
  with_locked_state
    ~base_path
    ~keeper_name
    ~what:"pending accepted cancellation"
    (fun owner state ->
       let open Result.Syntax in
       let* () =
         if Keeper_event_queue_operation_id.is_operator ~keeper_name
              cancellation.State.operator_operation_id
         then Ok ()
         else Error "automatic operation cannot be claimed by cancellation"
       in
       commit_transition_unlocked
         owner
         ~after_commit
         (State.cancel_pending_accepted
            ~applied_at
            ~cancellation)
         state
       |> Result.map fst)
;;

let cancel_pending_if_present_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~applied_at
      ~cancellation
      ()
  =
  let cancellation = in_stored_words cancellation in
  with_locked_state
    ~base_path
    ~keeper_name
    ~what:"pending accepted cancellation"
    (fun owner state ->
       if not (State.is_schedule_cancel_cancellation ~keeper_name cancellation)
       then Error "withdrawal must name the exact scheduled admission"
       else if State.pending_cancellation_source_withdrawn ~cancellation state
       then Ok Cancellation_source_withdrawn
       else
         commit_transition_unlocked
           owner
           ~after_commit
           (State.cancel_pending_accepted
              ~applied_at
              ~cancellation)
           state
         |> Result.map (fun (result, _pending) -> Cancellation_committed result))
;;

let transfer_pending_accepted_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~applied_at
      ~transfer
      ()
  =
  with_locked_state
    ~base_path
    ~keeper_name
    ~what:"pending accepted transfer"
    (fun owner state ->
       if not (accepts_transfer owner Outgoing transfer)
       then Error "source transfer owner does not match the durable queue owner"
       else
         (* A saved operator intent can predate verdict validation.
            A new source removal still needs valid input. Replaying a
            committed source or loading its WAL must remain possible. *)
         let apply state =
           let open Result.Syntax in
           let* next, outcome = State.transfer_pending_accepted ~applied_at ~transfer state in
           let+ () = match outcome with
             | Transition_already_applied _ -> Ok ()
             | Transition_applied _ -> Keeper_verdict_input.check transfer.source
           in
           next, outcome
         in
         commit_transition_unlocked owner ~after_commit apply state |> Result.map fst)
;;

let ack_source_terminal_with ~before_write
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~acked_at
      ~source_terminal
      ()
  =
  with_locked_state
    ~base_path
    ~keeper_name
    ~what:"pending source-terminal ACK"
    (fun owner state ->
       let open Result.Syntax in
       let* result, _pending =
         commit_transition_unlocked
           ~before_wal_write:before_write
           owner
           ~after_commit
           (State.ack_pending_source_terminal ~applied_at:acked_at ~source_terminal)
           state
       in
       (* A second writer can finish between the optimistic read and
          this lock. Check its clock before the registry can publish it. *)
       match result with
       | Transition_already_applied row when not (Keeper_event_queue_time.same_clock acked_at row.applied_at) ->
         Error "source-terminal ACK time conflicts with the stored request"
       | Transition_applied _ | Transition_already_applied _
       | Transition_committed_followup_failed _ -> Ok result)
;;

let ack_pending_source_terminal_result =
  ack_source_terminal_with ~before_write:(fun () -> ())
;;

let terminalize_pending_turn_result
      ?(after_commit = fun _ -> ())
      ~base_path
      ~keeper_name
      ~selection
      ~transition
      ()
  =
  with_locked_state
    ~base_path
    ~keeper_name
    ~what:"pending turn terminalization"
    (fun owner state ->
       if State.pending_turn_selection_withdrawn ~selection state
       then Ok Turn_selection_withdrawn
       else
         commit_transition_unlocked
           owner
           ~after_commit
           transition
           state
         |> Result.map (fun (result, _pending) -> Turn_terminal_committed result))
;;

let terminalize_pending_turn_completed_result
      ?after_commit
      ~base_path
      ~keeper_name
      ~applied_at
      ~selection
      ()
  =
  terminalize_pending_turn_result
    ?after_commit
    ~base_path
    ~keeper_name
    ~selection
    ~transition:
      (State.terminalize_pending_turn_completed
         ~applied_at
         ~selection)
    ()
;;

let mark_transition_projected_result state ~transition_id ~retain_previous =
  State.mark_transition_projected ~transition_id ~retain_previous state
;;

let project_selected_outbox_entry_unlocked
      ?(sync = Fs_compat.sync_file_and_parent_strict)
      ~select_entry
      ~append_before_retire
      ~retain_previous
      owner
      state
  =
  let open Result.Syntax in
  match select_entry (State.transition_outbox state) with
  | None -> Ok ()
  | Some (entry : State.outbox_entry) ->
    (* Do not append if the replacement checkpoint cannot be read back. *)
    let* projected =
      mark_transition_projected_result
        state
        ~transition_id:entry.receipt.transition_id
        ~retain_previous
    in
    let* projected = bump_revision projected in
    (* The current full transition is itself durable evidence. Preserve it
       before replacement, including when an older binary projected it. *)
    let* () = match State.last_transition state with
      | None -> Ok ()
      | Some previous when is_scheduled_source (State.transition_source previous.transition)
                           && not (ledger_compatible previous) ->
        Error "cannot confirm an invalid historical schedule occurrence"
      | Some previous ->
        let directory = keeper_runtime_dir_of_owner owner in
        let* () = Keeper_verdict_receipt.record ~owner ~directory previous in
        Keeper_board_attention_receipt.record ~owner ~directory
          (State.transition_source previous.transition) in
    let* fork = Keeper_fork_receipt.record_projected ~owner ~state
        ~directory:(keeper_runtime_dir_of_owner owner) entry in
    let* () = append_before_retire state entry in
    let* () =
      if fork || Keeper_verdict_receipt.is_verdict entry.receipt
         || Option.is_some (board_identity (State.transition_source entry.receipt.transition)) then
        save_state_unlocked_with ~notify:false ~save_snapshot:(save_snapshot_atomic_strict ~sync) owner projected
      else save_state_unlocked ~notify:false owner projected
    in
    let* () = compact_transition_wals_unlocked ~sync owner in
    notify_state_change_observer ~schedule_changed:(is_scheduled_transition entry.receipt) owner;
    Ok ()
;;

let project_transition_outbox_result
      ~append_before_retire
      ~retain_previous
      ~base_path
      ~keeper_name
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  try
    Owner_lock.with_durable_lock owner (fun () ->
      let* state = load_state_unlocked owner in
      project_selected_outbox_entry_unlocked
        ~select_entry:(function [] -> None | entry :: _ -> Some entry)
        ~append_before_retire
        ~retain_previous
        owner
        state)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "event queue transition projection raised keeper=%s: %s"
         keeper_name
         (Printexc.to_string exn))
;;

let project_transition_outbox_entry_result
      ~transition_id
      ~append_before_retire
      ~retain_previous
      ~base_path
      ~keeper_name
  =
  let open Result.Syntax in
  let* owner = resolve_owner ~base_path ~keeper_name in
  try
    Owner_lock.with_durable_lock owner (fun () ->
      let* state = load_state_unlocked owner in
      project_selected_outbox_entry_unlocked
        ~select_entry:(fun entries ->
          List.find_opt
            (fun (entry : State.outbox_entry) ->
               String.equal entry.receipt.transition_id transition_id)
            entries)
        ~append_before_retire
        ~retain_previous
        owner
        state)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "event queue transition projection raised keeper=%s: %s"
         keeper_name
         (Printexc.to_string exn))
;;

type queue_residence_unknown_reason =
  Keeper_event_queue_fleet_projection.queue_residence_unknown_reason =
  | First_admission_not_recorded
  | Queue_observation_incomplete
  | Clock_observation_invalid

type queue_residence =
  Keeper_event_queue_fleet_projection.queue_residence =
  | Empty
  | Observed of { oldest_admitted_at : float; oldest_age_seconds : float }
  | Unknown of queue_residence_unknown_reason

let queue_residence_to_yojson = Keeper_event_queue_fleet_projection.queue_residence_to_yojson
let queue_residence_of_yojson = Keeper_event_queue_fleet_projection.queue_residence_of_yojson
let queue_residence_of_selections = Keeper_event_queue_fleet_projection.queue_residence_of_selections

type owner_lifecycle = Keeper_event_queue_fleet_projection.owner_lifecycle =
  | Runnable
  | Recoverable
  | Retained_disabled
  | Paused_dead
  | Shutdown_fenced
  | Lifecycle_unknown of string

let keeper_summary ~base_path ~owner_lifecycle keeper_name =
  let owner_lifecycle = owner_lifecycle ~keeper_name in
  match load_state_result ~base_path ~keeper_name with
  | Ok state ->
    Keeper_event_queue_fleet_projection.keeper_summary_of_state
      ~keeper_name ~owner_lifecycle state
  | Error message ->
    let read_errors =
      diagnose_snapshot_read_error ~base_path ~keeper_name message
      |> List.map (fun error -> error.message)
    in
    Keeper_event_queue_fleet_projection.keeper_summary_unavailable
      ~keeper_name ~owner_lifecycle ~read_errors
;;

let fleet_summary_json ~now ~base_path ~owner_lifecycle =
  let discovery = discover_keeper_names_with_durable_state ~base_path in
  let summaries =
    List.map (keeper_summary ~base_path ~owner_lifecycle) discovery.keeper_names
  in
  let projection_base_path =
    match Owner_lock.canonical_base_path base_path with
    | Ok path -> path
    | Error _ -> base_path
  in
  Keeper_event_queue_fleet_projection.fleet_summary_json
    ~now ~base_path:projection_base_path ~discovery_error:discovery.read_error summaries
;;

module For_testing = struct
  let checkpoint_with_sync ?(after_commit = ignore) ~sync ~base_path ~keeper_name operation =
    let open Result.Syntax in
    let* owner = resolve_owner ~base_path ~keeper_name in
    Owner_lock.with_durable_lock owner (fun () ->
      match operation with
      | `Read -> Result.map ignore (load_state_unlocked ~sync owner)
      | `Ack selection ->
        commit_transform_unlocked ~sync ~after_commit owner (ack_selection ~selection)
      | `Confirm (selection : State.pending_selection) ->
        commit_transform_unlocked ~sync ~strict_snapshot_durability:true
          ~after_commit ~refresh:after_commit owner
          (confirm_pending_transform owner ~source_incarnation:selection.admitted_revision selection.source)
      | `Project id ->
        let* state = load_state_unlocked ~sync owner in
        project_selected_outbox_entry_unlocked ~sync
          ~select_entry:(List.find_opt (fun (e : State.outbox_entry) ->
            String.equal e.receipt.transition_id id))
          ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> false) owner state
      | (`Add source | `Strict source) as write ->
        let strict_snapshot_durability = match write with `Strict _ -> true | `Add _ -> false in
        commit_transform_unlocked ~sync ~strict_snapshot_durability owner ~after_commit
          (fun state ->
            let+ next = State.with_pending_at ~admitted_at:(Unix.gettimeofday ())
              (Keeper_event_queue.enqueue (State.pending state) source) state in
            next, ()))
  ;;

  let ack_pending_with_before_write = ack_pending_with
  let ack_source_terminal_with_before_write = ack_source_terminal_with

  let move_aside_with_sync ~sync_intent ~base_path ~keeper_name ~rejected_path_of =
    move_aside_with ~after_read:None ~sync_intent ~rename:Fs_compat.rename_noreplace
      ~before_clear:ignore ~base_path ~keeper_name ~rejected_path_of
    |> Result.map (fun _ -> ())
  ;;

  let move_aside_with_rename ~rename ~before_clear ~base_path ~keeper_name ~rejected_path_of =
    move_aside_with ~after_read:None ~sync_intent:Fs_compat.sync_file_and_parent_strict
      ~rename ~before_clear ~base_path ~keeper_name ~rejected_path_of
    |> Result.map (fun _ -> ())
  ;;

  let move_aside_with_read_interleave ~after_read ~base_path ~keeper_name ~rejected_path_of =
    move_aside_with ~after_read:(Some after_read) ~sync_intent:Fs_compat.sync_file_and_parent_strict
      ~rename:Fs_compat.rename_noreplace ~before_clear:ignore
      ~base_path ~keeper_name ~rejected_path_of
    |> Result.map (fun _ -> ())
  ;;

  let validate_existing_state_with_interleave ~after_read ~before_reread ~base_path ~keeper_name =
    validate_existing_state_with ~after_read ~before_reread ~base_path ~keeper_name ()
    |> Result.map_error read_only_failure_to_string
  ;;

  let enqueue_verdict_with_confirmation ~confirm_snapshot ~base_path ~keeper_name stimulus =
    enqueue_verdict_with ~confirm_snapshot ~retained_verdict:(fun _ -> Ok No_record) ~after_commit:ignore ~base_path ~keeper_name stimulus
  ;;

  let recover_retained_verdict_with ~save_receipt ~sync_receipt ~base_path ~keeper_name stimulus =
    enqueue_verdict_with ~save_receipt ~sync_receipt ~retained_verdict:(fun _ -> Ok Delivered)
      ~after_commit:ignore ~base_path ~keeper_name stimulus
  ;;

  let fork_receipt_path owner ~id =
    Keeper_fork_receipt.path ~owner ~directory:(keeper_runtime_dir_of_owner owner) ~id
  ;;

  let board_receipt_path owner ~candidate_id =
    Keeper_board_attention_receipt.path ~owner ~directory:(keeper_runtime_dir_of_owner owner)
      ~candidate_id
  ;;

  let verdict_receipt_path owner ~post_id =
    Keeper_verdict_receipt.path ~owner ~directory:(keeper_runtime_dir_of_owner owner) ~post_id
  ;;

  let enqueue_stimulus_once_with_confirmation
        ~confirm_snapshot ~already_delivered ~base_path ~keeper_name stimulus =
    enqueue_stimulus_once_with ~confirm_snapshot ~already_delivered
      ~after_commit:ignore ~base_path ~keeper_name stimulus
    |> Result.map (fun _ -> ())
  ;;

  let load_selections_with_contention = load_selections_with_contention

  let load_state_with_read_interleave ~after_read ~base_path ~keeper_name =
    match resolve_owner ~base_path ~keeper_name with
    | Error _ as error -> error
    | Ok owner -> Owner_lock.with_durable_lock owner (fun () ->
        load_state_unlocked ~after_read owner)
  ;;

  let observe_state_result_with_interleave = observe_state_result_with
  ;;

  let observe_snapshot_with_errors_with_interleave =
    observe_snapshot_with_errors_with
  ;;

  let snapshot_cache_reads () = Atomic.get snapshot_cache_read_counter
  let snapshot_cache_hits () = Atomic.get snapshot_cache_hit_counter

  let reset_snapshot_cache_for_testing () =
    (* A reset re-reads the file; it does not start a new process. The durable
       confirmations this process recorded stay, so a cold reload cannot make
       an already confirmed binding look unconfirmed and re-publish it. The
       unconfirmed path is exercised by a failed parent fsync, not by this
       hook. *)
    Stdlib.Mutex.protect snapshot_cache_mutex (fun () -> Hashtbl.reset snapshot_cache);
    Atomic.set snapshot_cache_read_counter 0;
    Atomic.set snapshot_cache_hit_counter 0
  ;;
end
