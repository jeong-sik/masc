open Keeper_approval_queue_rules_types

type read_stage =
  | Read_recent
  | List_recent_resolved

type read_error =
  { stage : read_stage
  ; detail : string
  }

let read_stage_to_string = function
  | Read_recent -> "read_recent"
  | List_recent_resolved -> "list_recent_resolved"
;;

let read_error_to_string error =
  Printf.sprintf "%s: %s" (read_stage_to_string error.stage) error.detail
;;

let record_failure ~keeper_name ~site ?(id = "-") ?(event_type = "-") exn =
  Keeper_fd_pressure.note_exception ~site:("approval_audit." ^ site) exn;
  Otel_metric_store_core.inc_counter
    Keeper_metrics.(to_string ApprovalQueueFailures)
    ~labels:[ "keeper", keeper_name; "site", site ]
    ();
  Log.Keeper.warn
    "approval_audit: %s failed keeper=%s id=%s event=%s err=%s"
    site
    keeper_name
    id
    event_type
    (Printexc.to_string exn)
;;

(** Dated JSONL audit trail for approval events.
    Stored at [<base_path>/.masc/audit-approvals/YYYY-MM/DD.jsonl].
    Dashboard and workspace-scoped keeper runs pass [base_path] explicitly so approval
    history stays with the workspace that made the decision. *)
let audit_stores_mu = Stdlib.Mutex.create ()

let audit_io_mutex = Cross_context_mutex.create ()
let audit_stores : (string, Dated_jsonl.t) Hashtbl.t = Hashtbl.create 4

type audit_stat_stamp =
  { ass_dev : int
  ; ass_ino : int
  ; ass_size : int
  ; ass_mtime : float
  ; ass_ctime : float
  ; ass_perm : int
  ; ass_uid : int
  ; ass_gid : int
  }

let equal_audit_stat_stamp a b =
  a.ass_dev = b.ass_dev
  && a.ass_ino = b.ass_ino
  && a.ass_size = b.ass_size
  && Float.equal a.ass_mtime b.ass_mtime
  && Float.equal a.ass_ctime b.ass_ctime
  && a.ass_perm = b.ass_perm
  && a.ass_uid = b.ass_uid
  && a.ass_gid = b.ass_gid
;;

let audit_stamp_is_settled ~now st =
  now -. st.ass_mtime > 0.05 && now -. st.ass_ctime > 0.05
;;

let audit_lstat_kind ~now expected path =
  match Unix.lstat path with
  | st when st.Unix.st_kind = expected ->
    let stamp =
      { ass_dev = st.Unix.st_dev
      ; ass_ino = st.Unix.st_ino
      ; ass_size = st.Unix.st_size
      ; ass_mtime = st.Unix.st_mtime
      ; ass_ctime = st.Unix.st_ctime
      ; ass_perm = st.Unix.st_perm
      ; ass_uid = st.Unix.st_uid
      ; ass_gid = st.Unix.st_gid
      }
    in
    if audit_stamp_is_settled ~now stamp then Some stamp else None
  | _st -> None
  | exception Unix.Unix_error _ -> None
;;

type audit_dir_stamp =
  { ads_root : audit_stat_stamp
  ; ads_months : (string * audit_stat_stamp) list
  ; ads_files : (string * audit_stat_stamp) list
  }

let equal_audit_dir_stamp a b =
  equal_audit_stat_stamp a.ads_root b.ads_root
  && List.equal
       (fun (p1, s1) (p2, s2) -> String.equal p1 p2 && equal_audit_stat_stamp s1 s2)
       a.ads_months
       b.ads_months
  && List.equal
       (fun (p1, s1) (p2, s2) -> String.equal p1 p2 && equal_audit_stat_stamp s1 s2)
       a.ads_files
       b.ads_files
;;

let audit_tail_cache_max_months = 256
let audit_tail_cache_max_files = 512

let readdir_sorted_opt dir =
  try Some (Sys.readdir dir |> Array.to_list |> List.sort String.compare) with
  | Sys_error _ | Unix.Unix_error _ -> None
;;

let capture_audit_dir_stamp ~now ~base_dir =
  if String.length base_dir = 0 || Filename.is_relative base_dir
  then None
  else (
    match audit_lstat_kind ~now Unix.S_DIR base_dir, readdir_sorted_opt base_dir with
    | Some ads_root, Some month_names
      when List.length month_names <= audit_tail_cache_max_months ->
      let rec walk_months acc_months acc_files file_count = function
        | [] ->
          Some
            { ads_root
            ; ads_months = List.rev acc_months
            ; ads_files = List.rev acc_files
            }
        | month_name :: rest ->
          let month_path = Filename.concat base_dir month_name in
          (match
             audit_lstat_kind ~now Unix.S_DIR month_path, readdir_sorted_opt month_path
           with
           | Some month_stamp, Some file_names ->
             let rec walk_files acc_f count = function
               | [] -> Some (acc_f, count)
               | file_name :: more ->
                 if count >= audit_tail_cache_max_files
                 then None
                 else (
                   let file_path = Filename.concat month_path file_name in
                   match audit_lstat_kind ~now Unix.S_REG file_path with
                   | None -> None
                   | Some file_stamp ->
                     walk_files ((file_path, file_stamp) :: acc_f) (count + 1) more)
             in
             (match walk_files acc_files file_count file_names with
              | None -> None
              | Some (acc_files, file_count) ->
                walk_months ((month_path, month_stamp) :: acc_months) acc_files file_count rest)
           | (Some _ | None), (Some _ | None) -> None)
      in
      walk_months [] [] 0 month_names
    | (Some _ | None), (Some _ | None) -> None)
;;

let audit_dir_stamp_matches ~now ~base_dir (stamp : audit_dir_stamp) =
  match audit_lstat_kind ~now Unix.S_DIR base_dir with
  | Some cur_root when equal_audit_stat_stamp cur_root stamp.ads_root ->
    List.for_all
      (fun (month_path, expected) ->
         match audit_lstat_kind ~now Unix.S_DIR month_path with
         | Some actual -> equal_audit_stat_stamp expected actual
         | None -> false)
      stamp.ads_months
    && List.for_all
         (fun (file_path, expected) ->
            match audit_lstat_kind ~now Unix.S_REG file_path with
            | Some actual -> equal_audit_stat_stamp expected actual
            | None -> false)
         stamp.ads_files
  | Some _ | None -> false
;;

type cached_resolved_tail =
  { crt_stamp : audit_dir_stamp
  ; crt_scanned_count : int
  ; crt_oldest_ts : float option
  ; crt_resolved_rows : (float * Yojson.Safe.t) list
  }

let resolved_tail_cache_max_entries = 16
let resolved_tail_cache_mu = Stdlib.Mutex.create ()
let resolved_tail_cache_forget_gen = Atomic.make 0

let resolved_tail_cache : (string, cached_resolved_tail) Hashtbl.t =
  Hashtbl.create 8
;;

let resolved_tail_cache_key ~base_dir ~scan_rows =
  base_dir ^ "\000" ^ string_of_int scan_rows
;;

let forget_resolved_tail_cache ~base_dir =
  let prefix = base_dir ^ "\000" in
  Stdlib.Mutex.protect resolved_tail_cache_mu (fun () ->
    Atomic.incr resolved_tail_cache_forget_gen;
    Hashtbl.filter_map_inplace
      (fun k v -> if String.starts_with ~prefix k then None else Some v)
      resolved_tail_cache)
;;

let clear_resolved_tail_cache () =
  Stdlib.Mutex.protect resolved_tail_cache_mu (fun () ->
    Atomic.incr resolved_tail_cache_forget_gen;
    Hashtbl.clear resolved_tail_cache)
;;

let recent_resolved_history_limit = 20
(* Resolved-history bounds. The wall-clock window is what an operator reasons
   about ("the last day"); the row cap is what keeps one dashboard read from
   parsing the whole audit store. The two are independent because the store
   interleaves [resolved] rows with far more numerous [summary_updated] and
   [pending] rows, so a row cap alone silently returns fewer decisions as
   non-resolved traffic grows. Both bounds are reported to the caller. *)
let recent_resolved_max_limit = 200
let recent_resolved_default_window_minutes = 1440
let recent_resolved_min_window_minutes = 5
let recent_resolved_max_window_minutes = 10_080
let resolved_history_scan_min_rows = 2_000
let resolved_history_scan_max_rows = 20_000
let resolved_history_scan_multiplier = 64

let resolved_history_scan_rows limit =
  max
    resolved_history_scan_min_rows
    (min
       resolved_history_scan_max_rows
       (max limit 1 * resolved_history_scan_multiplier))
;;

(* A page of resolved decisions plus the evidence needed to tell "this is
   everything in the window" from "this is the newest slice of more". Callers
   that render only [resolved_rows] would repeat the silent truncation this
   record exists to remove. *)
type resolved_history =
  { resolved_rows : Yojson.Safe.t list (* newest first, at most [resolved_limit] *)
  ; resolved_matched : int (* resolved decisions inside the window that were scanned *)
  ; resolved_limit : int
  ; resolved_window_minutes : int
  ; resolved_scan_exhausted : bool
      (* the row cap stopped the scan before it reached the window start *)
  }

let parsed_rows ~stage entries =
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | Dated_jsonl.Parsed row :: rest -> collect (row :: acc) rest
    | Dated_jsonl.Malformed_json { path; line_number; detail } :: _ ->
      Error
        ({ stage; detail = Audit_recent_index.malformed_row_detail ~path ~line_number ~detail }
          : read_error)
  in
  collect [] entries
;;

(* The vocabulary of the [event] field in the approval audit log. Every writer
   of that log goes through [event_to_string], so this list is the whole
   of it.

   It is a variant rather than a set of string constants because the log has a
   reader in another module — the runtime trust timeline renders each record for
   the operator — and the two drifted. The timeline carried arms for five
   spellings ("expired", "approval_timeout", "cancelled",
   "auto_approved_rule_match", "auto_approved_always") that no writer emits, and
   had no arm for ten that it does, so a successful gate pass and a degraded
   rule store both reached the dashboard as an unlabelled warning. *)
type event =
  | Pending
  | Resolved
  | Summary_updated
  | Rule_created
  | Rule_renewed
  | Rule_deleted
  | Grant_consumed
  | Grant_closed_unused
  | Gate_allowed
  | Gate_exact_rule_expired
  | Gate_exact_rule_store_degraded
  | Gate_grant_unavailable
  | Auto_judge_operator_retry_started
  | Auto_judge_block_observation_superseded
  | Auto_judge_restart_worker_recovered
  | Auto_judge_restart_judgment_recovered

let event_to_string = function
  | Pending -> "pending"
  | Resolved -> "resolved"
  | Summary_updated -> "summary_updated"
  | Rule_created -> "rule_created"
  | Rule_renewed -> "rule_renewed"
  | Rule_deleted -> "rule_deleted"
  | Grant_consumed -> "grant_consumed"
  | Grant_closed_unused -> "grant_closed_unused"
  | Gate_allowed -> "gate_allowed"
  | Gate_exact_rule_expired -> "gate_exact_rule_expired"
  | Gate_exact_rule_store_degraded -> "gate_exact_rule_store_degraded"
  | Gate_grant_unavailable -> "gate_grant_unavailable"
  | Auto_judge_operator_retry_started -> "auto_judge_operator_retry_started"
  | Auto_judge_block_observation_superseded ->
    "auto_judge_block_observation_superseded"
  | Auto_judge_restart_worker_recovered -> "auto_judge_restart_worker_recovered"
  | Auto_judge_restart_judgment_recovered ->
    "auto_judge_restart_judgment_recovered"
;;

(* Records already on disk were written by earlier builds, so the parse is
   partial by necessity. Readers get [None] and must say what they do with a
   spelling this build does not know. *)
let event_of_string = function
  | "pending" -> Some Pending
  | "resolved" -> Some Resolved
  | "summary_updated" -> Some Summary_updated
  | "rule_created" -> Some Rule_created
  | "rule_renewed" -> Some Rule_renewed
  | "rule_deleted" -> Some Rule_deleted
  | "grant_consumed" -> Some Grant_consumed
  | "grant_closed_unused" -> Some Grant_closed_unused
  | "gate_allowed" -> Some Gate_allowed
  | "gate_exact_rule_expired" -> Some Gate_exact_rule_expired
  | "gate_exact_rule_store_degraded" -> Some Gate_exact_rule_store_degraded
  | "gate_grant_unavailable" -> Some Gate_grant_unavailable
  | "auto_judge_operator_retry_started" -> Some Auto_judge_operator_retry_started
  | "auto_judge_block_observation_superseded" ->
    Some Auto_judge_block_observation_superseded
  | "auto_judge_restart_worker_recovered" ->
    Some Auto_judge_restart_worker_recovered
  | "auto_judge_restart_judgment_recovered" ->
    Some Auto_judge_restart_judgment_recovered
  | _ -> None
;;

type write_stage =
  | Store_create
  | Presence_read
  | Append
  | Append_cleanup

type write_failure =
  { stage : write_stage
  ; detail : string
  }

type receipt =
  { event_type : event
  ; write_result : (unit, write_failure) result
  ; cleanup_failure : write_failure option
  }

let write_stage_to_string = function
  | Store_create -> "store_create"
  | Presence_read -> "presence_read"
  | Append -> "append"
  | Append_cleanup -> "append_cleanup"
;;

let receipt_to_yojson receipt =
  let fields =
    [ "event", `String (event_to_string receipt.event_type) ]
  in
  let fields =
    match receipt.cleanup_failure with
    | None -> fields
    | Some failure ->
      ( "cleanup_failure"
      , `Assoc
          [ "stage", `String (write_stage_to_string failure.stage)
          ; "detail", `String failure.detail
          ] )
      :: fields
  in
  match receipt.write_result with
  | Ok () -> `Assoc (("recorded", `Bool true) :: fields)
  | Error failure ->
    `Assoc
      ([ "recorded", `Bool false
       ; "stage", `String (write_stage_to_string failure.stage)
       ; "detail", `String failure.detail
       ]
       @ fields)
;;

let sanitized_write_failure_detail = function
  | Unix.Unix_error (error, operation, _) ->
    let operation =
      operation
      |> Safe_ops.sanitize_text_utf8
      |> String_util.utf8_safe ~max_bytes:80 ~suffix:"..."
      |> String_util.to_string
    in
    Printf.sprintf "%s failed: %s" operation (Unix.error_message error)
  | Sys_error _ -> "approval audit filesystem operation failed"
  | Eio.Io _ -> "approval audit I/O failed"
  | _ -> "approval audit write failed"
;;

(* The [decision_kind] axis of a resolved approval record. The queue derives it
   from the decision itself, so a reader that wants to know whether an approval
   was rejected parses this back instead of scanning the rendered decision text
   for the word. *)
type decision_kind =
  | Decision_approve
  | Decision_reject

let decision_kind_to_string = function
  | Decision_approve -> "approve"
  | Decision_reject -> "reject"
;;

let decision_kind_of_string value =
  match String.trim value with
  | "approve" -> Some Decision_approve
  | "reject" -> Some Decision_reject
  | _ -> None
;;

let non_empty_reason reason =
  let reason = String.trim reason in
  if String.equal reason "" then None else Some reason
;;

let approval_decision_kind_and_reason = function
  | Decision.Approve -> Decision_approve, None
  | Decision.Reject reason -> Decision_reject, non_empty_reason reason
;;

let audit_location ~base_path =
  Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Audit_approvals)
;;

let audit_today_path ~base_path =
  (* The layout belongs to [Jsonl_writer]; a copy here can pick a different
     calendar than the one readers filter with (#27143). *)
  let location = audit_location ~base_path in
  let dated = Dated_jsonl.Store.dated_path_now location in
  Fs_compat.mkdir_p
    (Filename.concat (Dated_jsonl.Store.dir location) dated.Dated_jsonl.Store.month_dir);
  dated.Dated_jsonl.Store.path
;;

let store_create_probe = Atomic.make (fun ~base_path:_ -> ())

type append_outcome =
  | Append_recorded
  | Append_recorded_with_settlement_failure of write_failure

let append_jsonl_durable path json =
  let suffix = Yojson.Safe.to_string json ^ "\n" in
  match Fs_compat.append_private_jsonl_durable_locked_result path suffix with
  | Private_file_succeeded () -> Append_recorded
  | Private_file_succeeded_with_cleanup_failure
      { value = (); cleanup_failure } ->
    Append_recorded_with_settlement_failure
      { stage = Append_cleanup
      ; detail = sanitized_write_failure_detail cleanup_failure.exception_
      }
  | Private_file_failed error ->
    raise (Sys_error (Fs_compat.private_jsonl_append_error_to_string error))
  | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    raise
      (Sys_error
         (Printf.sprintf
            "%s; descriptor settlement failed: %s"
            (Fs_compat.private_jsonl_append_error_to_string error)
            (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)))
;;

type written = {
  canonical_masc_root : string;
  keeper_name : string;
  event_type : event;
}

type write_observer = { callback : written -> unit }
let write_observers : write_observer list Atomic.t = Atomic.make []
let write_notification_failures = Atomic.make 0
let failed_write_notifications () = Atomic.get write_notification_failures

let rec update_write_observers f =
  let before = Atomic.get write_observers in
  if not (Atomic.compare_and_set write_observers before (f before)) then
    update_write_observers f
;;

let subscribe_written callback =
  let observer = {callback} in
  update_write_observers (fun before -> observer :: before);
  fun () -> update_write_observers (List.filter (fun current -> current != observer))
;;

let notify_written written =
  (* cancel-guard-ok: this delivery follows the authoritative audit append.
     A listener cannot replace its typed receipt, including with cancellation;
     the writer's next suspension still observes its own cancellation. *)
  List.iter (fun observer ->
    match observer.callback written with
    | () -> ()
    | exception _ -> ignore (Atomic.fetch_and_add write_notification_failures 1))
    (Atomic.get write_observers)
;;

let append_jsonl = Atomic.make append_jsonl_durable

let get_audit_store_with_root ~base_path () =
  let report_failure exn =
    Keeper_fd_pressure.note_exception ~site:"approval_audit.store_create" exn;
    Otel_metric_store_core.inc_counter
      Keeper_metrics.(to_string ApprovalQueueFailures)
      ~labels:
        [ "keeper", "aggregate"
        ; "site", Keeper_approval_queue_failure_site.(to_label Audit_store_create)
        ]
      ();
    Log.Keeper.warn
      "approval_queue: audit store creation failed: %s"
      (Printexc.to_string exn);
    Error (sanitized_write_failure_detail exn)
  in
  try
    let canonical_masc_root = Fs_compat.realpath_lenient
        (Filename.dirname (Dated_jsonl.Store.dir (audit_location ~base_path))) in
    match
      Stdlib.Mutex.protect audit_stores_mu (fun () ->
        try
          (Atomic.get store_create_probe) ~base_path;
          Ok
            (match Hashtbl.find_opt audit_stores base_path with
               | Some store -> store
               | None ->
               let store = Dated_jsonl.open_store (audit_location ~base_path) in
               Hashtbl.replace audit_stores base_path store;
               store)
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error exn)
    with
    | Ok store -> Ok (store, canonical_masc_root)
    | Error exn -> report_failure exn
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> report_failure exn
;;

let get_audit_store ~base_path () =
  Result.map fst (get_audit_store_with_root ~base_path ())
;;

let row_json
      ~timestamp
      ~event_type
      ~id
      ~keeper_name
      ~tool_name
      ~turn_id
      ~task_id
      ~goal_id
      ~rule_match
      ~source_approval_id
      ~actor
      ~decision_source
      ~authorization_source
      ~decision
      ~summary_status
      ~exact_attempt
      ~summary_attempt_disposition
      ~extra_fields
  =
  let decision, decision_kind, decision_reason =
    match decision with
    | None -> "", None, None
    | Some decision ->
      let kind, reason = approval_decision_kind_and_reason decision in
      approval_decision_to_string decision, Some kind, reason
  in
  `Assoc
    ([ "ts", `Float timestamp
     ; "event", `String (event_to_string event_type)
     ; "id", `String id
     ; "keeper", `String keeper_name
     ; "tool", `String tool_name
     ; "decision", `String decision
     ; "turn_id", Json_util.int_opt_to_json turn_id
     ; "task_id", Json_util.string_opt_to_json task_id
     ; "goal_id", Json_util.string_opt_to_json goal_id
     ; "actor", Json_util.string_opt_to_json actor
     ; ( "decision_source"
       , match decision_source with
         | Some source -> `String (decision_source_to_string source)
         | None -> `Null )
       (* Which standing authority allowed this. Without it every blanket
          allow is indistinguishable from an operator approving one exact
          request: both land as decision_source=always_allowed. *)
     ; ( "authorization_source"
       , match authorization_source with
         | Some source -> `String (authorization_source_to_string source)
         | None -> `Null )
     ; ( "rule_match"
       , match rule_match with
         | Some matched -> rule_match_to_yojson matched
         | None -> `Null )
     ; "source_approval_id", Json_util.string_opt_to_json source_approval_id
     ; ( "decision_kind"
       , match decision_kind with
         | Some kind -> `String (decision_kind_to_string kind)
         | None -> `Null )
     ; "decision_reason", Json_util.string_opt_to_json decision_reason
     ; ( "summary_status"
       , match summary_status with
         | Some status -> summary_status_to_yojson status
         | None -> `Null )
     ; ( "exact_attempt"
       , match exact_attempt with
         | Some attempt -> exact_attempt_state_to_yojson attempt
         | None -> `Null )
     ; ( "summary_attempt_disposition"
       , match summary_attempt_disposition with
         | Some disposition ->
           summary_attempt_disposition_to_yojson disposition
         | None -> `Null )
     ]
     @ extra_fields)
;;

(* The day file a [Resolved] row belongs to is the one its own [ts] names, so
   a retry that holds only the decision time can find the file an earlier
   attempt wrote to (#38541). *)
let audit_day_path ~base_path ~ts =
  let location = audit_location ~base_path in
  let dated = Dated_jsonl.Store.dated_path location ~ts in
  Fs_compat.mkdir_p
    (Filename.concat (Dated_jsonl.Store.dir location) dated.Dated_jsonl.Store.month_dir);
  dated.Dated_jsonl.Store.path
;;

(* Whether [path] already holds a [Resolved] row for [id]. A line that is not
   a JSON object is not a row: the torn tail a failed append leaves behind did
   not record anything, so it neither proves nor hides the decision. *)
let resolved_row_in_file ~path ~id =
  let resolved = event_to_string Resolved in
  let row_is_resolution line =
    match Yojson.Safe.from_string line with
    | exception Yojson.Json_error _ -> false
    | `Assoc fields ->
      (match List.assoc_opt "event" fields, List.assoc_opt "id" fields with
       | Some (`String event), Some (`String row_id) ->
         String.equal event resolved && String.equal row_id id
       | (None | Some _), (None | Some _) -> false)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  if not (Sys.file_exists path)
  then Ok false
  else
    try
      Ok
        (In_channel.with_open_bin path (fun channel ->
           let rec scan () =
             match In_channel.input_line channel with
             | None -> false
             | Some line -> row_is_resolution line || scan ()
           in
           scan ()))
    with
    | Sys_error _ as exn -> Error (sanitized_write_failure_detail exn)
;;

let receipt_of_append ~canonical_masc_root ~keeper_name ~id ~event_type append_result =
  (match append_result with
   | Ok (Append_recorded | Append_recorded_with_settlement_failure _) ->
     notify_written { canonical_masc_root; keeper_name; event_type }
   | Error _ -> ());
  match append_result with
  | Ok Append_recorded ->
    { event_type; write_result = Ok (); cleanup_failure = None }
  | Ok (Append_recorded_with_settlement_failure failure) ->
    record_failure
      ~keeper_name
      ~site:Keeper_approval_queue_failure_site.(to_label Audit_append)
      ~id
      ~event_type:(event_to_string event_type)
      (Sys_error failure.detail);
    { event_type
    ; write_result = Ok ()
    ; cleanup_failure = Some failure
    }
  | Error exn ->
    record_failure
      ~keeper_name
      ~site:Keeper_approval_queue_failure_site.(to_label Audit_append)
      ~id
      ~event_type:(event_to_string event_type)
      exn;
    { event_type
    ; write_result =
        Error
          { stage = Append
          ; detail = sanitized_write_failure_detail exn
          }
    ; cleanup_failure = None
    }
;;

let under_audit_lock step =
  try Ok (Cross_context_mutex.with_durable_lock audit_io_mutex step) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error exn
;;

let store_create_failure ~event_type detail =
  { event_type
  ; write_result = Error { stage = Store_create; detail }
  ; cleanup_failure = None
  }
;;

let record
      ~base_path
      ~event_type
      ~id
      ~keeper_name
      ~tool_name
      ?turn_id
      ?task_id
      ?goal_id
      ?rule_match
      ?source_approval_id
      ?actor
      ?decision_source
      ?authorization_source
      ?decision
      ?summary_status
      ?exact_attempt
      ?summary_attempt_disposition
      ?timestamp
      ?(extra_fields = [])
      ()
  =
  let timestamp =
    match timestamp with
    | Some timestamp -> timestamp
    (* NDT-OK: the audit append boundary owns an omitted event timestamp. *)
    | None -> Unix.gettimeofday ()
  in
  let json =
    row_json ~timestamp ~event_type ~id ~keeper_name ~tool_name ~turn_id ~task_id
      ~goal_id ~rule_match ~source_approval_id ~actor ~decision_source
      ~authorization_source ~decision ~summary_status ~exact_attempt
      ~summary_attempt_disposition ~extra_fields
  in
  match get_audit_store_with_root ~base_path () with
  | Error detail -> store_create_failure ~event_type detail
  | Ok (store, canonical_masc_root) ->
    let base_dir = Dated_jsonl.base_dir store in
    under_audit_lock (fun () ->
      Fun.protect
        ~finally:(fun () -> forget_resolved_tail_cache ~base_dir)
        (fun () -> (Atomic.get append_jsonl) (audit_today_path ~base_path) json))
    |> receipt_of_append ~canonical_masc_root ~keeper_name ~id ~event_type
;;

type resolved_attempt =
  | First_resolved_append
  | Retry_unconfirmed_resolved_append

type resolved_receipt =
  | Resolved_append_attempted of receipt
  | Resolved_row_already_present

(* A row a retry found is on the ledger, the same fact a successful append
   reports, so it serializes as one. *)
let resolved_receipt_to_yojson = function
  | Resolved_append_attempted receipt -> receipt_to_yojson receipt
  | Resolved_row_already_present ->
    receipt_to_yojson { event_type = Resolved; write_result = Ok (); cleanup_failure = None }
;;

type resolved_step =
  | Resolved_step_appended of append_outcome
  | Resolved_step_present
  | Resolved_step_read_failed of string

let record_resolved
      ~base_path
      ~attempt
      ~resolved_at
      ~id
      ~keeper_name
      ~tool_name
      ?turn_id
      ?task_id
      ?goal_id
      ?actor
      ~decision_source
      ~decision
      ~summary_status
      ~exact_attempt
      ~extra_fields
      ()
  =
  let event_type = Resolved in
  let json =
    row_json ~timestamp:resolved_at ~event_type ~id ~keeper_name ~tool_name ~turn_id
      ~task_id ~goal_id ~rule_match:None ~source_approval_id:None ~actor
      ~decision_source:(Some decision_source) ~authorization_source:None
      ~decision:(Some decision) ~summary_status:(Some summary_status)
      ~exact_attempt:(Some exact_attempt) ~summary_attempt_disposition:None
      ~extra_fields
  in
  match get_audit_store_with_root ~base_path () with
  | Error detail -> Resolved_append_attempted (store_create_failure ~event_type detail)
  | Ok (store, canonical_masc_root) ->
    let base_dir = Dated_jsonl.base_dir store in
    let append path =
      Fun.protect
        ~finally:(fun () -> forget_resolved_tail_cache ~base_dir)
        (fun () -> Resolved_step_appended ((Atomic.get append_jsonl) path json))
    in
    let step () =
      let path = audit_day_path ~base_path ~ts:resolved_at in
      match attempt with
      | First_resolved_append -> append path
      | Retry_unconfirmed_resolved_append ->
        (match resolved_row_in_file ~path ~id with
         | Error detail -> Resolved_step_read_failed detail
         | Ok true -> Resolved_step_present
         | Ok false -> append path)
    in
    let receipt_of = receipt_of_append ~canonical_masc_root ~keeper_name ~id ~event_type in
    (match under_audit_lock step with
     | Ok (Resolved_step_appended outcome) -> Resolved_append_attempted (receipt_of (Ok outcome))
     | Error exn -> Resolved_append_attempted (receipt_of (Error exn))
     | Ok Resolved_step_present -> Resolved_row_already_present
     | Ok (Resolved_step_read_failed detail) ->
       record_failure
         ~keeper_name
         ~site:Keeper_approval_queue_failure_site.(to_label Audit_append)
         ~id
         ~event_type:(event_to_string event_type)
         (Sys_error detail);
       Resolved_append_attempted
         { event_type
         ; write_result = Error { stage = Presence_read; detail }
         ; cleanup_failure = None
         })
;;

let record_rule ~base_path ~event_type ?actor (rule : approval_rule) =
  record
    ~base_path
    ~event_type
    ~id:rule.id
    ~keeper_name:rule.keeper_name
    ~tool_name:rule.tool_name
    ?source_approval_id:rule.source_approval_id
    ?actor
    ()
;;

let record_rule_created ~base_path (rule : approval_rule) =
  record_rule ~base_path ~event_type:Rule_created ?actor:rule.created_by rule
;;

let record_rule_renewed
      ~base_path
      ?renewed_by
      ~source_approval_id
      ~previous_expires_at
      (rule : approval_rule)
  =
  let expiry_json = function
    | Some expires_at -> `Float expires_at
    | None -> `Null
  in
  record
    ~base_path
    ~event_type:Rule_renewed
    ~id:rule.id
    ~keeper_name:rule.keeper_name
    ~tool_name:rule.tool_name
    ~source_approval_id
    ?actor:renewed_by
    ~extra_fields:
      [ "previous_expires_at", expiry_json previous_expires_at
      ; "expires_at", expiry_json rule.expires_at
      ]
    ()
;;

let record_rule_deleted ~base_path ~deleted_by (rule : approval_rule) =
  record_rule ~base_path ~event_type:Rule_deleted ~actor:deleted_by rule
;;

let read_recent_max_rows = Audit_recent_index.max_rows

(* One index per store, shared by every read. A read must see
   the store as it is at that read, so it can use an advance only if the
   advance began after the read arrived. Reads that arrive while an advance
   runs wait for the next one instead of each reading the changed files:
   the first of them runs it, the rest await its promise. The mutex guards
   only the slot; the advance runs outside it, and a waiting read suspends
   its fiber instead of blocking its domain on a lock.

   Waiting happens on the caller BEFORE submitting to the domain pool, so
   concurrent outside-pool readers (e.g. 16 [keepers_json] fibers) do not
   occupy CPU pool workers while awaiting another read's promise. Only the
   flight that actually runs [advance_recent_index] submits a pool job.
   To keep a one-worker pool deadlock-free when an outside read queues a job
   while a pool job already holds the worker and then reads, a caller already
   in worker context claims and runs any not-yet-started [running] or
   [queued] flight inline on its own worker. *)
type recent_flight_result =
  | Finished of (Audit_recent_index.t * Audit_recent_index.refusal option, string) result
  | Abandoned  (** Its runner was cancelled or raised. Its waiters arrive again. *)

type recent_flight =
  { promise : recent_flight_result Eio.Promise.t
  ; resolver : recent_flight_result Eio.Promise.u
  ; mutable started : bool
        (** True once a runner has claimed [advance_recent_index] for this
            flight, or the flight was abandoned before starting. Guarded by
            [recent_slots_mu]. *)
  }

type recent_slot =
  { mutable index : Audit_recent_index.t option  (** Written only by the running flight. *)
  ; mutable running : recent_flight option
  ; mutable queued : recent_flight option
        (** Created only while [running] runs, and begun only once it ends,
            so it begins after every read that awaits it arrived. *)
  }

let recent_slots : (string, recent_slot) Hashtbl.t = Hashtbl.create 4
let recent_slots_mu = Stdlib.Mutex.create ()

let make_flight () =
  let promise, resolver = Eio.Promise.create () in
  { promise; resolver; started = false }
;;

type recent_arrival =
  | Run of recent_flight
      (** Outside-pool Eio caller that installed [slot.running] unclaimed and
          submits it to the domain pool. *)
  | Run_claimed of recent_flight
      (** Caller running inline ([not in_eio || in_worker]) that atomically
          claimed [flight.started = true] under [recent_slots_mu]. *)
  | Await of recent_flight_result Eio.Promise.t
  | Await_or_takeover of recent_flight * recent_flight
      (** Worker that arrived while [running] was already started and [queued]
          was waiting. Awaits [running.promise], then claims [queued] inline
          if still unclaimed so a worker pool cannot deadlock waiting for its
          own workers to execute [queued]. *)
  | Run_after of recent_flight * recent_flight
  | Read_alone of Audit_recent_index.t option
      (** Outside Eio a read cannot await a promise; while a flight runs it
          advances its own copy and publishes nothing. *)

let advance_recent_index store = function
  | None -> Audit_recent_index.rebuild store
  | Some index ->
    (match Audit_recent_index.advance store index with
     | Error _ as error -> error
     | Ok (Audit_recent_index.Advanced (index, refused)) -> Ok (index, refused)
     | Ok Audit_recent_index.Rebuild_needed -> Audit_recent_index.rebuild store)
;;

(* Precondition: [flight.started] is already true and [slot.running == Some flight]. *)
let run_claimed_flight ?on_error store slot flight =
  let index = Stdlib.Mutex.protect recent_slots_mu (fun () -> slot.index) in
  match advance_recent_index store index with
  | result ->
    Stdlib.Mutex.protect recent_slots_mu (fun () ->
      (match result with
       | Ok (index, _) -> slot.index <- Some index
       | Error _ -> ());
      match slot.running with
      | Some running when running == flight -> slot.running <- None
      | Some _ | None -> ());
    Eio.Promise.resolve flight.resolver (Finished result);
    result
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Option.iter (fun record -> record exn backtrace) on_error;
    Stdlib.Mutex.protect recent_slots_mu (fun () ->
      match slot.running with
      | Some running when running == flight -> slot.running <- None
      | Some _ | None -> ());
    Eio.Promise.resolve flight.resolver Abandoned;
    Printexc.raise_with_backtrace exn backtrace
;;

let arrive_at_recent_slot ~base_path =
  let in_eio =
    match Fs_compat.execution_context () with
    | Fs_compat.Eio_fiber -> true
    | Fs_compat.Non_eio -> false
  in
  let in_worker = Executor_pool_ref.in_worker_context () in
  Stdlib.Mutex.protect recent_slots_mu (fun () ->
    let slot =
      match Hashtbl.find_opt recent_slots base_path with
      | Some slot -> slot
      | None ->
        let slot = { index = None; running = None; queued = None } in
        Hashtbl.replace recent_slots base_path slot;
        slot
    in
    let arrival =
      match slot.queued, slot.running with
      | None, None ->
        let flight = make_flight () in
        slot.running <- Some flight;
        if not in_eio || in_worker
        then (
          flight.started <- true;
          Run_claimed flight)
        else Run flight
      | (Some _, (Some _ | None) | None, Some _) when not in_eio ->
        Read_alone slot.index
      | (Some _ | None), Some running when in_worker && not running.started ->
        running.started <- true;
        Run_claimed running
      | Some queued, None when in_worker && not queued.started ->
        slot.queued <- None;
        slot.running <- Some queued;
        queued.started <- true;
        Run_claimed queued
      | Some queued, Some running when in_worker ->
        Await_or_takeover (running, queued)
      | Some queued, (Some _ | None) -> Await queued.promise
      | None, Some running ->
        let flight = make_flight () in
        slot.queued <- Some flight;
        Run_after (running, flight)
    in
    slot, arrival)
;;

let rec current_recent_index ~base_path store =
  let execute_flight slot flight =
    let own_failure = Atomic.make None in
    let abandon_if_unclaimed () =
      let should_abandon =
        Stdlib.Mutex.protect recent_slots_mu (fun () ->
          if flight.started
          then false
          else (
            flight.started <- true;
            (match slot.running with
             | Some running when running == flight -> slot.running <- None
             | Some _ | None -> ());
            true))
      in
      if should_abandon then Eio.Promise.resolve flight.resolver Abandoned
    in
    let already_started =
      Stdlib.Mutex.protect recent_slots_mu (fun () -> flight.started)
    in
    let outcome =
      if already_started
      then Eio.Promise.await flight.promise
      else (
        try
          (* Race pool submission against [flight.promise] so a worker takeover
             wakes this caller immediately and withdraws the queued pool job.
             If a second worker enters after takeover, it returns immediately
             without awaiting on the worker thread. *)
          Eio.Fiber.first
            (fun () ->
               Domain_pool_ref.submit_cpu_or_inline
                 ~name:"Keeper_approval.Audit.read_recent"
                 (fun () ->
                    let claimed =
                      Stdlib.Mutex.protect recent_slots_mu (fun () ->
                        if flight.started
                        then false
                        else (
                          flight.started <- true;
                          true))
                    in
                    if claimed
                    then (
                      try
                        ignore
                          (run_claimed_flight
                             ~on_error:(fun exn bt ->
                               Atomic.set own_failure (Some (exn, bt)))
                             store
                             slot
                             flight)
                      with
                      | Eio.Cancel.Cancelled _ as exn -> raise exn
                      | _ -> ()));
               Eio.Promise.await flight.promise)
            (fun () -> Eio.Promise.await flight.promise)
        with
        | exn ->
          let backtrace = Printexc.get_raw_backtrace () in
          abandon_if_unclaimed ();
          Printexc.raise_with_backtrace exn backtrace)
    in
    match outcome with
    | Finished result -> result
    | Abandoned ->
      (match Atomic.get own_failure with
       | Some (exn, bt) -> Printexc.raise_with_backtrace exn bt
       | None -> current_recent_index ~base_path store)
  in
  let slot, arrival = arrive_at_recent_slot ~base_path in
  match arrival with
  | Run flight -> execute_flight slot flight
  | Run_claimed flight -> run_claimed_flight store slot flight
  | Read_alone index -> advance_recent_index store index
  | Await queued ->
    (match Eio.Promise.await queued with
     | Finished result -> result
     | Abandoned -> current_recent_index ~base_path store)
  | Await_or_takeover (running, queued) ->
    (match Eio.Promise.await running.promise with
     | Finished _ | Abandoned ->
       let claimed =
         Stdlib.Mutex.protect recent_slots_mu (fun () ->
           match slot.queued, slot.running with
           | Some current, None when current == queued && not queued.started ->
             slot.queued <- None;
             slot.running <- Some queued;
             queued.started <- true;
             true
           | (Some _ | None), Some current when current == queued && not queued.started ->
             queued.started <- true;
             true
           | (Some _ | None), (Some _ | None) -> false)
       in
       if claimed
       then run_claimed_flight store slot queued
       else (
         match Eio.Promise.await queued.promise with
         | Finished result -> result
         | Abandoned -> current_recent_index ~base_path store))
  | Run_after (running, flight) ->
    (match Eio.Promise.await running.promise with
     | Finished _ | Abandoned ->
       let in_worker = Executor_pool_ref.in_worker_context () in
       let next =
         Stdlib.Mutex.protect recent_slots_mu (fun () ->
           match slot.queued, slot.running with
           | Some current, None when current == flight && not flight.started ->
             slot.queued <- None;
             slot.running <- Some flight;
             if in_worker
             then (
               flight.started <- true;
               `Run_claimed)
             else `Execute
           | (Some _ | None), (Some _ | None) -> `Await)
       in
       (match next with
        | `Run_claimed -> run_claimed_flight store slot flight
        | `Execute -> execute_flight slot flight
        | `Await ->
          (match Eio.Promise.await flight.promise with
           | Finished result -> result
           | Abandoned -> current_recent_index ~base_path store))
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       let should_abandon =
         Stdlib.Mutex.protect recent_slots_mu (fun () ->
           match slot.queued with
           | Some current when current == flight ->
             slot.queued <- None;
             flight.started <- true;
             true
           | Some _ | None -> false)
       in
       if should_abandon then Eio.Promise.resolve flight.resolver Abandoned;
       Printexc.raise_with_backtrace exn backtrace)
;;

let capture_recent_index ~base_path =
  Result.bind (get_audit_store ~base_path ()) (current_recent_index ~base_path)
;;

let select_recent captured ~keeper_name ~n =
  Result.bind captured (fun (index, refused) ->
    Audit_recent_index.select index ~refused ~keeper_name ~n)
  |> Result.map_error (fun detail -> ({ stage = Read_recent; detail } : read_error))
;;

let latest_rows_by_keeper ~base_path =
  let captured = capture_recent_index ~base_path in
  fun name -> select_recent captured ~keeper_name:(Some name) ~n:1
;;

let read_recent ~base_path ?keeper_name ?(n = 20) ()
  : (Yojson.Safe.t list, read_error) result
  =
  if n <= 0
  then Ok []
  else if n > read_recent_max_rows
  then
    Error { stage = Read_recent; detail =
      Printf.sprintf "n=%d is above the %d newest rows read_recent keeps" n
        read_recent_max_rows }
  else select_recent (capture_recent_index ~base_path) ~keeper_name ~n
;;

let resolved_history_event json =
  match Safe_ops.json_string_opt "event" json with
  | Some event -> String.equal event (event_to_string Resolved)
  | None -> false
;;

let resolved_audit_fields =
  [ "ts"
  ; "event"
  ; "id"
  ; "keeper"
  ; "tool"
  ; "decision"
  ; "turn_id"
  ; "task_id"
  ; "goal_id"
  ; "actor"
  ; "decision_source"
  ; "authorization_source"
  ; "rule_match"
  ; "source_approval_id"
  ; "decision_kind"
  ; "decision_reason"
  ; "summary_status"
  ; "exact_attempt"
  ; "summary_attempt_disposition"
  ; "origin"
  ; "continuation_channel"
  ; "held_tool"
  ]
;;

(* Only an outside-text review has a [held_tool]: its "tool" is the Gate
   operation that asked. *)
let held_tool_of_fields ~surface fields =
  match List.assoc_opt "held_tool" fields with
  | None -> Ok None
  | Some (`String tool) when not (String.equal (String.trim tool) "") -> Ok (Some tool)
  | Some
      (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
    Error (surface ^ ".held_tool must be a nonblank string")
;;

(* Rows written since the approval origin was persisted carry the admitted
   source and the reply route the request was made under. Older rows have
   neither, so both are optional; when present they must decode, because a
   history row that claims a route we cannot read is not evidence of one. *)
let validate_optional_provenance ~surface fields =
  let open Result.Syntax in
  let check key decode =
    match List.assoc_opt key fields with
    | None | Some `Null -> Ok ()
    | Some json ->
      decode json
      |> Result.map ignore
      |> Result.map_error (fun detail -> Printf.sprintf "%s.%s: %s" surface key detail)
  in
  let* () = check "origin" Keeper_approval_origin.of_yojson in
  check "continuation_channel" Keeper_continuation_channel.of_yojson
;;

let required_member ~surface key fields =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s.%s is required" surface key)
;;

let required_nonblank_string ~surface key fields =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some (`String _) -> Error (Printf.sprintf "%s.%s must be non-blank" surface key)
  | Some _ -> Error (Printf.sprintf "%s.%s must be a string" surface key)
  | None -> Error (Printf.sprintf "%s.%s is required" surface key)
;;

let required_nullable_string ~surface key fields =
  match List.assoc_opt key fields with
  | Some `Null -> Ok None
  | Some (`String value) when String.trim value <> "" -> Ok (Some value)
  | Some (`String _) -> Error (Printf.sprintf "%s.%s must be non-blank" surface key)
  | Some _ -> Error (Printf.sprintf "%s.%s must be a string or null" surface key)
  | None -> Error (Printf.sprintf "%s.%s is required" surface key)
;;

let nullable_string_json = function
  | Some value -> `String value
  | None -> `Null
;;

let required_nullable_nonnegative_int ~surface key fields =
  match List.assoc_opt key fields with
  | Some `Null -> Ok `Null
  | Some (`Int value) when value >= 0 -> Ok (`Int value)
  | Some _ ->
    Error (Printf.sprintf "%s.%s must be a non-negative integer or null" surface key)
  | None -> Error (Printf.sprintf "%s.%s is required" surface key)
;;

let required_finite_timestamp ~surface key fields =
  match List.assoc_opt key fields with
  | Some (`Float value) when Float.is_finite value && value >= 0.0 -> Ok value
  | Some (`Int value) when value >= 0 -> Ok (float_of_int value)
  | Some _ ->
    Error (Printf.sprintf "%s.%s must be a finite non-negative number" surface key)
  | None -> Error (Printf.sprintf "%s.%s is required" surface key)
;;

let resolved_approval_json_of_audit_event json =
  let open Result.Syntax in
  let surface = "resolved_approval_audit" in
  match json with
  | `Assoc fields ->
    let* () = Json_util.reject_unknown_fields ~surface ~allowed:resolved_audit_fields fields in
    let* () = validate_optional_provenance ~surface fields in
    let* event = required_nonblank_string ~surface "event" fields in
    let* () =
      if String.equal event (event_to_string Resolved)
      then Ok ()
      else Error (Printf.sprintf "%s.event must be resolved" surface)
    in
    let* id = required_nonblank_string ~surface "id" fields in
    let* keeper_name = required_nonblank_string ~surface "keeper" fields in
    let* tool_name = required_nonblank_string ~surface "tool" fields in
    let* held_tool = held_tool_of_fields ~surface fields in
    let* decision = required_nonblank_string ~surface "decision" fields in
    let* decision_kind_raw = required_nonblank_string ~surface "decision_kind" fields in
    let* decision_kind =
      match decision_kind_of_string decision_kind_raw with
      | Some kind -> Ok kind
      | None -> Error (Printf.sprintf "%s.decision_kind is invalid" surface)
    in
    let* decision_reason = required_nullable_string ~surface "decision_reason" fields in
    let* () =
      match decision_kind with
      | Decision_approve ->
        (match decision_reason with
         | None -> Ok ()
         | Some _ ->
           Error (Printf.sprintf "%s.approve decision cannot carry a reason" surface))
      | Decision_reject ->
        (match decision_reason with
         | Some _ -> Ok ()
         | None -> Error (Printf.sprintf "%s.reject decision requires a reason" surface))
    in
    let* resolved_at = required_finite_timestamp ~surface "ts" fields in
    let* turn_id = required_nullable_nonnegative_int ~surface "turn_id" fields in
    let* task_id = required_nullable_string ~surface "task_id" fields in
    let* goal_id = required_nullable_string ~surface "goal_id" fields in
    let* actor = required_nullable_string ~surface "actor" fields in
    let* decision_source_raw = required_nonblank_string ~surface "decision_source" fields in
    let* () =
      match decision_source_of_string decision_source_raw with
      | Some _ -> Ok ()
      | None -> Error (Printf.sprintf "%s.decision_source is invalid" surface)
    in
    let* authorization_source = required_member ~surface "authorization_source" fields in
    let* rule_match = required_member ~surface "rule_match" fields in
    let* source_approval_id = required_member ~surface "source_approval_id" fields in
    let* summary_status = required_member ~surface "summary_status" fields in
    let* exact_attempt = required_member ~surface "exact_attempt" fields in
    let* summary_attempt_disposition =
      required_member ~surface "summary_attempt_disposition" fields
    in
    let* () =
      match authorization_source, rule_match, source_approval_id, summary_attempt_disposition with
      | `Null, `Null, `Null, `Null -> Ok ()
      | _ -> Error (Printf.sprintf "%s contains fields outside the resolved contract" surface)
    in
    let* () = summary_status_of_yojson_with_error summary_status |> Result.map ignore in
    let* () = exact_attempt_state_of_yojson_with_error exact_attempt |> Result.map ignore in
    Ok
      (`Assoc
          [ "id", `String id
          ; "event", `String event
          ; "keeper_name", `String keeper_name
          ; "tool_name", `String tool_name
          ; "held_tool", nullable_string_json held_tool
          ; "decision", `String decision
          ; "decision_kind", `String (decision_kind_to_string decision_kind)
          ; "decision_reason", nullable_string_json decision_reason
          ; "resolved_at", `Float resolved_at
          ; "turn_id", turn_id
          ; "task_id", nullable_string_json task_id
          ; "goal_id", nullable_string_json goal_id
          ; "actor", nullable_string_json actor
          ; "decision_source", `String decision_source_raw
          ; "summary_status", summary_status
          ; "exact_attempt", exact_attempt
          ])
  | _ -> Error (Printf.sprintf "%s must be an object" surface)
;;

(* Day key for the [YYYY-MM/DD.jsonl] layout. The reasoning this comment used
   to carry -- must stay UTC, because the write path picks the day file with
   [Unix.gmtime] and a local-time key would look in the wrong file -- now lives
   where it can be enforced: both come from one [Unix.gmtime] call inside
   [Jsonl_writer]. Still pinned by [test_keeper_approval_resolved_history.ml]. *)
let day_string_of_ts ts = Jsonl_writer.day_key ~ts

let clamp_int value ~low ~high = max low (min high value)

let resolved_history_empty ~limit ~window_minutes =
  { resolved_rows = []
  ; resolved_matched = 0
  ; resolved_limit = limit
  ; resolved_window_minutes = window_minutes
  ; resolved_scan_exhausted = false
  }
;;

let project_resolved_rows rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
      (match resolved_approval_json_of_audit_event row with
       | Ok projected -> loop (projected :: acc) rest
       | Error detail ->
         Error ({ stage = List_recent_resolved; detail } : read_error))
  in
  loop [] rows
;;

let resolved_history_bounds ~limit ~window_minutes =
  let limit = clamp_int limit ~low:0 ~high:recent_resolved_max_limit in
  let window_minutes =
    clamp_int
      window_minutes
      ~low:recent_resolved_min_window_minutes
      ~high:recent_resolved_max_window_minutes
  in
  limit, window_minutes
;;

let newest_resolution (left, _) (right, _) = Float.compare right left

let list_recent_resolved_for_keepers ~base_path ~now_ts ~keepers ~limit ~window_minutes =
  let limit, window_minutes = resolved_history_bounds ~limit ~window_minutes in
  let empty = resolved_history_empty ~limit ~window_minutes in
  if limit = 0 || List.is_empty keepers
  then Ok empty
  else (
    (* A busy neighbor must neither displace our decisions nor change the
       counts. Capture one consistent index and merge only authorized tails. *)
    let captured = capture_recent_index ~base_path in
    let window_start = now_ts -. (float_of_int window_minutes *. Masc_time_constants.minute) in
    let rec collect history newest = function
      | [] ->
        project_resolved_rows (List.map snd newest)
        |> Result.map (fun resolved_rows -> { history with resolved_rows })
      | name :: rest ->
        let page =
          Result.bind captured (fun (index, refused) ->
            Audit_recent_index.select_with_omission
              index
              ~refused
              ~keeper_name:(Some name)
              ~n:read_recent_max_rows)
        in
        (match page with
         | Error detail -> Error { stage = List_recent_resolved; detail }
         | Ok (rows, omitted) ->
           let exhausted = Option.exists (fun ts -> ts >= window_start) omitted in
           let matches =
             rows
             |> List.filter_map (fun json ->
               match Safe_ops.json_float_opt "ts" json with
               | Some ts when ts >= window_start && resolved_history_event json -> Some (ts, json)
               | Some _ | None -> None)
             |> List.stable_sort newest_resolution
           in
           collect
             { history with
               resolved_matched = history.resolved_matched + List.length matches
             ; resolved_scan_exhausted = history.resolved_scan_exhausted || exhausted
             }
             (List.take limit (List.merge newest_resolution newest matches))
             rest)
    in
    collect empty [] (List.sort_uniq String.compare keepers))
;;

let list_recent_resolved
      ~base_path
      ~now_ts
      ?(limit = recent_resolved_history_limit)
      ?(window_minutes = recent_resolved_default_window_minutes)
      ()
  : (resolved_history, read_error) result
  =
  let limit, window_minutes = resolved_history_bounds ~limit ~window_minutes in
  let empty = resolved_history_empty ~limit ~window_minutes in
  if limit <= 0
  then Ok empty
  else (
    match get_audit_store ~base_path () with
    | Error detail ->
      Error ({ stage = List_recent_resolved; detail } : read_error)
    | Ok store ->
      let window_start =
        now_ts -. (float_of_int window_minutes *. Masc_time_constants.minute)
      in
      let scan_rows = resolved_history_scan_rows limit in
      let base_dir = Dated_jsonl.base_dir store in
      let cache_key = resolved_tail_cache_key ~base_dir ~scan_rows in
      let now_before = Unix.gettimeofday () in
      let cached =
        Stdlib.Mutex.protect resolved_tail_cache_mu (fun () ->
          Hashtbl.find_opt resolved_tail_cache cache_key)
      in
      let tail_result : (int * float option * (float * Yojson.Safe.t) list, read_error) result =
        match cached with
        | Some entry when audit_dir_stamp_matches ~now:now_before ~base_dir entry.crt_stamp ->
          (match Eio_guard.execution_context () with
           | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
           | Eio_guard.Non_eio -> ());
          Ok (entry.crt_scanned_count, entry.crt_oldest_ts, entry.crt_resolved_rows)
        | Some _ | None ->
          let start_gen = Atomic.get resolved_tail_cache_forget_gen in
          let before_stamp = capture_audit_dir_stamp ~now:now_before ~base_dir in
          (match Dated_jsonl.read_recent_result store scan_rows with
           | Error error ->
             Error
               ({ stage = List_recent_resolved
                ; detail = Dated_jsonl.read_error_to_string error
                }
                 : read_error)
           | Ok entries ->
             (match parsed_rows ~stage:List_recent_resolved entries with
              | Error _ as error -> error
              | Ok scanned ->
                let scanned_count = List.length scanned in
                let oldest_ts =
                  match scanned with
                  | [] -> None
                  | oldest :: _ -> Safe_ops.json_float_opt "ts" oldest
                in
                (* An undated row cannot be placed in a wall-clock window, so it is
                   excluded rather than dated by guesswork. The audit writer always
                   stamps [ts]; this is the boundary that keeps a future regression
                   from silently mis-dating history. *)
                let all_resolved_rows =
                  scanned
                  |> List.filter_map (fun json ->
                    if resolved_history_event json
                    then (
                      match Safe_ops.json_float_opt "ts" json with
                      | Some ts -> Some (ts, json)
                      | None -> None)
                    else None)
                  (* Newest first by timestamp, not by file position. The audit writer
                     stamps [ts] before it takes the append lock, so two concurrent
                     resolutions can land in the file in the opposite order from the
                     one they were decided in. [stable_sort] keeps file order as the
                     tie-break for identical stamps. *)
                  |> List.stable_sort newest_resolution
                in
                (match before_stamp, capture_audit_dir_stamp ~now:(Unix.gettimeofday ()) ~base_dir with
                 | Some s1, Some s2 when equal_audit_dir_stamp s1 s2 ->
                   Stdlib.Mutex.protect resolved_tail_cache_mu (fun () ->
                     if Atomic.get resolved_tail_cache_forget_gen = start_gen
                     then (
                       if
                         Hashtbl.length resolved_tail_cache >= resolved_tail_cache_max_entries
                         && not (Hashtbl.mem resolved_tail_cache cache_key)
                       then Hashtbl.clear resolved_tail_cache;
                       Hashtbl.replace
                         resolved_tail_cache
                         cache_key
                         { crt_stamp = s2
                         ; crt_scanned_count = scanned_count
                         ; crt_oldest_ts = oldest_ts
                         ; crt_resolved_rows = all_resolved_rows
                         }))
                 | (Some _ | None), (Some _ | None) -> ());
                Ok (scanned_count, oldest_ts, all_resolved_rows)))
      in
      (match tail_result with
       | Error _ as error -> error
       | Ok (scanned_count, oldest_ts, all_resolved_rows) ->
         (* The row cap only hides decisions when it stopped us before we
            reached back to the window start. If the oldest row we read is
            already older than the window, the window is fully covered and the
            cap is irrelevant. *)
         let scan_exhausted =
           scanned_count >= scan_rows
           &&
           match oldest_ts with
           | None -> true
           | Some ts -> ts > window_start
         in
         let matched_rows =
           all_resolved_rows
           |> List.filter_map (fun (ts, json) ->
             if ts >= window_start then Some json else None)
         in
         let selected_rows =
           matched_rows |> List.filteri (fun idx _ -> idx < limit)
         in
         (match project_resolved_rows selected_rows with
          | Error _ as error -> error
          | Ok rows ->
            Ok
              { resolved_rows = rows
              ; resolved_matched = List.length matched_rows
              ; resolved_limit = limit
              ; resolved_window_minutes = window_minutes
              ; resolved_scan_exhausted = scan_exhausted
              })))
;;

module For_testing = struct
  let reset_store () =
    Stdlib.Mutex.protect audit_stores_mu (fun () -> Hashtbl.clear audit_stores);
    clear_resolved_tail_cache ();
    Atomic.set store_create_probe (fun ~base_path:_ -> ());
    Atomic.set append_jsonl append_jsonl_durable
  ;;

  let set_store_create_probe probe = Atomic.set store_create_probe probe
  let set_append_jsonl append =
    Atomic.set append_jsonl (fun path json ->
      append path json;
      Append_recorded)
  ;;

  let set_append_jsonl_cleanup_failure detail =
    Atomic.set append_jsonl (fun _path _json ->
      Append_recorded_with_settlement_failure
        { stage = Append_cleanup; detail })
  ;;

  let with_audit_io_lock f =
    Cross_context_mutex.with_durable_lock audit_io_mutex f
  ;;
end
