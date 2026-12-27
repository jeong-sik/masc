module Objects = Agent_core.Checkpoint_objects
open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode
open Keeper_checkpoint_store_summary

(* ── disk-SSOT monotonic checkpoint transaction ──────
   One stable per-session lock covers canonical disk load, comparison,
   durable publication, and history capture. The canonical file is the only
   admission watermark; no process-local checkpoint truth is retained. *)

type save_agent_core_relation = [ `Cold | `Forward | `Equal ]

type full_plan_reason =
  | No_stored_head
  | No_proof
  | Onto_refused of Objects.onto_refusal
  | Onto_unencodable
  | Onto_unreadable

type plan_route =
  | Planned_onto_head
  | Planned_in_full of full_plan_reason
  | Planned_after_base of full_plan_reason
      (** A tail's save planned after its base in the stored head
          ({!Objects.plan_after_base}), for the reason it was not planned
          onto the head. *)

let full_plan_reason_label = function
  | No_stored_head -> "no_stored_head"
  | No_proof -> "no_proof"
  | Onto_refused Objects.Onto_not_proven -> "not_proven"
  | Onto_refused Objects.Onto_not_at_base -> "not_at_base"
  | Onto_refused Objects.Onto_objects_absent -> "objects_absent"
  | Onto_refused (Objects.Onto_rewrites_closed_turns _) -> "rewrites_closed_turns"
  | Onto_unencodable -> "unencodable"
  | Onto_unreadable -> "unreadable"

let plan_route_label = function
  | Planned_onto_head -> "onto_head"
  | Planned_in_full reason -> "full:" ^ full_plan_reason_label reason
  | Planned_after_base reason -> "after_base:" ^ full_plan_reason_label reason

type save_agent_core_outcome =
  | Saved of
      { relation : save_agent_core_relation
      ; turn_count : int
      ; canonical_bytes : int
      ; plan_route : plan_route
      ; checkpoint : Agent_core.Checkpoint.t
      ; content_digest : Agent_core_sha256.t
      ; head_digest : Agent_core.Checkpoint_objects.digest
      ; written : Agent_core.Checkpoint_objects.proof
      }
  | Stale_noop of { incoming_turn_count : int; known_turn_count : int }

let save_result_log_fields = function
  | Ok (Saved { canonical_bytes; plan_route; _ }) ->
    Printf.sprintf "canonical_bytes=%d plan=%s outcome=saved" canonical_bytes
      (plan_route_label plan_route)
  | Ok (Stale_noop _) -> "canonical_bytes=unknown plan=none outcome=stale_noop"
  | Error _ -> "canonical_bytes=unknown plan=none outcome=error"

let save_relation ~known ~incoming =
  match known with
  | None -> `Cold
  | Some previous when incoming > previous -> `Forward
  | Some _ -> `Equal

type unix_failure =
  { error : Unix.error
  ; operation : string
  ; argument : string
  }

type directory_failure =
  | Directory_unix_failure of unix_failure
  | Directory_other_failure of string
  | Directory_leaf_invalid of
      { session_dir : string
      ; leaf : string
      }

(* Why a tail's save has no place in the store: writing it would drop the
   messages before its base. *)
type tail_refusal =
  | Tail_without_stored_head
      (** The store holds no head, and the tail's base is past message 0. *)
  | Tail_base_refused of Objects.after_base_refusal

type save_agent_core_error =
  | Invalid_session_id of string
  | Session_directory_unavailable of directory_failure
  | Existing_checkpoint_unreadable of checkpoint_load_error
  | Checkpoint_unencodable of Agent_core.Error.t
      (** The checkpoint codec refused the messages or the fields around them,
          and dropping unencodable json did not give a copy it accepts. *)
  | Objects_write_failed of Keeper_checkpoint_object_store.write_error
  | Canonical_write_failed of Keeper_fs.durable_write_error
  | Transaction_lock_failed of File_lock_eio.durable_lock_error
  | Structurally_invalid of Keeper_transcript_unit.structural_error
      (** The messages do not satisfy the tool-protocol contract a reload has
          to replay. One of the three writers ran this check before calling
          here; the mid-run sink and finalize assembled their checkpoint
          directly and did not, so a broken history was admitted by the two
          hottest paths (#25561). The check belongs at the write boundary
          every writer passes through. *)
  | Tail_not_placed of tail_refusal

let checkpoint_load_error_to_string = function
  | Not_found -> "checkpoint not found"
  | Superseded_version { expected; got } ->
    Printf.sprintf
      "checkpoint version %d is superseded by %d" got expected
  | Newer_version { expected; got } ->
    Printf.sprintf
      "checkpoint version %d was written by a later binary; this one reads %d"
      got expected
  | Store_error detail
  | Parse_error detail
  | Io_error detail
  | Read_failed { detail; _ }
  | Agent_core_error detail -> detail
  | Objects_invalid error -> Objects.load_error_to_string error

let save_agent_core_error_to_string = function
  | Invalid_session_id reason -> reason
  | Session_directory_unavailable (Directory_unix_failure failure) ->
    Printf.sprintf "checkpoint session directory unavailable: %s(%s): %s"
      failure.operation failure.argument (Unix.error_message failure.error)
  | Session_directory_unavailable (Directory_other_failure detail) ->
    "checkpoint session directory unavailable: " ^ detail
  | Session_directory_unavailable (Directory_leaf_invalid { session_dir; leaf }) ->
    Printf.sprintf
      "checkpoint session directory rejected: leaf %S of %S is not a real \
       path segment"
      leaf session_dir
  | Existing_checkpoint_unreadable error ->
    "existing checkpoint unreadable: " ^ checkpoint_load_error_to_string error
  | Checkpoint_unencodable error ->
    "checkpoint cannot be encoded: " ^ Agent_core.Error.to_string error
  | Objects_write_failed error -> Keeper_checkpoint_object_store.write_error_to_string error
  | Canonical_write_failed error ->
    "canonical checkpoint write failed: "
    ^ Keeper_fs.durable_write_error_to_string error
  | Transaction_lock_failed error ->
    "checkpoint transaction lock failed: "
    ^ File_lock_eio.durable_lock_error_to_string error
  | Structurally_invalid error ->
    "checkpoint messages are structurally invalid: "
    ^ Keeper_transcript_unit.show_structural_error error
  | Tail_not_placed Tail_without_stored_head ->
    "checkpoint tail has no stored head to follow"
  | Tail_not_placed (Tail_base_refused refusal) ->
    "checkpoint tail cannot follow the stored head: "
    ^ Objects.after_base_error_to_string (Objects.After_base_refused refusal)

let canonical_session_location session_dir =
  (* Containment boundary for every checkpoint path (issue #25077).
     [Keeper_fs.save_json_durable_atomic ~ownership_root] already rejects
     escapes on the durable-write directory chain, but the lock file, history
     archive, and read paths consume this location without that guard, so the
     leaf is validated here once, before any filesystem side effect. The
     canonical parent is [Unix.realpath] of the *configured* session root:
     resolving a symlinked deployment root to its physical location is the
     purpose of this function, so the parent resolution itself is trusted.
     The leaf, however, must not be a symlink: a link there would redirect
     every checkpoint and lock write through whatever target it names
     ([Keeper_fs] applies the same symlink rejection to its own write
     chains). The lstat check shares the TOCTOU
     caveat documented on [Keeper_fs]: OCaml 5.4 has no portable
     dirfd-relative API, so the caller keeps the subtree process-owned. *)
  let leaf = Filename.basename session_dir in
  if not (leaf_is_real_segment leaf)
  then
    Error
      (Session_directory_unavailable
         (Directory_leaf_invalid { session_dir; leaf }))
  else (
    let parent = Filename.dirname session_dir in
    try
      Fs_compat.mkdir_p parent;
      let location =
        Eio_guard.run_in_systhread ~label:"checkpoint-parent-stat" (fun () ->
          let spelling = parent in
          let parent = Unix.realpath parent in
          if (Unix.stat parent).Unix.st_kind <> Unix.S_DIR
          then
            raise
              (Unix.Unix_error
                 (Unix.ENOTDIR, "checkpoint_session_parent", parent));
          remember_session_root ~spelling parent;
          let location = Filename.concat parent leaf in
          (match Unix.lstat location with
           | { Unix.st_kind = Unix.S_LNK; _ } ->
             raise
               (Unix.Unix_error
                  (Unix.ELOOP, "checkpoint_session_leaf", location))
           | { Unix.st_kind =
                 ( Unix.S_REG
                 | Unix.S_DIR
                 | Unix.S_CHR
                 | Unix.S_BLK
                 | Unix.S_FIFO
                 | Unix.S_SOCK )
             ; _
             } -> ()
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
          location)
      in
      Ok location
    with
    | Unix.Unix_error (error, operation, argument) ->
      Error
        (Session_directory_unavailable
           (Directory_unix_failure { error; operation; argument }))
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error
        (Session_directory_unavailable
           (Directory_other_failure (Printexc.to_string exn))))

let with_session_lock_typed ~session_dir f =
  match canonical_session_location session_dir with
  | Error _ as error -> error
  | Ok session_dir ->
    let lock_path = session_dir ^ ".checkpoint.lock" in
    (match File_lock_eio.with_durable_lock ~lock_path (fun () -> f session_dir) with
     | Ok result -> result
     | Error error -> Error (Transaction_lock_failed error))

let with_session_lock ~session_dir f =
  with_session_lock_typed ~session_dir (fun session_dir -> Ok (f session_dir))
  |> Result.map_error save_agent_core_error_to_string

type purge_history =
  { snapshot_ids : string list
  ; archive_digest : Agent_core_sha256.t
  }

(* A save can replace a snapshot under the same millisecond name. Bind the
   bytes of each head as well as its name, without loading its message objects. *)
let read_purge_history_locked session_dir =
  let module Hash = Agent_core_sha256 in
  let rec digest state = function
    | [] -> Ok (Hash.get state)
    | snapshot_id :: rest ->
      let path = agent_core_history_path ~session_dir ~snapshot_id in
      (match read_checkpoint_bytes ~session_dir path with
       | Error error -> Error (snapshot_id ^ ": " ^ checkpoint_load_error_to_string error)
       | Ok bytes ->
         let entry =
           Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
             Yojson.Safe.to_string (`List [ `String snapshot_id; `String (Hash.hex bytes) ]))
         in
         digest (Hash.feed_string state entry) rest)
  in
  match list_agent_core_history_files ~session_dir with
  | exception Sys_error detail -> Error detail
  | snapshot_ids ->
    Result.map (fun archive_digest -> { snapshot_ids; archive_digest })
      (digest Hash.empty snapshot_ids)
;;

let read_purge_history ~session_dir =
  Result.join (with_session_lock ~session_dir read_purge_history_locked)
;;

let delete_purge_history ~session_dir expected =
  with_session_lock ~session_dir (fun session_dir ->
    match read_purge_history_locked session_dir with
    | Error _ as error -> error
    | Ok current when Agent_core_sha256.equal current.archive_digest expected.archive_digest ->
      Ok (clear_history_files ~session_dir ~snapshot_ids:expected.snapshot_ids)
    | Ok _ -> Error "checkpoint history changed during purge")
  |> Result.join
;;

let archive_agent_core_history_best_effort ~payload_writer ~session_dir ~retained ~head_bytes ckpt =
  try save_agent_core_history ~payload_writer ~session_dir ~retained ~head_bytes ckpt with
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Checkpoint_payload_writer.note payload_writer None;
    Log.Keeper.warn "AGENT_CORE snapshot archive write failed for %s: %s"
      ckpt.session_id (Printexc.to_string exn);
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string CheckpointFailures)
      ~labels:
        [ ( "site"
          , Keeper_checkpoint_store_failure_site.(to_label Agent_core_archive) )
        ]
      ()
