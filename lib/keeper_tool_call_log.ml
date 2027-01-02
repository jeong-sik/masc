(** Keeper_tool_call_log — Full I/O logging for keeper tool calls.

    Persists complete tool call records (input arguments + output text)
    to [.masc/tool_calls/YYYY-MM/DD.jsonl] via {!Dated_jsonl}.

    Unlike {!Tool_metrics_persist} (aggregated counts), this module stores
    the actual I/O for debugging and dashboard inspection.

    Output is truncated to {!Keeper_tool_call_row.max_output_len} bytes to prevent disk
    explosion from large tool results (e.g. full file reads).

    @since 2.249.0 — Keeper observability *)

type turn_ctx_cell = Keeper_tool_call_log_context.cell

let create_turn_ctx_cell = Keeper_tool_call_log_context.create_cell
let set_turn_context = Keeper_tool_call_log_context.set_turn_context
let get_turn_context = Keeper_tool_call_log_context.get_turn_context

let runtime_observability_contract_json_for_call =
  Keeper_tool_call_log_context.runtime_observability_contract_json_for_call
;;

let action_radius_json_for_call =
  Keeper_tool_call_log_context.action_radius_json_for_call
;;

let execution_evidence_metadata = Keeper_tool_outcome_metadata.execution_evidence_metadata
let execution_evidence_of_metadata = Keeper_tool_outcome_metadata.execution_evidence_of_metadata

type written = { canonical_masc_root : string; keeper_name : string }

let write_subscribers : (written -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe_written callback = Subscriber_list.add write_subscribers callback

let notify_written written =
  Subscriber_list.notify write_subscribers ~keeper_name:written.keeper_name
    ~name:"tool call log writes" (fun callback -> callback written)
;;

type store_state =
  { store : (Dated_jsonl.t * string * string) option
  ; configured : (string * string) option
  }

let store_state = Atomic.make { store = None; configured = None }

type append_entry =
  { store : Dated_jsonl.t
  ; base_path : string
  ; canonical_masc_root : string
  ; keeper_name : string
  ; tool_name : string
  ; trace_id : string option
  ; execution_id : string option
  ; row_ts : float
  ; row : Dated_jsonl.row
  }

let append_queue_capacity = 4096
let append_flush_interval_s = 0.5
let append_queue_mu = Stdlib.Mutex.create ()
let append_queue : append_entry Stdlib.Queue.t = Stdlib.Queue.create ()
let async_append_active = Atomic.make false
let append_queue_dropped = Atomic.make 0

let with_append_queue_lock f =
  Stdlib.Mutex.lock append_queue_mu;
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock append_queue_mu) f

let queued_count_for_testing () =
  with_append_queue_lock (fun () -> Stdlib.Queue.length append_queue)


let iso_date_of_unix ts = Jsonl_writer.day_key ~ts

(* A trailing-window tally and its exact file identities. Ordinary appends
   extend it; replacement, rotation or retention invalidates the cursor and
   rebuilds the answer. A moving window prunes timestamps before extension. *)
type file_change_cache_entry =
  { fcc_since_ts : float
        (** The window floor this entry was folded against. *)
  ; fcc_oldest_row_ts : float option
        (** The oldest row the tally counted, or [None] if it counted none.
            While this is still inside the window, nothing the entry holds has
            aged out and nothing needs dropping. *)
  ; fcc_cursor : Dated_jsonl.append_cursor
  ; fcc_tally : Keeper_tool_call_file_change.tally
  }

let file_change_cache : (string * float, file_change_cache_entry) Hashtbl.t =
  Hashtbl.create 16
;;

(* Guards [file_change_cache] and makes the incremental fold a single flight, so
   two callers do not read the same appended bytes twice. The fold holds it
   across calls that may suspend the calling fiber. The
   fibers of one domain share one thread, and a [Stdlib.Mutex] raises
   [Sys_error "Mutex.lock: Resource deadlock avoided"] when the thread that
   holds it locks it again, so the next caller of the domain raised instead of
   waiting. [Cross_context_mutex] makes a fiber wait cooperatively, and system
   threads and other domains still wait on the underlying mutex. A cancelled
   fold leaves the cache as it was, because its entry is written after the
   fold returns. *)
let file_change_cache_lock = Cross_context_mutex.create ()

(* Whether a carried entry still answers for a window whose floor is now
   [since_ts] over the day range starting [since].

   Pure, and separate from the read, because it is the part that was wrong:
   the first version compared calendar days, so a one-hour window's entry
   stayed "valid" from 09:00 until midnight (#33563 review). A test cannot
   move the clock, so it exercises this instead.

   Three conditions. The floor only moves forward, or this is not the window
   the entry was folded for. Nothing the entry counted may have fallen behind
   the floor, since a folded tally cannot drop a row -- an unreadable row
   carries no timestamp. And the day range must still start where the entry
   read from, or files it never opened are inside the window. *)
let carried_entry_answers ~entry_since_ts ~entry_oldest_row_ts ~since_ts ~since =
  entry_since_ts <= since_ts
  && (match entry_oldest_row_ts with
      | None -> true
      | Some oldest -> oldest >= since_ts)
  && String.equal (iso_date_of_unix entry_since_ts) since
;;

(* Drop every carried tally. Tests that write rows and read them back in one
   process need the next read to start from an empty window. *)
let reset_file_change_cache () =
  Cross_context_mutex.with_lock file_change_cache_lock (fun () ->
    Hashtbl.reset file_change_cache)
;;

(* [masc_root] is [<base>/.masc]. *)
let location masc_root =
  Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Tool_calls)
;;

let init ~base_path () =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let canonical_masc_root = Fs_compat.realpath_lenient masc_root in
  let location = location masc_root in
  let dir = Dated_jsonl.Store.dir location in
  Atomic.set store_state { store = None; configured = Some (masc_root, dir) };
  (* A carried tally names rows in the store being replaced. *)
  reset_file_change_cache ();
  try
    let store = Dated_jsonl.open_store location in
    Atomic.set store_state
      { store = Some (store, canonical_masc_root, base_path); configured = Some (masc_root, dir) }
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Atomic_util.update store_state (fun state -> { state with store = None });
    Log.Misc.warn "keeper_tool_call_log: init failed: %s" (Printexc.to_string exn);
    (try
       Telemetry_coverage_gap.record
         ~masc_root
         ~source:"tool_call_io"
         ~producer:"keeper_tool_call_log.init"
         ~durable_store:dir
         ~dashboard_surface:"/graphql"
         ~stale_reason:"tool_call_io_init_failed"
         ~exn
         ()
     with
     | Eio.Cancel.Cancelled _ as cancel -> raise cancel
     | gap_exn ->
       Log.Misc.warn
         "keeper_tool_call_log: init coverage gap append failed: %s"
         (Printexc.to_string gap_exn))
;;

let reset_for_testing () =
  Atomic.set store_state { store = None; configured = None };
  reset_file_change_cache ();
  Atomic.set async_append_active false;
  Atomic.set append_queue_dropped 0;
  with_append_queue_lock (fun () -> Stdlib.Queue.clear append_queue);
  Keeper_tool_invocation.For_testing.reset ()
;;

let store () = Option.map (fun (store, _, _) -> store) (Atomic.get store_state).store

let store_dir () = Option.map Dated_jsonl.base_dir (store ())

let current_log_path () =
  let state = Atomic.get store_state in
  match state.store, state.configured with
  | Some _, Some (masc_root, _) ->
    (* Same layout this file already reads through Jsonl_writer.day_key below;
       it was spelled out again here (#27143). *)
    Some (Dated_jsonl.Store.dated_path_now (location masc_root)).Dated_jsonl.Store.path
  | Some _, None | None, (Some _ | None) -> None
;;

let configured_masc_root () =
  Option.map fst (Atomic.get store_state).configured

exception Commit_required_but_store_unavailable

let record_append_coverage_gap ~store ~keeper_name ~tool_name ~row_ts ?execution_id ?trace_id exn =
  let durable_store = Dated_jsonl.base_dir store in
  let masc_root = Filename.dirname durable_store in
  try
    Telemetry_coverage_gap.record
      ~masc_root
      ~source:"tool_call_io"
      ~producer:"keeper_hooks_agent_core|mcp_server_eio_call_tool"
      ~durable_store
      ~dashboard_surface:"/graphql"
      ~stale_reason:"tool_call_io_append_failed"
      ~row_ts ?execution_id ~keeper_name
      ?trace_id
      ~error:(Printf.sprintf "%s/%s: %s" keeper_name tool_name (Printexc.to_string exn))
      ~exn
      ()
  with
  | Eio.Cancel.Cancelled _ as cancel -> raise cancel
  | gap_exn ->
    Log.Misc.warn
      "keeper_tool_call_log: coverage gap append failed for %s/%s: %s"
      keeper_name
      tool_name
      (Printexc.to_string gap_exn)
;;

let record_unavailable_coverage_gap ~keeper_name ~tool_name ?trace_id () =
  match (Atomic.get store_state).configured with
  | None -> ()
  | Some (masc_root, durable_store) ->
    (try
       Telemetry_coverage_gap.record
         ~masc_root
         ~source:"tool_call_io"
         ~producer:"keeper_hooks_agent_core|mcp_server_eio_call_tool"
         ~durable_store
         ~dashboard_surface:"/graphql"
         ~stale_reason:"tool_call_io_store_unavailable"
         ~keeper_name
         ?trace_id
         ~error:
           (Printf.sprintf "%s/%s: tool call store unavailable" keeper_name tool_name)
         ()
     with
     | Eio.Cancel.Cancelled _ as cancel -> raise cancel
     | gap_exn ->
       Log.Misc.warn
         "keeper_tool_call_log: unavailable coverage gap append failed for %s/%s: %s"
         keeper_name
         tool_name
         (Printexc.to_string gap_exn))
;;

(* [committed] turns true once the row is in the ledger file. A failure after
   that point (retention pruning, the revision advance) leaves the row durable,
   so a caller that retries must read it and not append the row again. *)
(* Only the current segment changes on ordinary appends. Bound that mutable
   prefix so the index's content proof does not grow with a busy day's ledger.
   Completed segments remain authoritative and use the same dated readers;
   this byte boundary rotates storage without dropping or refusing records. *)
let max_current_segment_bytes = 16 * 1024 * 1024

exception Rotation_sequence_exhausted of int

let append_to_store_result ~committed (entry : append_entry) =
  Fun.protect ~finally:(fun () ->
    Dashboard_observation_commit.written ~base_path:entry.base_path ~scope:`Workspace `Telemetry)
    (fun () ->
  try
    let outcome = Dated_jsonl.append_rotating_row
      ~on_committed:(fun () ->
        committed := true;
        notify_written { canonical_masc_root = entry.canonical_masc_root;
                         keeper_name = entry.keeper_name })
      entry.store ~max_current_file_bytes:max_current_segment_bytes entry.row in
    (match outcome with
     | Dated_jsonl.Appended_to_current | Dated_jsonl.Appended_after_rotation _ -> ()
     | Dated_jsonl.Skipped_by_append_guard -> raise Dated_jsonl.Append_guard_skipped
     | Dated_jsonl.Skipped_rotation_exhausted { sequence_limit } ->
       raise (Rotation_sequence_exhausted sequence_limit));
    Ok ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    let trace_id = entry.trace_id in
    Keeper_fd_pressure.note_exception ~site:"keeper_tool_call_log.append" exn;
    Keeper_disk_pressure.note_exception ~site:"keeper_tool_call_log.append" exn;
    Log.Misc.warn
      "keeper_tool_call_log: append failed for %s/%s: %s"
      entry.keeper_name
      entry.tool_name
      (Printexc.to_string exn);
    record_append_coverage_gap
      ~store:entry.store
      ~keeper_name:entry.keeper_name
      ~tool_name:entry.tool_name
      ~row_ts:entry.row_ts ?execution_id:entry.execution_id ?trace_id
      exn;
    Error exn)
;;

let append_to_store entry =
  match append_to_store_result ~committed:(ref false) entry with
  | Ok () | Error _ -> ()
;;

let take_queued_append () =
  with_append_queue_lock (fun () ->
    if Stdlib.Queue.is_empty append_queue
    then None
    else Some (Stdlib.Queue.take append_queue))
;;

(* The entry leaves the queue before it is written, so a write that raises used
   to end there with the row already gone. [append_to_store_result] re-raises
   [Eio.Cancel.Cancelled] on purpose, to separate it from the failures it
   counts, and the flush daemon's [Cancelled -> ()] arm then swallowed it: one
   row lost per cancellation, with no counter and no log line (masc#30619).

   Putting the entry back at the front preserves order: the counter and the
   log line are not the whole response to a failed write.

   The requeue does not take the capacity check [enqueue_append] takes, and
   that is deliberate: refusing here would drop the entry this function
   exists to keep. It costs an overshoot. The entry was just taken, so the
   length returns to where it was unless a producer landed in between, and
   then the queue sits one over [append_queue_capacity] per interleaving —
   uncounted, because only [enqueue_append] reports a drop. Repeated write
   failures widen it. The bound is a memory guard rather than a contract, so
   overshooting it beats losing the row; what would be wrong is reading this
   requeue as accounted for.

   [with_append_queue_lock] holds a [Stdlib.Mutex], so the requeue completes
   even when the surrounding Eio context is already cancelled. *)
let requeue_append_front entry =
  with_append_queue_lock (fun () ->
    let rest = Stdlib.Queue.create () in
    Stdlib.Queue.transfer append_queue rest;
    Stdlib.Queue.add entry append_queue;
    Stdlib.Queue.transfer rest append_queue)
;;

type flush_completion =
  | All_committed
  | All_committed_with_post_commit_failures of exn * exn list

let drain_queued_appends_unlocked () =
  let count = ref 0 in
  let post_commit_failures = ref [] in
  let rec loop () =
    match take_queued_append () with
    | None ->
      let completion = match List.rev !post_commit_failures with
        | [] -> All_committed
        | first :: rest -> All_committed_with_post_commit_failures (first, rest) in
      !count, completion
    | Some entry ->
      let committed = ref false in
      (match append_to_store_result ~committed entry with
       | Ok () -> ()
       | Error exn ->
         if !committed then post_commit_failures := exn :: !post_commit_failures
         else (requeue_append_front entry; raise exn)
       | exception exn ->
         let backtrace = Printexc.get_raw_backtrace () in
         if not !committed then requeue_append_front entry;
         Printexc.raise_with_backtrace exn backtrace);
      incr count;
      loop ()
  in
  loop ()
;;

(* The foreground flush waits for a background drain's in-flight append,
   not merely for the queue to look empty. Reuse the shared fiber/thread lock. *)
let append_drain_mutex = Cross_context_mutex.create ()
let drain_receipt () =
  Cross_context_mutex.with_lock append_drain_mutex drain_queued_appends_unlocked

let flush_committed () = snd (drain_receipt ())

let drain_queued_appends () =
  let count, completion = drain_receipt () in
  match completion with
  | All_committed -> count
  | All_committed_with_post_commit_failures (exn, _) -> raise exn

let flush_now () = ignore (drain_queued_appends () : int)

let enqueue_append (entry : append_entry) =
  let dropped =
    with_append_queue_lock (fun () ->
      if Stdlib.Queue.length append_queue >= append_queue_capacity
      then true
      else (
        Stdlib.Queue.add entry append_queue;
        false))
  in
  if dropped
  then (
    Otel_metric_store.inc_counter Otel_metric_store.metric_keeper_tool_call_log_queue_dropped ();
    let dropped_count = Atomic.fetch_and_add append_queue_dropped 1 + 1 in
    if dropped_count = 1 || dropped_count mod 1024 = 0
    then
      Log.Misc.warn
        "keeper_tool_call_log: dropped %d record(s) because async append queue is full"
        dropped_count)
;;

let append_or_enqueue entry =
  if Atomic.get async_append_active then enqueue_append entry else append_to_store entry
;;

let shutdown_hook_registered = Atomic.make false

let start_flush_fiber ~sw ~clock =
  if Atomic.compare_and_set async_append_active false true then begin
    Eio.Switch.on_release sw (fun () ->
      Atomic.set async_append_active false;
      Eio.Cancel.protect (fun () ->
        try ignore (drain_queued_appends () : int)
        with exn ->
          Log.Misc.warn
            "keeper_tool_call_log: switch release flush failed: %s"
            (Printexc.to_string exn)));
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Log.Misc.info
        "keeper_tool_call_log: async flush fiber started (interval=%.1fs, capacity=%d)"
        append_flush_interval_s
        append_queue_capacity;
      let rec loop () =
        match Eio.Time.sleep clock append_flush_interval_s with
        | exception Eio.Cancel.Cancelled _ -> `Stop_daemon
        | () ->
          (match drain_queued_appends () with
           | _ -> loop ()
           | exception Eio.Cancel.Cancelled _ -> `Stop_daemon
           | exception exn ->
             Log.Misc.warn
               "keeper_tool_call_log: async flush iteration failed: %s"
               (Printexc.to_string exn);
             loop ())
      in
      loop ())
  end;
  (* Cancellation during ordinary running no longer loses a row: the drain
     requeues before it re-raises, and the daemon comes back for it. This
     hook is the one place that still can. A cancel here re-raises, and the
     requeued entry is left in a queue that lives only in this process, which
     is on its way out. Closing that needs a durable queue, not another
     handler arm. *)
  if Atomic.compare_and_set shutdown_hook_registered false true then
    Shutdown.register ~name:"keeper_tool_call_log_flush" ~priority:24 (fun () ->
      try
        let n = drain_queued_appends () in
        if n > 0
        then Log.Misc.info "keeper_tool_call_log: shutdown flush wrote %d records" n
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
        Log.Misc.warn
          "keeper_tool_call_log: shutdown flush failed: %s"
          (Printexc.to_string exn))
;;

(* The pool builds the row and the caller appends it. A caller cancelled
   between the two still gets its row written: when the caller's fiber built
   the row itself, no cancellation could arrive there. *)
let to_the_end write =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect write
  | Eio_guard.Non_eio -> write ()
;;

let log_row ?on_committed (call : Keeper_tool_call_row.call) =
  let must_commit =
    Option.is_some on_committed || Keeper_tool_call_row.names_what_must_last call
  in
  match (Atomic.get store_state).store with
  | None ->
    record_unavailable_coverage_gap ~keeper_name:call.keeper_name
      ~tool_name:call.tool_name
      ?trace_id:call.trace_id
      ();
    if must_commit then raise Commit_required_but_store_unavailable
  | Some (store, canonical_masc_root, base_path) ->
    let ts = Time_compat.now () in
    let committed =
      to_the_end (fun () ->
        (* The row is written out on the pool as well, so the append has only
           the file left to touch. Output can hold bytes that are not UTF-8,
           from a cut or from a program, and a reader would skip the whole row
           for them, so they are repaired here. *)
        let row =
          Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            Keeper_tool_call_row.to_json ~ts call
            |> Inference_utils.sanitize_json_utf8
            |> Dated_jsonl.row)
        in
        let entry =
          { store
          ; base_path
          ; canonical_masc_root
          ; keeper_name = call.keeper_name
          ; tool_name = call.tool_name
          ; trace_id = call.trace_id
          ; row_ts = ts
          ; execution_id = Option.map Ids.Execution_id.to_string call.execution_id
          ; row
          }
        in
        if must_commit
        then Some (append_to_store_result ~committed:(ref false) entry)
        else (
          append_or_enqueue entry;
          None))
    in
    (* Whoever is told of the commit may wait for a reader, and a stopped turn
       does not wait with it. *)
    (match committed with
     | None -> ()
     | Some (Ok ()) -> Option.iter (fun notify -> notify ()) on_committed
     | Some (Error exn) -> raise exn)
;;

let log_call
      ~keeper_name
      ~tool_name
      ~input
      ~output_text
      ~duration_ms
      ~wire_outcome
      ?(record_kind = Keeper_tool_call_row.Tool_call)
      ?(model = "")
      ?agent_name
      ?turn_kind
      ?lane
      ?tool_choice
      ?thinking_enabled
      ?prompt_fingerprint
      ?execution_id
      ?tool_observation
      ?physical_execution_id
      ?tool_use_id
      ?planned_index
      ?(batch=Agent_core.Tool_contract.Batch_unknown)
      ?batch_index
      ?batch_size
      ?execution_mode
      ?typed_result
      ?disposition
      ?file_change_evidence
      ?file_target
      ?board_action_evidence
      ?execution_evidence
      ?(artifact_refs = [])
      ?mcp_view
      ?(mcp_images = [])
      ?(made_attachments = [])
      ?trace_id
      ?session_id
      ?turn
      ?keeper_turn_id
      ?task_id
      ?sandbox_profile
      ?endpoint
      ?sandbox_root
      ?sandbox_roots
      ?network_mode
      ?runtime_profile
      ?(answer_source_ids = [])
      ?result_bytes
      ?input_fingerprint
      ?output_fingerprint
      ?on_committed
      ()
  =
  log_row
    ?on_committed
    { keeper_name
    ; tool_name
    ; input
    ; output_text
    ; duration_ms
    ; wire_outcome
    ; record_kind
    ; model
    ; agent_name
    ; turn_kind
    ; lane
    ; tool_choice
    ; thinking_enabled
    ; prompt_fingerprint
    ; execution_id
    ; tool_observation
    ; physical_execution_id
    ; tool_use_id
    ; planned_index
    ; batch
    ; batch_index
    ; batch_size
    ; execution_mode
    ; typed_result
    ; disposition
    ; file_change_evidence
    ; file_target
    ; board_action_evidence
    ; execution_evidence
    ; artifact_refs
    ; mcp_view
    ; mcp_images
    ; made_attachments
    ; trace_id
    ; session_id
    ; turn
    ; keeper_turn_id
    ; task_id
    ; sandbox_profile
    ; endpoint
    ; sandbox_root
    ; sandbox_roots
    ; network_mode
    ; runtime_profile
    ; answer_source_ids
    ; result_bytes
    ; input_fingerprint
    ; output_fingerprint
    }
;;

let keeper_matches name json =
  match Safe_ops.json_string_opt "keeper" json with
  | Some k -> String.equal k name
  | None -> false
;;

(* Why the index cannot be fallen back from, and why its failure is the
   caller's to see, is written above [read_recent]. Both readers share the
   one path. *)
type index_error = Index_unavailable of string

let index_rows ?keeper_name ~n () : (Yojson.Safe.t list, index_error) result =
  if n <= 0
  then Ok []
  else (
    match store () with
    | None -> Ok []
    | Some store ->
      Result.map_error
        (fun detail -> Index_unavailable detail)
        (Keeper_tool_call_index.recent_rows ~store ?keeper_name ~n ()))
;;

let read_addressed ~base_path ~codebase ~keeper_names ~limit ~offset =
  try
    let store = Dated_jsonl.open_store
        (location (Common.masc_dir_from_base_path ~base_path)) in
    Keeper_tool_call_index.addressed_rows ~store ~codebase ~keeper_names ~limit ~offset
    |> Result.map_error (fun detail -> Index_unavailable detail)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error (Index_unavailable detail)
  | Unix.Unix_error (error, operation, _) ->
    Error (Index_unavailable (operation ^ ": " ^ Unix.error_message error))

(* The read index answers a keeper's latest rows exactly. It
   advances itself to the ledger's current end before the query, and it holds
   only where each row lives plus the fields these reads filter on. The ledger
   stays the authority: the rows returned here are read back out of it.

   An index failure is an error, not a reason to scan and not an empty
   answer: a caller could not tell an empty answer from a keeper that made no
   calls (audit F397). The failure travels to the caller as
   [Index_unavailable] and every reader states it. An unconfigured store is a
   different fact and stays [Ok []]: there is no ledger to be unable to read. *)
let read_recent ?keeper_name ?(n = 100) () = index_rows ?keeper_name ~n ()

let read_recent_turn_rows ~keeper_name ~max_turns ~range ~holds =
  match store () with
  | None -> Ok []
  | Some store ->
    Keeper_tool_call_index.recent_turn_rows ~store ~keeper_name ~max_turns ~range ~holds
    |> Result.map_error (fun detail -> Index_unavailable detail)
;;

let fold_spans ~start ~wants ~f =
  match store () with
  | None ->
    let (_ : Keeper_tool_call_index.span list), init = start ~ledger_from:None in
    Ok init
  | Some store ->
    Keeper_tool_call_index.fold_spans ~store ~start ~wants ~f
    |> Result.map_error (fun detail -> Index_unavailable detail)

let empty_file_activity : Keeper_tool_call_index.file_activity =
  { calls_in_window = 0
  ; changes = []
  ; incomplete_over_budget = 0
  ; incomplete_malformed = 0
  ; unattributed_over_budget = 0
  ; unattributed_malformed = 0
  }
;;

let empty_repository_activity : Keeper_tool_call_index.repository_activity =
  { changes = []
  ; incomplete = 0
  ; unattributed = 0
  }
;;

let read_file_activity ~codebase ~repo_id ~file_path ~(window_hours : float) () =
  if not (Float.is_finite window_hours) || window_hours <= 0.0
  then Ok empty_file_activity
  else (
    let state = Atomic.get store_state in
    match state.store, state.configured with
    | None, None -> Ok empty_file_activity
    | None, Some (_, dir) ->
      Error (Index_unavailable ("keeper tool-call log store failed to open: " ^ dir))
    | Some (store, _, _), (Some _ | None) ->
      let now = Time_compat.now () in
      let from = now -. (window_hours *. Masc_time_constants.hour) in
      Keeper_tool_call_index.file_activity
        ~store ~codebase ~repo_id ~file_path ~from ~until:Float.max_float
      |> Result.map_error (fun detail -> Index_unavailable detail))
;;

let read_repository_activity ~repo_id ~codebase ~(window_hours : float) () =
  if not (Float.is_finite window_hours) || window_hours <= 0.0
  then Ok empty_repository_activity
  else (
    let state = Atomic.get store_state in
    match state.store, state.configured with
    | None, None -> Ok empty_repository_activity
    | None, Some (_, dir) ->
      Error (Index_unavailable ("keeper tool-call log store failed to open: " ^ dir))
    | Some (store, _, _), (Some _ | None) ->
      let now = Time_compat.now () in
      let from = now -. (window_hours *. Masc_time_constants.hour) in
      Keeper_tool_call_index.repository_activity
        ~store ~repo_id ~codebase ~from ~until:Float.max_float
      |> Result.map_error (fun detail -> Index_unavailable detail))
;;


let ts_of_entry (json : Yojson.Safe.t) : float option =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "ts" fields with
     | Some (`Float f) -> Some f
     | Some (`Int i) -> Some (Float.of_int i)
     | _ -> None)
  | _ -> None
;;

exception File_change_read_failed of Dated_jsonl.read_error

let file_change_tally ?keeper_name ~(window_hours : float) () =
  if window_hours <= 0.0
  then Keeper_tool_call_file_change.empty_tally
  else (
    match store () with
    | None -> Keeper_tool_call_file_change.empty_tally
    | Some store ->
      let now = Time_compat.now () in
      let since_ts = now -. (window_hours *. Masc_time_constants.hour) in
      let since = iso_date_of_unix since_ts in
      let until = iso_date_of_unix now in
      let key = Option.value keeper_name ~default:"", window_hours in
      Cross_context_mutex.with_lock file_change_cache_lock (fun () ->
        let carried =
          match Hashtbl.find_opt file_change_cache key with
          | Some entry when entry.fcc_since_ts <= since_ts ->
            let tally =
              match entry.fcc_oldest_row_ts with
              | Some oldest when oldest >= since_ts -> entry.fcc_tally
              | _ -> Keeper_tool_call_file_change.prune_before ~since_ts entry.fcc_tally
            in
            Some (entry.fcc_cursor, tally)
          | Some _ | None -> None
        in
        let cursor, tally =
          match carried with
          | Some (cursor, pruned_tally) -> Some cursor, pruned_tally
          | None -> None, Keeper_tool_call_file_change.empty_tally
        in
        let fold tally json =
          let in_window = match ts_of_entry json with
            | Some ts -> ts >= since_ts
            | None -> false in
          let keeper_ok = match keeper_name with
            | None -> true
            | Some name -> keeper_matches name json in
          if in_window && keeper_ok
          then Keeper_tool_call_file_change.fold_row tally json
          else tally
        in
        let rec read ~cursor ~init =
          match Dated_jsonl.fold_range_appended_result store ~since ~until
              ~cursor ~init ~f:fold with
          | Ok (Dated_jsonl.Appended (tally, cursor)) -> tally, cursor
          | Ok Dated_jsonl.Cursor_invalidated ->
            (* Rotation moved the old current rows into a completed segment.
               Discard the carried tally before reading those rows again. *)
            read ~cursor:None ~init:Keeper_tool_call_file_change.empty_tally
          | Error error ->
            Hashtbl.remove file_change_cache key;
            raise (File_change_read_failed error)
        in
        let tally, cursor = read ~cursor ~init:tally in
        let oldest = Keeper_tool_call_file_change.oldest_row_ts tally in
        Hashtbl.replace
          file_change_cache
          key
          { fcc_since_ts = since_ts
          ; fcc_oldest_row_ts = oldest
          ; fcc_cursor = cursor
          ; fcc_tally = tally
          };
        Keeper_tool_call_file_change.seal_tally tally))
;;

let read_window_result ?keeper_name ~(window_hours : float) () :
    (Yojson.Safe.t list, index_error) result =
  if not (Float.is_finite window_hours) || window_hours <= 0.0
  then Ok []
  else (
    match store () with
    | None -> Error (Index_unavailable "keeper tool-call log store is not initialized")
    | Some store ->
      let now = Time_compat.now () in
      let since_ts = now -. (window_hours *. Masc_time_constants.hour) in
      let since_date = iso_date_of_unix since_ts in
      let until_date = iso_date_of_unix now in
      let keeper_matches name json =
        match Safe_ops.json_string_opt "keeper" json with
        | Some k -> String.equal k name
        | None -> false
      in
      let acc = ref [] in
      match
        Dated_jsonl.iter_committed_range_entries_result
          store
          ~since:since_date
          ~until:until_date
          (fun entry ->
             match entry with
             | Dated_jsonl.Malformed_json _ -> ()
             | Dated_jsonl.Parsed json ->
               let in_window =
                 match ts_of_entry json with
                 | Some ts -> ts >= since_ts
                 | None -> false
               in
               let matches_keeper =
                 match keeper_name with
                 | None -> true
                 | Some name -> keeper_matches name json
               in
               if in_window && matches_keeper then acc := json :: !acc)
      with
      | Ok () -> Ok (List.rev !acc)
      | Error detail ->
        Error (Index_unavailable (Dated_jsonl.read_error_to_string detail)))
;;

let read_window ?keeper_name ~(window_hours : float) () : Yojson.Safe.t list =
  match read_window_result ?keeper_name ~window_hours () with
  | Ok rows -> rows
  | Error (Index_unavailable _) -> []
;;

(* A Keeper's newest call is looked for among this many of the ledger's
   newest rows. The window of those rows is the ledger store's kept fact: in
   the server no file is read for it once the store holds it, and each
   logged call moves it. *)
let newest_call_window_rows = 16

let newest_call_window =
  Dated_jsonl.last_rows ~name:"tool_call_window" ~count:newest_call_window_rows
;;

let read_latest ?keeper_name () : Yojson.Safe.t option =
  let keeper_matches name json =
    match Safe_ops.json_string_opt "keeper" json with
    | Some k -> String.equal k name
    | None -> false
  in
  match store () with
  | None -> None
  | Some store ->
    (* The window's rows, newest first; [None] is a row that is not JSON. *)
    let newest_first =
      match Dated_jsonl.read_fact store newest_call_window with
      | Fact_cell.Held rows | Fact_cell.Read_and_kept rows | Fact_cell.Read_not_kept rows ->
        List.rev rows
      | Fact_cell.Read_failed _ ->
        (* The strict read refuses this store. This function has always read
           such a store leniently, and its answer for one stays what it was. *)
        Dated_jsonl.read_recent_lines store newest_call_window_rows
        |> List.rev_map (fun line ->
          match Yojson.Safe.from_string line with
          | json -> Some json
          | exception Yojson.Json_error _ -> None)
    in
    (match keeper_name with
     | None ->
       (* Only the ledger's last row is looked at. *)
       (match newest_first with
        | Some json :: _ -> Some json
        | None :: _ | [] -> None)
     | Some name ->
       List.find_map
         (function
           | Some json when keeper_matches name json -> Some json
           | Some _ | None -> None)
         newest_first)
;;
