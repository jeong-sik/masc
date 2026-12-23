(* See .mli. *)

open Result.Syntax

module Partition_generation = Keeper_board_attention_partition_generation

type delivery_failure_kind = Keeper_board_attention_candidate_wire.delivery_failure_kind =
  | Durable_delivery_unavailable

type delivery_failure = Keeper_board_attention_candidate_wire.delivery_failure =
  { kind : delivery_failure_kind
  ; detail : string
  ; failed_at : float
  }

type system_one_provenance = Keeper_board_attention_candidate_wire.system_one_provenance =
  { destination_uri : string
  ; answering_model_id : string
  ; request_body_sha256 : string
  }

type judgment_source = Keeper_board_attention_candidate_wire.judgment_source =
  | Exact_attempt of
      { call_id : string
      ; plan_fingerprint : string
      ; request_body_sha256 : string
      }
  | Cli_lane_slot
  | Vendor_system_one of system_one_provenance

type judgment = Keeper_board_attention_candidate_wire.judgment =
  { verdict : Keeper_board_attention_judgment.t
  ; slot_id : string
  ; source : judgment_source
  ; judged_at : float
  }

type delivery = Keeper_board_attention_candidate_wire.delivery =
  | Enqueued_to_keeper_lane
  | Not_relevant

(* A candidate persists the current typed Board signal only. Historical post/comment
   snapshots are neither identity nor judgment input, so retaining them would
   make stale context look authoritative. *)
type pending_state = Keeper_board_attention_candidate_wire.pending_state = { last_delivery_failure : delivery_failure option }

type judged_state = Keeper_board_attention_candidate_wire.judged_state =
  { judgment : judgment
  ; last_delivery_failure : delivery_failure option
  }

type author = Keeper_board_attention_candidate_wire.author =
  | Keeper_author
  | Human_author

type exact_provenance = Keeper_board_attention_candidate_wire.exact_provenance =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }

type visit = Keeper_board_attention_candidate_wire.visit =
  | Http_visit of exact_provenance
  | Cli_visit of
      { runtime_id : string
      ; call_id : string
      ; prompt_sha256 : string
      }

type judgment_failure = Keeper_board_attention_candidate_wire.judgment_failure =
  { last_visit : visit option
  ; partition_id : string
  ; partition_generation : Partition_generation.t
  ; failed_at : float
  }

type failed_state = Keeper_board_attention_candidate_wire.failed_state =
  { failure : judgment_failure
  ; last_delivery_failure : delivery_failure option
  }

type failure_delivery = Keeper_board_attention_candidate_wire.failure_delivery =
  | Failure_enqueued_to_keeper_lane
  | Parent_not_discoverable
  | Keeper_authored_not_forwarded

type consumed_resolution = Keeper_board_attention_candidate_wire.consumed_resolution =
  | Judged_and_delivered of
      { judgment : judgment
      ; delivery : delivery
      }
  | Failed_and_delivered of
      { failure : judgment_failure
      ; delivery : failure_delivery
      }

type consumed_state = Keeper_board_attention_candidate_wire.consumed_state =
  { resolution : consumed_resolution
  ; consumed_at : float
  }

type status = Keeper_board_attention_candidate_wire.status =
  | Pending of pending_state
  | Judged of judged_state
  | Judgment_failed of failed_state
  | Consumed of consumed_state

type candidate = Keeper_board_attention_candidate_wire.candidate =
  { candidate_id : string
  ; keeper_name : string
  ; signal : Board_dispatch.board_signal
  ; audience : Board.audience
  ; author : author
  ; keeper_context : Yojson.Safe.t
        (* 후보가 속한 파티션의 정체성이다 ([Context_key]). 소비된 뒤에도
           소속을 확인하므로 상태와 함께 사라지지 않는다. *)
  ; recorded_at : float
  ; status : status
  }

type record_result =
  | Recorded of candidate
  | Duplicate of candidate
  | Record_error of string

type persistence =
  | Candidate_recorded
  | Candidate_already_present

type wake_decision =
  | Judgment_worker_requested of Keeper_board_attention_worker_wake.wake_result
  | Wake_not_required

type record_acceptance =
  { candidate : candidate
  ; persistence : persistence
  ; wake : wake_decision
  }

exception Candidate_unavailable of string

let dirname = "board_attention_candidates"

let candidate_dir base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    dirname
;;

let candidate_path ~base_path ~keeper_name =
  Filename.concat
    (candidate_dir base_path)
    (Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name ^ ".jsonl")
;;

let ledger_path = candidate_path

include
  (Keeper_board_attention_candidate_wire :
    module type of Keeper_board_attention_candidate_wire
      with type delivery_failure_kind := delivery_failure_kind
       and type delivery_failure := delivery_failure
       and type system_one_provenance := system_one_provenance
       and type judgment_source := judgment_source
       and type judgment := judgment
       and type delivery := delivery
       and type pending_state := pending_state
       and type judged_state := judged_state
       and type consumed_state := consumed_state
       and type author := author
       and type exact_provenance := exact_provenance
       and type visit := visit
       and type judgment_failure := judgment_failure
       and type failed_state := failed_state
       and type failure_delivery := failure_delivery
       and type consumed_resolution := consumed_resolution
       and type status := status
       and type candidate := candidate
       and module Partition_generation := Partition_generation)

let report_rejected_rows ~context rejected =
  match rejected with
  | [] -> ()
  | (line_number, detail) :: _ ->
    Log.Keeper.warn
      "candidate ledger %s: skipped %d unreadable row(s); first is line %d: %s"
      context
      (List.length rejected)
      line_number
      detail
;;

(* Ledger store.

   Every access to a ledger path goes through the [Fs_compat] private JSONL
   stable-lock transaction family: readers take the bytes after a known
   cursor, writers append at that cursor, and compaction rewrites at it. The
   temp+rename family must not touch the same path; its rename would strand an
   appender on the old inode (see the contract on
   [Fs_compat.append_private_jsonl_durable_locked_at_cursor_result]).

   One in-process state per ledger path is the latest-row-per-id projection
   readers get; the file is its durable log. Before this, every update
   re-parsed and rewrote the whole ledger; measured 2026-09-05 on a 25 MB
   ledger, that was ~4.5 GB allocated per 4 minutes across the fleet (RFC
   main-domain-scheduler-latency §8, P4a). *)
type regular_file_stamp =
  { stamp_dev : int
  ; stamp_ino : int
  ; stamp_size : int
  ; stamp_perm : int
  ; stamp_uid : int
  ; stamp_gid : int
  ; stamp_mtime : float
  ; stamp_ctime : float
  }

type data_file_stamp =
  | Data_missing
  | Data_regular of regular_file_stamp

type ledger_stamp =
  { data_stamp : data_file_stamp
  ; lock_stamp : regular_file_stamp
  }

type ledger_state =
  { by_id : (int * candidate) Candidate_map.t
    (* first index among the decoded rows on disk, and the latest row of that id *)
  ; latest : candidate list (* [by_id] in first-index order; what readers get *)
  ; decoded_rows : int (* rows on disk the decoder accepted; also the next first index *)
  ; rejected_rows : int (* rows on disk the decoder refused *)
  ; cursor : Fs_compat.Private_jsonl_cursor.t (* store identity and end offset *)
  ; stamp : ledger_stamp option
    (* [lstat] snapshot of the data and lock files matching [cursor], used by
       read-only callers to skip the systhread + POSIX lockf round-trip when
       neither file changed. *)
  }

let regular_stamp_of_stats (st : Unix.stats) =
  { stamp_dev = st.Unix.st_dev
  ; stamp_ino = st.Unix.st_ino
  ; stamp_size = st.Unix.st_size
  ; stamp_perm = st.Unix.st_perm land 0o7777
  ; stamp_uid = st.Unix.st_uid
  ; stamp_gid = st.Unix.st_gid
  ; stamp_mtime = st.Unix.st_mtime
  ; stamp_ctime = st.Unix.st_ctime
  }
;;

let regular_stamp_matches (expected : regular_file_stamp) (st : Unix.stats) =
  st.Unix.st_kind = Unix.S_REG
  && st.Unix.st_nlink = 1
  && Int.equal st.Unix.st_dev expected.stamp_dev
  && Int.equal st.Unix.st_ino expected.stamp_ino
  && Int.equal st.Unix.st_size expected.stamp_size
  && Int.equal (st.Unix.st_perm land 0o7777) expected.stamp_perm
  && Int.equal st.Unix.st_uid expected.stamp_uid
  && Int.equal st.Unix.st_gid expected.stamp_gid
  && Float.equal st.Unix.st_mtime expected.stamp_mtime
  && Float.equal st.Unix.st_ctime expected.stamp_ctime
;;

let capture_lock_stamp ~path =
  let lock_path = Fs_compat.private_jsonl_lock_path path in
  match Unix.lstat lock_path with
  | exception (Unix.Unix_error _ | Sys_error _) -> None
  | st
    when st.Unix.st_kind = Unix.S_REG
         && st.Unix.st_nlink = 1
         && Int.equal st.Unix.st_size Fs_compat.private_jsonl_stable_lock_ready_size
         && (st.Unix.st_perm land 0o7777) = 0o600 ->
    Some (regular_stamp_of_stats st)
  | (_ : Unix.stats) -> None
;;

let capture_data_stamp ~path (cursor : Fs_compat.Private_jsonl_cursor.t) =
  if Fs_compat.Private_jsonl_cursor.is_missing cursor
  then
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some Data_missing
    | exception (Unix.Unix_error _ | Sys_error _) -> None
    | (_ : Unix.stats) -> None
  else
    match Unix.lstat path with
    | exception (Unix.Unix_error _ | Sys_error _) -> None
    | st when Fs_compat.Private_jsonl_cursor.matches_regular_stats cursor st ->
      Some (Data_regular (regular_stamp_of_stats st))
    | (_ : Unix.stats) -> None
;;

let capture_ledger_stamp ~path cursor =
  match capture_data_stamp ~path cursor, capture_lock_stamp ~path with
  | Some data_stamp, Some lock_stamp -> Some { data_stamp; lock_stamp }
  | Some _, None | None, (Some _ | None) -> None
;;

let lock_stamp_matches ~path (expected : regular_file_stamp) =
  let lock_path = Fs_compat.private_jsonl_lock_path path in
  match Unix.lstat lock_path with
  | exception (Unix.Unix_error _ | Sys_error _) -> false
  | st ->
    Int.equal st.Unix.st_size Fs_compat.private_jsonl_stable_lock_ready_size
    && (st.Unix.st_perm land 0o7777) = 0o600
    && regular_stamp_matches expected st
;;

let data_stamp_matches ~path = function
  | Data_missing ->
    (match Unix.lstat path with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
     | exception (Unix.Unix_error _ | Sys_error _) -> false
     | (_ : Unix.stats) -> false)
  | Data_regular expected ->
    (match Unix.lstat path with
     | exception (Unix.Unix_error _ | Sys_error _) -> false
     | st -> regular_stamp_matches expected st)
;;

let ledger_stamp_matches ~path (stamp : ledger_stamp) =
  data_stamp_matches ~path stamp.data_stamp
  && lock_stamp_matches ~path stamp.lock_stamp
;;

type ledger_entry =
  { ledger_mutex : Cross_context_mutex.t
  ; mutable ledger_cache : ledger_state option
    (* [None]: unknown; the next access reads the whole store *)
  }

let ledger_registry : (string, ledger_entry) Hashtbl.t = Hashtbl.create 16

(* The registry mutex guards only the table lookup, which never yields, so a
   Stdlib mutex is enough there and it works from systhreads and other domains.

   The per-path lock is held across the whole store transaction, and from an
   Eio fiber that transaction runs its Unix I/O in a systhread
   ([Fs_compat.run_blocking_private_file_transaction]), so the holder yields
   while locked. A Stdlib mutex there made any other fiber on the same domain
   that touched the same ledger re-lock the domain's own mutex:
   [Sys_error "Mutex.lock: Resource deadlock avoided"], four keepers each
   losing a turn in the first seconds after the 2026-09-05 boot (#33322).
   [Cross_context_mutex] makes an Eio waiter yield instead, and still
   serialises against systhread and other-domain callers through its Stdlib
   half. *)
let ledger_registry_mutex = Stdlib.Mutex.create ()

let ledger_entry path =
  Stdlib.Mutex.protect ledger_registry_mutex (fun () ->
    match Hashtbl.find_opt ledger_registry path with
    | Some entry -> entry
    | None ->
      let entry = { ledger_mutex = Cross_context_mutex.create (); ledger_cache = None } in
      Hashtbl.add ledger_registry path entry;
      entry)
;;

let empty_ledger_state cursor =
  { by_id = Candidate_map.empty
  ; latest = []
  ; decoded_rows = 0
  ; rejected_rows = 0
  ; cursor
  ; stamp = None
  }
;;

let apply_decoded_rows state rows =
  let decoded_rows, by_id =
    index_rows ~decoded_rows:state.decoded_rows ~by_id:state.by_id rows
  in
  { state with by_id; latest = ordered_latest by_id; decoded_rows }
;;

let store_error = Fs_compat.private_jsonl_transaction_error_to_string

let observe_settlement_warning ~path error =
  Log.Keeper.error
    "board attention candidate ledger: descriptor settlement incomplete path=%s detail=%s"
    path
    (store_error error)
;;

let snapshot_result ~path result =
  match Fs_compat.private_jsonl_read_success_receipt result with
  | Error error -> Error (store_error error)
  | Ok { Fs_compat.value; settlement_error } ->
    Option.iter (observe_settlement_warning ~path) settlement_error;
    Ok value
;;

let cursor_result ~path result =
  match Fs_compat.private_jsonl_cursor_success_receipt result with
  | Error error -> Error (store_error error)
  | Ok { Fs_compat.value; settlement_error } ->
    Option.iter (observe_settlement_warning ~path) settlement_error;
    Ok value
;;

let apply_snapshot ~path state (snapshot : Fs_compat.private_jsonl_read) =
  let { rows; rejected } = parse_rows snapshot.Fs_compat.bytes in
  report_rejected_rows ~context:path rejected;
  let state = apply_decoded_rows state rows in
  { state with
    rejected_rows = state.rejected_rows + List.length rejected
  ; cursor = snapshot.Fs_compat.cursor
  ; stamp = capture_ledger_stamp ~path snapshot.Fs_compat.cursor
  }
;;

(* Under [entry.ledger_mutex]. Reads only the bytes after the cached cursor. A
   replaced, truncated, or removed store is a [Cursor_mismatch]; the cache is
   dropped and the state rebuilt from a whole-store read. Any other failure
   drops the cache so the next access reads the store again. *)
let rec refresh_ledger_locked ~path entry =
  let after = Option.map (fun state -> state.cursor) entry.ledger_cache in
  match Fs_compat.read_private_jsonl_durable_locked_result path ~after with
  | Error (Fs_compat.Cursor_mismatch _) when Option.is_some after ->
    entry.ledger_cache <- None;
    refresh_ledger_locked ~path entry
  | (Error (Fs_compat.Transaction_content_changed _ | Fs_compat.Invalid_transaction_suffix | (Fs_compat.Stable_lock_contended _ | (Fs_compat.Unexpected_stable_lock_permissions _ | (Fs_compat.Invalid_stable_lock_state _ | (Fs_compat.Unexpected_transaction_file_kind _ | (Fs_compat.Ambiguous_transaction_file_identity _ | (Fs_compat.Transaction_path_binding_changed _ | (Fs_compat.Incomplete_transaction_tail _ | (Fs_compat.Private_jsonl_operation_failed _ | (Fs_compat.Rewrite_stage_failed _ | (Fs_compat.Rewrite_published_durability_unknown _ | (Fs_compat.Transaction_settlement_failed _ | Fs_compat.Transaction_append_failed _)))))))))))) | Ok _ | Error (Cursor_mismatch _)) as result -> (match snapshot_result ~path result with
     | Error error ->
       entry.ledger_cache <- None;
       Error error
     | Ok snapshot ->
       let base =
         match entry.ledger_cache with
         | Some state -> state
         | None -> empty_ledger_state snapshot.Fs_compat.cursor
       in
       let state = apply_snapshot ~path base snapshot in
       entry.ledger_cache <- Some state;
       Ok state)
;;

let refresh_ledger ~allow_stat_fast_path ~path entry =
  match entry.ledger_cache with
  | Some ({ stamp = Some stamp; _ } as state)
    when allow_stat_fast_path && ledger_stamp_matches ~path stamp ->
    Ok state
  | Some _ | None -> refresh_ledger_locked ~path entry
;;

(* Rejections are returned, not only logged: a caller that must fail closed on
   an unreadable row can see it, and a test can name the reason. Callers that
   only want the readable candidates use [load_candidates]. This read takes the
   whole store and leaves the cache alone. *)
let load_candidates_with_rejections ~base_path ~keeper_name =
  let path = candidate_path ~base_path ~keeper_name in
  let* snapshot =
    Fs_compat.read_private_jsonl_durable_locked_result path ~after:None
    |> snapshot_result ~path
  in
  let { rows; rejected } = parse_rows snapshot.Fs_compat.bytes in
  report_rejected_rows ~context:path rejected;
  Ok (latest_candidates rows, rejected)
;;

(* Process-start recovery only, as in the partition ledger: a torn tail left
   by a mid-append crash is cut to the last complete row under the store's
   stable lock. General reads keep refusing an incomplete tail. *)
let recover_for_process_start ~base_path ~keeper_name =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Candidate (fun mark_attempt ->
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  try
    Cross_context_mutex.with_durable_lock entry.ledger_mutex (fun () ->
      entry.ledger_cache <- None;
      mark_attempt ();
      Fs_compat.recover_private_jsonl_durable_locked_result path
      |> snapshot_result ~path
      |> Result.map (fun (snapshot : Fs_compat.private_jsonl_read) ->
        entry.ledger_cache <-
          Some
            (apply_snapshot
               ~path
               (empty_ledger_state snapshot.Fs_compat.cursor)
               snapshot)))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "Board attention ledger recovery failed keeper=%s path=%s: %s"
         keeper_name
         path
         (Printexc.to_string exn))
  )
;;

let load_candidates ~base_path ~keeper_name =
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  Cross_context_mutex.with_lock entry.ledger_mutex (fun () ->
    Result.map
      (fun state -> state.latest)
      (refresh_ledger ~allow_stat_fast_path:true ~path entry))
;;

let append_row candidate = Yojson.Safe.to_string (candidate_to_json candidate) ^ "\n"

let serialize_candidates candidates =
  String.concat "" (List.map append_row candidates)
;;

(* Dead rows on disk stay bounded by the live set: a write that would leave
   more than [compaction_ratio] times as many decoded rows as live candidates
   rewrites the store as the latest set instead of appending, so the file
   holds at most [compaction_ratio * live] rows plus the rows of that write.
   A store containing rejected rows stays append-only. Rewriting only decoded
   candidates would erase unknown pending obligations and the evidence needed
   for an explicit repair. Reading and appending valid candidates still work. *)
let compaction_ratio = 2

let needs_compaction ~decoded_rows ~rejected_rows ~live =
  rejected_rows = 0 && decoded_rows > compaction_ratio * live
;;

let validate_for_persistence candidates =
  List.fold_left
    (fun validation candidate ->
       let* () = validation in
       validate_candidate_for_persistence candidate)
    (Ok ())
    candidates
;;

(* Only the rows this write persists are validated; rows already on disk
   passed validation when they were written, and refusing to compact them
   would wedge the ledger behind a rule tightened since. *)
let update_ledger_many ~base_path ~keeper_name decide =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Candidate (fun mark_attempt ->
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  try
    Cross_context_mutex.with_durable_lock entry.ledger_mutex (fun () ->
      let* state = refresh_ledger ~allow_stat_fast_path:false ~path entry in
      match decide state.latest with
      | Error _ as error -> error
      | Ok (None, result) -> Ok result
      | Ok (Some updated, result) ->
        let* () = validate_for_persistence updated in
        let appended = apply_decoded_rows state updated in
        let compact =
          needs_compaction
            ~decoded_rows:appended.decoded_rows
            ~rejected_rows:appended.rejected_rows
            ~live:(Candidate_map.cardinal appended.by_id)
        in
        let written =
            mark_attempt ();
          if compact
          then
            Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_result
              path
              ~expected:state.cursor
              (serialize_candidates appended.latest)
          else
            Fs_compat.append_private_jsonl_durable_locked_at_cursor_result
              path
              ~expected:state.cursor
              (serialize_candidates updated)
        in
        (match cursor_result ~path written with
         | Error error ->
           entry.ledger_cache <- None;
           Error error
         | Ok cursor ->
           let stamp = capture_ledger_stamp ~path cursor in
           let next =
             if compact
             then { (apply_decoded_rows (empty_ledger_state cursor) appended.latest) with stamp }
             else { appended with cursor; stamp }
           in
           entry.ledger_cache <- Some next;
           Ok result))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "Board attention ledger update failed keeper=%s path=%s: %s"
         keeper_name
         path
         (Printexc.to_string exn))
  )
;;

let update_ledger ~base_path ~keeper_name decide =
  update_ledger_many ~base_path ~keeper_name (fun candidates ->
    match decide candidates with
    | Error _ as error -> error
    | Ok (None, result) -> Ok (None, result)
    | Ok (Some candidate, result) -> Ok (Some [ candidate ], result))
;;

let purge ~base_path ~keeper_name =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Candidate (fun mark_attempt ->
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  Cross_context_mutex.with_durable_lock entry.ledger_mutex (fun () ->
    (* Keep the registry entry: a queued writer must not acquire a different
       mutex after purge. Invalidate even on failure, which may follow unlink. *)
    entry.ledger_cache <- None;
    mark_attempt ();
    Fs_compat.purge_private_jsonl_durable_locked_result path
    |> cursor_result ~path
    |> Result.map (fun _cursor -> ()))
  )
;;


(* The replay gate's coordinate for a signal: exactly what the world
   observation scanner compares against the keeper's Board cursor
   (keeper_world_observation.ml signal_after_cursor), which pairs every
   comment's creation time with its parent post id. post_created carries
   its creation time only while the post is unedited — an edit mints
   post_updated with the edit timestamp instead — and comments carry their
   creation time, so the token of a persisted signal never moves (#41422).
   Reactions and votes have no replay coordinate: the replay path never
   mints them, only the live emit does. *)
let signal_cursor_token (signal : Board_dispatch.board_signal) =
  match signal.kind with
  | Board_dispatch.Board_post_created ->
    Option.map (fun ts -> ts, signal.post_id) signal.updated_at
  | Board_dispatch.Board_post_updated { content_updated_at } ->
    Some (content_updated_at, signal.post_id)
  | Board_dispatch.Board_comment_added _ ->
    Option.map (fun ts -> ts, signal.post_id) signal.updated_at
  | Board_dispatch.Board_reaction_changed _
  | Board_dispatch.Board_vote_cast _ -> None
;;

(* A Consumed candidate at or before the keeper's Board cursor can never be
   re-minted by the replay gate, so removing its row cannot resurrect the
   event. A consumed row ahead of the cursor, a row without a replay
   coordinate, and every non-terminal status stay. *)
let removable_consumed ~cursor candidate =
  match candidate.status with
  | Consumed _ -> (
    match signal_cursor_token candidate.signal with
    | Some token ->
      Board_signal.compare_cursor_token
        token
        (fst cursor, Option.value ~default:"" (snd cursor))
      <= 0
    | None -> false)
  | Pending _ | Judged _ | Judgment_failed _ -> false
;;

(* Under the ledger lock. A prune rewrites the whole store instead of
   appending: dropping rows through the append path would leave the consumed
   rows on disk and re-run this rewrite decision on every wake, growing the
   file without bound. The rewrite carries exactly the kept rows, so rejected
   rows must block it — their "no rewrite until repaired" rule is what makes
   this a no-op (0) instead of a data loss. The rewrite is at-cursor: a
   concurrent keeper process that moves the cursor makes the whole prune fail
   instead of dropping that process's row. *)
let prune_consumed_behind_cursor ~base_path ~keeper_name ~open_partition_candidates cursor =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Candidate (fun mark_attempt ->
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  try
    Cross_context_mutex.with_durable_lock entry.ledger_mutex (fun () ->
      let* state = refresh_ledger ~allow_stat_fast_path:false ~path entry in
      if state.rejected_rows > 0
      then Ok 0
      else
        let kept =
          List.filter
            (fun candidate ->
               not
                 (removable_consumed ~cursor candidate
                  && not (List.mem candidate.candidate_id open_partition_candidates)))
            state.latest
        in
        let removed = List.length state.latest - List.length kept in
        if removed = 0
        then Ok 0
        else
          let* () = validate_for_persistence kept in
          let written =
            mark_attempt ();
            Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_result
              path
              ~expected:state.cursor
              (serialize_candidates kept)
          in
          (match cursor_result ~path written with
           | Error error ->
             entry.ledger_cache <- None;
             Error error
           | Ok cursor ->
             let next =
               { (apply_decoded_rows (empty_ledger_state cursor) kept) with
                 stamp = capture_ledger_stamp ~path cursor
               }
             in
             entry.ledger_cache <- Some next;
             Ok removed))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "Board attention candidate ledger prune failed keeper=%s path=%s: %s"
         keeper_name
         path
         (Printexc.to_string exn))
  )
;;

let find_candidate candidates candidate_id =
  List.find_opt
    (fun candidate -> String.equal candidate.candidate_id candidate_id)
    candidates
;;

type ledger_lookup =
  | In_ledger of candidate
  | Not_in_ledger
  | Behind_rejected_rows of { rejected_rows : int }

(* Under the ledger lock, off the cached state: the readable rows and the
   count of rows the decoder refused come from one read, so the answer never
   pairs the rows of one revision with the count of another. *)
let lookup ~base_path ~keeper_name ~candidate_id =
  let path = candidate_path ~base_path ~keeper_name in
  let entry = ledger_entry path in
  Cross_context_mutex.with_lock entry.ledger_mutex (fun () ->
    Result.map
      (fun state ->
         match find_candidate state.latest candidate_id, state.rejected_rows with
         | Some candidate, (_ : int) -> In_ledger candidate
         | None, 0 -> Not_in_ledger
         | None, rejected_rows -> Behind_rejected_rows { rejected_rows })
      (refresh_ledger ~allow_stat_fast_path:true ~path entry))
;;

let record ~base_path candidate =
  match validate_candidate_for_persistence candidate with
  | Error detail -> Record_error ("invalid Board attention candidate: " ^ detail)
  | Ok () ->
    (match
       update_ledger
         ~base_path
         ~keeper_name:candidate.keeper_name
         (fun candidates ->
            match find_candidate candidates candidate.candidate_id with
            | None -> Ok (Some candidate, Recorded candidate)
            | Some existing
              when signal_identity_equal existing.signal candidate.signal ->
              Ok (None, Duplicate existing)
            | Some _ ->
              Error
                "candidate identity conflict: the same candidate_id has a different Board signal identity")
     with
     | Ok result -> result
     | Error detail -> Record_error detail)
;;

let same_delivery_failure left right =
  left.kind = right.kind && String.equal left.detail right.detail
;;

let same_judgment_source left right =
  match left, right with
  | Cli_lane_slot, Cli_lane_slot -> true
  | Vendor_system_one left, Vendor_system_one right ->
    String.equal left.destination_uri right.destination_uri
    && String.equal left.answering_model_id right.answering_model_id
    && String.equal left.request_body_sha256 right.request_body_sha256
  | ( Exact_attempt left
    , Exact_attempt right ) ->
    String.equal left.call_id right.call_id
    && String.equal left.plan_fingerprint right.plan_fingerprint
    && String.equal left.request_body_sha256 right.request_body_sha256
  | Cli_lane_slot, (Exact_attempt _ | Vendor_system_one _)
  | Exact_attempt _, (Cli_lane_slot | Vendor_system_one _)
  | Vendor_system_one _, (Cli_lane_slot | Exact_attempt _) -> false
;;

let same_judgment left right =
  left.verdict = right.verdict
  && String.equal left.slot_id right.slot_id
  && same_judgment_source left.source right.source
  && Float.equal left.judged_at right.judged_at
;;

(* [None] when [existing] already records [failure]; the next failure to keep
   otherwise. *)
let next_delivery_failure existing failure =
  match existing with
  | Some recorded when same_delivery_failure recorded failure -> None
  | Some _ | None -> Some failure
;;

(* Delivery failures are evidence on a candidate still waiting for delivery:
   a judgment or a judgment failure not yet consumed. A consumed candidate
   has no delivery left to fail. *)
let candidate_with_delivery_failure current failure =
  match current.status with
  | Pending pending ->
    (match next_delivery_failure pending.last_delivery_failure failure with
     | None -> current
     | Some failure ->
       { current with status = Pending { last_delivery_failure = Some failure } })
  | Judged judged ->
    (match next_delivery_failure judged.last_delivery_failure failure with
     | None -> current
     | Some failure ->
       { current with
         status = Judged { judged with last_delivery_failure = Some failure }
       })
  | Judgment_failed failed ->
    (match next_delivery_failure failed.last_delivery_failure failure with
     | None -> current
     | Some failure ->
       { current with
         status = Judgment_failed { failed with last_delivery_failure = Some failure }
       })
  | Consumed _ -> current
;;

(* What recording one judgment on a candidate found. A candidate keeps the
   first judgment written to it, so a second one either repeats it or is
   refused. *)
type judgment_record =
  | Judgment_on_record of candidate
  | Judgment_refused of { recorded : judgment }

let compare_with_recorded current ~recorded ~offered =
  if same_judgment recorded offered
  then Judgment_on_record current
  else Judgment_refused { recorded }
;;

let judgment_failed_detail candidate_id =
  "Board attention candidate whose judgment failed is not judged again: "
  ^ candidate_id
;;

(* The decision runs under the ledger lock, so a judgment another writer
   committed since the caller read the candidate is compared here too. *)
let candidate_kind_of_status = function
  | Pending _ -> Keeper_board_attention_laws.CK_Pending
  | Judged _ -> Keeper_board_attention_laws.CK_Judged
  | Judgment_failed _ -> Keeper_board_attention_laws.CK_Judgment_failed
  | Consumed { resolution = Judged_and_delivered _; _ } ->
      Keeper_board_attention_laws.CK_Consumed_judged
  | Consumed { resolution = Failed_and_delivered _; _ } ->
      Keeper_board_attention_laws.CK_Consumed_failed
;;

let record_judgment ~base_path candidate judgment =
  update_ledger ~base_path ~keeper_name:candidate.keeper_name (fun candidates ->
    match find_candidate candidates candidate.candidate_id with
    | None ->
      Error
        (Printf.sprintf
           "Board attention candidate not found: %s"
           candidate.candidate_id)
    | Some current ->
        let same =
          match current.status with
          | Judged judged -> same_judgment judged.judgment judgment
          | Consumed
              { resolution = Judged_and_delivered { judgment = recorded; _ }
              ; _
              } ->
              same_judgment recorded judgment
          | Pending _ | Judgment_failed _
          | Consumed { resolution = Failed_and_delivered _; _ } ->
              false
        in
        (match
           Keeper_board_attention_laws.candidate_decide
             (candidate_kind_of_status current.status)
             Keeper_board_attention_laws.CA_Record_judgment same false
         with
        | Keeper_board_attention_laws.CD_Write -> (
            match current.status with
            | Pending _ ->
                let updated =
                  { current with
                    status = Judged { judgment; last_delivery_failure = None }
                  }
                in
                Ok (Some updated, Judgment_on_record updated)
            | Judged _ | Judgment_failed _
            | Consumed { resolution = Judged_and_delivered _; _ }
            | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error (judgment_failed_detail candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Already_same
        | Keeper_board_attention_laws.CD_Refused_other -> (
            match current.status with
            | Judged judged ->
                Ok
                  ( None
                  , compare_with_recorded
                      current
                      ~recorded:judged.judgment
                      ~offered:judgment )
            | Consumed
                { resolution = Judged_and_delivered { judgment = recorded; _ }
                ; _
                } ->
                Ok
                  (None, compare_with_recorded current ~recorded ~offered:judgment)
            | Pending _ | Judgment_failed _
            | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error (judgment_failed_detail candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Error_kind ->
            Error (judgment_failed_detail candidate.candidate_id)))
;;

let mark_consumed ~base_path candidate judgment delivery =
  update_ledger ~base_path ~keeper_name:candidate.keeper_name (fun candidates ->
    match find_candidate candidates candidate.candidate_id with
    | None ->
      Error
        (Printf.sprintf
           "Board attention candidate not found: %s"
           candidate.candidate_id)
    | Some current ->
        let same =
          match current.status with
          | Judged judged -> same_judgment judged.judgment judgment
          | Consumed
              { resolution = Judged_and_delivered { judgment = recorded; _ }
              ; _
              } ->
              same_judgment recorded judgment
          | Pending _ | Judgment_failed _
          | Consumed { resolution = Failed_and_delivered _; _ } ->
              false
        in
        let same_delivery =
          match current.status with
          | Consumed
              { resolution = Judged_and_delivered { delivery = recorded; _ }
              ; _
              } ->
              recorded = delivery
          | Pending _ | Judged _ | Judgment_failed _
          | Consumed { resolution = Failed_and_delivered _; _ } ->
              false
        in
        (match
           Keeper_board_attention_laws.candidate_decide
             (candidate_kind_of_status current.status)
             Keeper_board_attention_laws.CA_Consume_judged same same_delivery
         with
        | Keeper_board_attention_laws.CD_Write -> (
            match current.status with
            | Judged _ ->
                let updated =
                  { current with
                    status =
                      Consumed
                        { resolution = Judged_and_delivered { judgment; delivery }
                        ; consumed_at = Time_compat.now ()
                        }
                  }
                in
                Ok (Some updated, updated)
            | Pending _ | Judgment_failed _
            | Consumed { resolution = Judged_and_delivered _; _ }
            | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error
                  ("Board attention candidate consumption conflict: "
                   ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Already_same -> Ok (None, current)
        | Keeper_board_attention_laws.CD_Refused_other -> (
            match current.status with
            | Judged judged when same_judgment judged.judgment judgment ->
                Error
                  ("Board attention candidate consumption conflict: "
                   ^ candidate.candidate_id)
            | Judged _ | Consumed { resolution = Judged_and_delivered _; _ } ->
                Error
                  ("Board attention candidate consumption conflict: "
                   ^ candidate.candidate_id)
            | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error (judgment_failed_detail candidate.candidate_id)
            | Pending _ ->
                Error
                  ("Pending Board attention candidate cannot be consumed: "
                   ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Error_kind -> (
            match current.status with
            | Pending _ ->
                Error
                  ("Pending Board attention candidate cannot be consumed: "
                   ^ candidate.candidate_id)
            | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error (judgment_failed_detail candidate.candidate_id)
            | Judged _ | Consumed { resolution = Judged_and_delivered _; _ } ->
                Error
                  ("Board attention candidate consumption conflict: "
                   ^ candidate.candidate_id))))
;;

let same_judgment_failure (left : judgment_failure) (right : judgment_failure) =
  left.last_visit = right.last_visit
  && String.equal left.partition_id right.partition_id
  && Partition_generation.equal left.partition_generation right.partition_generation
  && Float.equal left.failed_at right.failed_at
;;

(* A refusal belongs to the exact result just offered to the queue.
   Re-read under the candidate lock. A concurrent completion wins and
   a different generation cannot inherit this attempt's failure. *)
let record_delivery_failure ~base_path candidate failure =
  let same_result current =
    match candidate.status, current.status with
    | Judged offered, (Judged { judgment; _ }
        | Consumed { resolution = Judged_and_delivered { judgment; _ }; _ }) ->
      same_judgment offered.judgment judgment
    | Judgment_failed offered, (Judgment_failed { failure; _ }
        | Consumed { resolution = Failed_and_delivered { failure; _ }; _ }) ->
      same_judgment_failure offered.failure failure
    | (Pending _ | Consumed _), _
    | Judged _, (Pending _ | Judgment_failed _
        | Consumed { resolution = Failed_and_delivered _; _ })
    | Judgment_failed _, (Pending _ | Judged _
        | Consumed { resolution = Judged_and_delivered _; _ }) -> false in
  update_ledger ~base_path ~keeper_name:candidate.keeper_name (fun candidates ->
    match find_candidate candidates candidate.candidate_id with
    | Some current when same_result current ->
      let updated = candidate_with_delivery_failure current failure in
      Ok ((if updated = current then None else Some updated), updated)
    | Some _ | None -> Error ("Board delivery result changed: " ^ candidate.candidate_id))
;;

(* A Pending candidate takes the failure of the walk that judged it. The same
   failure again changes nothing, also once it was consumed. Nothing moves a
   failed candidate back to Pending, so a second walk never reaches this
   candidate. *)
let record_judgment_failure ~base_path ~(candidate : candidate) failure =
  update_ledger ~base_path ~keeper_name:candidate.keeper_name (fun candidates ->
    match find_candidate candidates candidate.candidate_id with
    | None ->
      Error ("Board attention candidate not found: " ^ candidate.candidate_id)
    | Some current ->
        let same_failure =
          match current.status with
          | Judgment_failed { failure = recorded; _ } ->
              same_judgment_failure recorded failure
          | Consumed
              { resolution = Failed_and_delivered { failure = recorded; _ }
              ; _
              } ->
              same_judgment_failure recorded failure
          | Pending _ | Judged _
          | Consumed { resolution = Judged_and_delivered _; _ } ->
              false
        in
        (match
           Keeper_board_attention_laws.candidate_decide
             (candidate_kind_of_status current.status)
             Keeper_board_attention_laws.CA_Record_failure
             same_failure false
         with
        | Keeper_board_attention_laws.CD_Write -> (
            match current.status with
            | Pending _ ->
                let updated =
                  { current with
                    status =
                      Judgment_failed { failure; last_delivery_failure = None }
                  }
                in
                Ok (Some updated, updated)
            | Judgment_failed _
            | Consumed { resolution = Judged_and_delivered _; _ }
            | Consumed { resolution = Failed_and_delivered _; _ }
            | Judged _ ->
                Error
                  ("judged Board attention candidate cannot record a judgment failure: "
                   ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Already_same -> Ok (None, current)
        | Keeper_board_attention_laws.CD_Refused_other -> (
            match current.status with
            | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error
                  ("Board attention candidate records another judgment failure: "
                   ^ candidate.candidate_id)
            | Judged _ | Consumed { resolution = Judged_and_delivered _; _ } ->
                Error
                  ("judged Board attention candidate cannot record a judgment failure: "
                   ^ candidate.candidate_id)
            | Pending _ ->
                Error
                  ("judged Board attention candidate cannot record a judgment failure: "
                   ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Error_kind -> (
            match current.status with
            | Judged _ | Consumed { resolution = Judged_and_delivered _; _ } ->
                Error
                  ("judged Board attention candidate cannot record a judgment failure: "
                   ^ candidate.candidate_id)
            | Pending _ | Judgment_failed _
            | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error
                  ("Board attention candidate records another judgment failure: "
                   ^ candidate.candidate_id))))
;;

(* A failed candidate consumes its failure once, with the delivery that
   decided it. The same consumption again changes nothing. *)
let mark_failure_consumed ~base_path (candidate : candidate) failure delivery =
  update_ledger ~base_path ~keeper_name:candidate.keeper_name (fun candidates ->
    match find_candidate candidates candidate.candidate_id with
    | None ->
      Error ("Board attention candidate not found: " ^ candidate.candidate_id)
    | Some current ->
        let same_failure =
          match current.status with
          | Judgment_failed { failure = recorded; _ } ->
              same_judgment_failure recorded failure
          | Consumed
              { resolution = Failed_and_delivered { failure = recorded; _ }
              ; _
              } ->
              same_judgment_failure recorded failure
          | Pending _ | Judged _
          | Consumed { resolution = Judged_and_delivered _; _ } ->
              false
        in
        let same_delivery =
          match current.status with
          | Consumed
              { resolution = Failed_and_delivered { delivery = recorded; _ }
              ; _
              } ->
              recorded = delivery
          | Pending _ | Judged _ | Judgment_failed _
          | Consumed { resolution = Judged_and_delivered _; _ } ->
              false
        in
        (match
           Keeper_board_attention_laws.candidate_decide
             (candidate_kind_of_status current.status)
             Keeper_board_attention_laws.CA_Consume_failed
             same_failure same_delivery
         with
        | Keeper_board_attention_laws.CD_Write -> (
            match current.status with
            | Judgment_failed _ ->
                let updated =
                  { current with
                    status =
                      Consumed
                        { resolution = Failed_and_delivered { failure; delivery }
                        ; consumed_at = Time_compat.now ()
                        }
                  }
                in
                Ok (Some updated, updated)
            | Pending _ | Judged _
            | Consumed { resolution = Judged_and_delivered _; _ }
            | Consumed { resolution = Failed_and_delivered _; _ } ->
                Error
                  ("Board attention judgment failure consumption conflict: "
                   ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Already_same -> Ok (None, current)
        | Keeper_board_attention_laws.CD_Refused_other ->
          (match current.status with
          | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
              Error
                ("Board attention judgment failure consumption conflict: "
                 ^ candidate.candidate_id)
          | Pending _ | Judged _
          | Consumed { resolution = Judged_and_delivered _; _ } ->
              Error
                ("Board attention candidate whose judgment did not fail cannot consume a failure: "
                 ^ candidate.candidate_id))
        | Keeper_board_attention_laws.CD_Error_kind ->
          (match current.status with
          | Pending _ | Judged _
          | Consumed { resolution = Judged_and_delivered _; _ } ->
              Error
                ("Board attention candidate whose judgment did not fail cannot consume a failure: "
                 ^ candidate.candidate_id)
          | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
              Error
                ("Board attention judgment failure consumption conflict: "
                 ^ candidate.candidate_id))))
;;

let delivery_failure ~kind detail =
  { kind; detail; failed_at = Time_compat.now () }
;;

let board_attention_stimulus ~urgency ~admission candidate =
  { Keeper_event_queue.post_id = candidate.signal.post_id
  ; urgency
  ; arrived_at = candidate.recorded_at
  ; payload =
      Keeper_event_queue.Board_attention
        { candidate_id = candidate.candidate_id
        ; signal =
            Board_signal.board_stimulus_of_signal_with_audience
              ~signal:candidate.signal
              ~audience:candidate.audience
        ; admission
        }
  }
;;

(* The laws' timing for an unaddressed Board event from the system (RFC D2).
   Today it is [Carry]: the fact waits in the queue for a turn another cause
   opens, and nothing wakes the owner for it. *)
let failure_wake_policy =
  Keeper_stimulus_wake_policy.stimulus_wake_policy_of
    ~input_kind:Keeper_stimulus_wake_policy.Board_attention_ambient
    ~sender_kind:Keeper_stimulus_wake_policy.System_sender
;;

let observe_wakeup ~site candidate = function
  | Keeper_registry.Signaled ->
    Log.Keeper.info
      "Board attention owner lane signaled keeper=%s candidate=%s site=%s"
      candidate.keeper_name
      candidate.candidate_id
      site
  | Keeper_registry.Deferred_unregistered ->
    Log.Keeper.info
      "Board attention candidate durable; owner lane unregistered keeper=%s \
       candidate=%s site=%s"
      candidate.keeper_name
      candidate.candidate_id
      site
  | Keeper_registry.Deferred_not_running phase ->
    Log.Keeper.info
      "Board attention candidate durable; owner lane not running keeper=%s \
       candidate=%s phase=%s site=%s"
      candidate.keeper_name
      candidate.candidate_id
      (Keeper_state_machine.phase_to_string phase)
      site
  | Keeper_registry.Deferred_lifecycle denial ->
    Log.Keeper.info
      "Board attention candidate durable; owner lane lifecycle-deferred \
       keeper=%s candidate=%s reason=%s site=%s"
      candidate.keeper_name
      candidate.candidate_id
      (Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
      site
;;

let request_owner_wake ~site ~base_path candidate =
  let outcome =
    Keeper_registry.wakeup_running
      ~intent:Keeper_registry.Reactive_signal
      ~base_path
      candidate.keeper_name
  in
  observe_wakeup ~site candidate outcome;
  outcome
;;

type comment_parent_visibility_filter =
  | Keep_discoverable_comment
  | Skip_non_discoverable_comment

let filter_comment_parent_visibility = function
  | Board.Public | Board.Internal -> Keep_discoverable_comment
  | Board.Unlisted | Board.Direct -> Skip_non_discoverable_comment
;;

let candidate_parent_visibility_filter (candidate : candidate) =
    (match Eio_guard.execution_context () with
     | Eio_guard.Non_eio -> Error "Board parent requires an Eio fiber"
     | Eio_guard.Eio_fiber ->
       match Board_dispatch.read_post_for_evidence_unchecked ~post_id:candidate.signal.post_id with
       | Ok post ->
         (match post.visibility, candidate.signal.kind with
          | Board.Direct, _ -> Ok Skip_non_discoverable_comment
          | (Board.Public | Board.Internal | Board.Unlisted), Board_dispatch.Board_comment_added _ ->
            Ok (filter_comment_parent_visibility post.visibility)
          | (Board.Public | Board.Internal | Board.Unlisted),
            (Board_dispatch.Board_post_created | Board_post_updated _ | Board_reaction_changed _ | Board_vote_cast _) ->
            Ok Keep_discoverable_comment)
       | Error (Board.Read_post_not_found _ | Board.Read_invalid_id _
               | Board.Read_comment_not_found _) ->
         Ok Skip_non_discoverable_comment
       | Error (Board.Read_source_unavailable error) ->
         Error (Board.show_board_error error))
;;

type judgment_delivery_outcome =
  | Delivered of candidate
  | Delivery_held of delivery_failure
  | Candidate_absent
  | Candidate_unreadable of { rejected_rows : int }
  | Judgment_conflict of { recorded : judgment; offered : judgment }

let consume_judged ~base_path candidate (judged : judged_state) =
  let module Snapshot = Keeper_board_attention_laws.Snapshot in
  let consume ~wake delivery =
    let* current = mark_consumed ~base_path candidate judged.judgment delivery in
    match current.status with
    | Consumed _ ->
      if wake then
        ignore (request_owner_wake ~site:"durable_delivery" ~base_path current
                : Keeper_registry.wakeup_outcome);
      Ok (Delivered current)
    | Pending _ | Judged _ | Judgment_failed _ ->
      Error ("Board attention delivery did not reach Consumed: " ^ candidate.candidate_id) in
  let failed scope detail =
    let failure = delivery_failure ~kind:Durable_delivery_unavailable detail in
    let* current = record_delivery_failure ~base_path candidate failure in
    let recorded = match current.status with
      | Judged { last_delivery_failure = Some saved; _ } -> same_delivery_failure saved failure
      | Judged { last_delivery_failure = None; _ } | Pending _ | Consumed _ | Judgment_failed _ -> false in
    match Snapshot.failed scope (candidate_kind_of_status current.status) recorded with
    | Finished -> Ok (Delivered current)
    | Hold -> Ok (Delivery_held failure)
    | Stop -> Error detail in
  match
    judged.judgment.verdict.decision,
    candidate_parent_visibility_filter candidate
  with
  | Keeper_board_attention_judgment.Not_relevant, _
  | Keeper_board_attention_judgment.Relevant, Ok Skip_non_discoverable_comment ->
    consume ~wake:false Not_relevant
  | Keeper_board_attention_judgment.Relevant, Error detail ->
    Error ("Board parent unavailable: " ^ detail)
  | Keeper_board_attention_judgment.Relevant, Ok Keep_discoverable_comment ->
    let stimulus =
      board_attention_stimulus
        ~urgency:Keeper_event_queue.Normal
        ~admission:Keeper_event_queue.Judged_relevant
        candidate
    in
    (match
       Keeper_registry_event_queue.enqueue_if_missing_durable_result
         ~base_path
         ~event_id:candidate.candidate_id
         candidate.keeper_name
         stimulus
     with
     | Keeper_registry_event_queue.Already_retired -> consume ~wake:false Enqueued_to_keeper_lane
     | Keeper_registry_event_queue.Enqueued
     | Keeper_registry_event_queue.Already_present -> consume ~wake:true Enqueued_to_keeper_lane
     | Keeper_registry_event_queue.Receipt_unavailable detail
     | Keeper_registry_event_queue.Identity_conflict detail -> failed LocalReceipt detail
     | Keeper_registry_event_queue.Storage_error detail -> failed SharedQueue detail)
;;

type failure_consumption =
  | Failure_consumed of
      { candidate : candidate
      ; wake : Keeper_stimulus_wake_policy.stimulus_wake_policy option
      }
  | Failure_delivery_failed of delivery_failure
  | Failure_parent_unreadable of string

(* The judged path's twin (RFC R4). A Keeper-written event's failure is not
   forwarded (D1): that is a fact the candidate already holds, so it is
   decided before the parent post is read. A parent no Keeper may discover
   ends the delivery without an event. Otherwise the failure goes to the
   owner's queue under the candidate id, and only then is it consumed. A
   queue that refuses it leaves the failure in place with its evidence, for
   the next drain. *)
let consume_failed ~base_path candidate (failed : failed_state) =
  let consumed ?wake delivery =
    let* candidate =
      mark_failure_consumed ~base_path candidate failed.failure delivery
    in
    Ok (Failure_consumed { candidate; wake })
  in
  match candidate.author with
  | Keeper_author -> consumed Keeper_authored_not_forwarded
  | Human_author ->
    (match candidate_parent_visibility_filter candidate with
     | Error detail -> Ok (Failure_parent_unreadable detail)
     | Ok Skip_non_discoverable_comment -> consumed Parent_not_discoverable
     | Ok Keep_discoverable_comment ->
       let stimulus =
         board_attention_stimulus
           ~urgency:
             (Keeper_stimulus_wake_policy.urgency_of_stimulus_wake_policy
                failure_wake_policy)
           ~admission:Keeper_event_queue.Judgment_failed
           candidate
       in
       (match
          Keeper_registry_event_queue.enqueue_if_missing_durable_result
            ~base_path
            ~event_id:candidate.candidate_id
            candidate.keeper_name
            stimulus
        with
        | Keeper_registry_event_queue.Already_retired ->
          consumed Failure_enqueued_to_keeper_lane
        | Keeper_registry_event_queue.Enqueued
        | Keeper_registry_event_queue.Already_present ->
          consumed ~wake:failure_wake_policy Failure_enqueued_to_keeper_lane
        | Keeper_registry_event_queue.Receipt_unavailable detail
        | Keeper_registry_event_queue.Identity_conflict detail
        | Keeper_registry_event_queue.Storage_error detail ->
          let failure = delivery_failure ~kind:Durable_delivery_unavailable detail in
          let* current = record_delivery_failure ~base_path candidate failure in
          match current.status with
          | Consumed _ -> Ok (Failure_consumed { candidate = current; wake = None })
          | Pending _ | Judged _ | Judgment_failed _ -> Ok (Failure_delivery_failed failure)))
;;

let author_of_signal ~base_path (signal : Board_dispatch.board_signal) =
  let* persisted =
    Keeper_meta_store.persisted_keeper_names_in_base_path_read_only_result ~base_path
  in
  Ok
    (Board_signal.author_of_name
       ~registered:(Keeper_registry.all ~base_path ())
       ~persisted
       signal.author)
;;

let record_and_wake ~base_path candidate =
  let request_worker persisted =
    let* wake =
      Keeper_board_attention_worker_wake.request
        ~base_path
        ~keeper_name:persisted.keeper_name
    in
    Ok (Judgment_worker_requested wake)
  in
  match record ~base_path candidate with
  | Record_error detail -> Error detail
  | Recorded persisted ->
    let* wake = request_worker persisted in
    Ok { candidate = persisted; persistence = Candidate_recorded; wake }
  | Duplicate persisted ->
    let* wake =
      match persisted.status with
      | Pending _ | Judged _ -> request_worker persisted
      | Judgment_failed _ | Consumed _ -> Ok Wake_not_required
    in
    Ok
      { candidate = persisted
      ; persistence = Candidate_already_present
      ; wake
      }
;;

let judgment_conflict_detail ~candidate_id =
  "Board attention candidate judgment conflicts with worker result: " ^ candidate_id
;;

let candidate_unreadable_detail ~candidate_id ~rejected_rows =
  Printf.sprintf
    "Board attention candidate is not among the readable rows of a ledger holding %d unreadable row(s): %s"
    rejected_rows
    candidate_id
;;

let deliver_recorded_judgment ~base_path ~candidate_id judged_candidate =
  match judged_candidate.status with
  | Consumed _ -> Ok (Delivered judged_candidate)
  | Pending _ ->
    Error ("Board attention candidate remained Pending after judgment commit: " ^ candidate_id)
  | Judged judged -> consume_judged ~base_path judged_candidate judged
  | Judgment_failed _ -> Error (judgment_failed_detail candidate_id)
;;

let apply_judgment_and_deliver ~base_path ~keeper_name ~candidate_id ~judgment =
  let* found = lookup ~base_path ~keeper_name ~candidate_id in
  match found with
  | Not_in_ledger -> Ok Candidate_absent
  | Behind_rejected_rows { rejected_rows } -> Ok (Candidate_unreadable { rejected_rows })
  | In_ledger candidate ->
    let* record =
      match candidate.status with
      | Pending _ -> record_judgment ~base_path candidate judgment
      | Judged judged ->
        Ok
          (compare_with_recorded
             candidate
             ~recorded:judged.judgment
             ~offered:judgment)
      | Consumed { resolution = Judged_and_delivered { judgment = recorded; _ }; _ } ->
        Ok (compare_with_recorded candidate ~recorded ~offered:judgment)
      | Judgment_failed _ | Consumed { resolution = Failed_and_delivered _; _ } ->
        Error (judgment_failed_detail candidate_id)
    in
    (match record with
     | Judgment_refused { recorded } ->
       Ok (Judgment_conflict { recorded; offered = judgment })
     | Judgment_on_record judged_candidate ->
       deliver_recorded_judgment ~base_path ~candidate_id judged_candidate)
;;
