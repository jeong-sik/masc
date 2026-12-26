(** Read-only GraphQL projection of the non-hierarchical Keeper Gate
    ([Query.dashboardGate]). *)

module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Rules = Keeper_approval_queue_rules
module Rules_types = Keeper_approval_queue_rules_types
module Queue_result = Keeper_approval_queue_result
module Audit = Keeper_approval.Audit
module Origin = Keeper_approval_origin
module Channel = Keeper_continuation_channel
module Registry = Runtime_exact_output_registry
open Result.Syntax

(* Whose rows a caller gets. An administrator sees that any Keeper waits, also a
   person's own Keeper, whose requests only that person decides. Such a row holds
   the masked input alone. Anyone else sees the rows of the Keepers it may read. *)
type reader =
  | Decides_requests of { decides : string -> bool }
  | Reads_keepers of (string -> bool)

type authorized =
  { config : Workspace.config
  ; reader : reader
  }

let gate_note =
  "External effects use exact Always Allowed, Auto Judge, or nonblocking human HITL."
;;

let approval_queue_unavailable_code = "reset_required"
let approval_queue_unavailable_icon = "!"

let disposition_identity_unbound_detail =
  "Exact-output terminalization stopped before an attempt identity was bound."
;;

let disposition_persistence_uncertain_detail =
  "Exact-output terminalization durability is not confirmed."
;;

(* ── Host-path sanitization ──────────────────────────────────────────────── *)

let replace_all_substring ~needle ~replacement text =
  let nlen = String.length needle in
  let tlen = String.length text in
  if nlen = 0 || nlen > tlen
  then text
  else (
    let buf = Buffer.create tlen in
    let rec loop idx =
      if idx > tlen - nlen
      then Buffer.add_substring buf text idx (tlen - idx)
      else (
        let rec matches off =
          if off = nlen
          then true
          else if Char.equal text.[idx + off] needle.[off]
          then matches (off + 1)
          else false
        in
        if matches 0
        then (
          Buffer.add_string buf replacement;
          loop (idx + nlen))
        else (
          Buffer.add_char buf text.[idx];
          loop (idx + 1)))
    in
    loop 0;
    Buffer.contents buf)
;;

let workspace_prefixes ~base_path =
  let real = Fs_compat.realpath_lenient base_path in
  let strip_trailing s =
    let len = String.length s in
    if len > 1 && Char.equal s.[len - 1] '/'
    then String.sub s 0 (len - 1)
    else s
  in
  let a = strip_trailing base_path in
  let b = strip_trailing real in
  let candidates =
    if String.equal a b then [ a ] else [ a; b ]
    |> List.filter (fun p -> String.length p > 1)
  in
  List.sort (fun x y -> Int.compare (String.length y) (String.length x)) candidates
;;

let relative_path_label ~base_path path =
  let prefixes = workspace_prefixes ~base_path in
  let rec find_rel = function
    | [] -> Filename.basename path
    | prefix :: rest ->
      let with_sep = prefix ^ "/" in
      if String.starts_with ~prefix:with_sep path
      then
        String.sub
          path
          (String.length with_sep)
          (String.length path - String.length with_sep)
      else if String.equal path prefix
      then "<workspace>"
      else find_rel rest
  in
  let label = String.trim (find_rel prefixes) in
  if String.equal label "" then "<workspace>" else label
;;

let sanitize_workspace_detail ~base_path ~fallback text =
  let scrubbed =
    List.fold_left
      (fun acc prefix ->
         replace_all_substring ~needle:prefix ~replacement:"<workspace>" acc)
      text
      (workspace_prefixes ~base_path)
    |> Safe_ops.sanitize_text_utf8
    |> String.trim
  in
  if String.equal scrubbed "" then fallback else scrubbed
;;

(* ── Internal projection types ───────────────────────────────────────────── *)

type pending_item =
  { entry : Rules_types.pending_approval
  ; waiting_sec : float
  ; waits_for_person : bool
  ; shown_input : Keeper_approval_queue_projection.shown_input Lazy.t
        (* With no original for a reader that may not decide. *)
  }

type queue_unavailable =
  { code : string
  ; title : string
  ; operator_detail : string
  ; severity : string
  ; icon : string
  }

type queue_result =
  | Queue_ready of pending_item list
  | Queue_unavailable of queue_unavailable

type resolved_page =
  { returned : int
  ; matched : int
  ; limit : int
  ; window_minutes : int
  ; truncated : bool
  ; scan_exhausted : bool
  }

type resolved_approval =
  { approval_id : string
  ; event : string
  ; keeper_name : string
  ; tool_name : string
  ; held_tool : string option
  ; decision : string
  ; decision_kind : Audit.decision_kind
  ; decision_reason : string option
  ; resolved_at : float
  ; turn_id : int option
  ; task_id : string option
  ; goal_id : string option
  ; actor : string option
  ; decision_source : Rules_types.decision_source
  ; summary_status : Rules_types.summary_status
  ; exact_attempt : Rules_types.exact_attempt_state
  }

type resolved_ready =
  { items : resolved_approval list
  ; page : resolved_page
  }

type resolved_unavailable =
  { stage : Audit.read_stage
  ; error : string
  }

type resolved_result =
  | Resolved_ready of resolved_ready
  | Resolved_unavailable of resolved_unavailable

type rules_result =
  | Rules_ready of Rules_types.approval_rule list
  | Rules_unavailable of string

type mode_ready =
  { mode : Keeper_gate_mode.t
  ; configured : bool
  }

type mode_error =
  { mode : Keeper_gate_mode.t
  ; configured : bool
  ; read_error : string
  }

type mode_status =
  | Mode_ready of mode_ready
  | Mode_unavailable of mode_error
  | Mode_invalid of mode_error

type judge_lane_available =
  { lane_id : string
  ; slots : string list
  }

type judge_lane_unavailable =
  { lane_id : string
  ; reason : string
  }

type judge_lane =
  | Judge_lane_available of judge_lane_available
  | Judge_lane_unavailable of judge_lane_unavailable

type hitl_status =
  { gate_mode : mode_status
  ; external_gate_mode : mode_status
  ; judge_lane : judge_lane
  }

type gate_snapshot =
  { generated_at : string
  ; note : string
  ; approval_queue : queue_result
  ; recent_resolved : resolved_result
  ; approval_rules : rules_result
  ; hitl : hitl_status
  }

type exact_attempt_status_kind =
  | Status_dispatch_uncertain
  | Status_released_before_dispatch
  | Status_released_recovery_required
  | Status_quarantined
  | Status_restart_quarantined
  | Status_completed

type discord_channel =
  { guild_id : string option
  ; channel_id : string
  ; parent_channel_id : string option
  ; thread_id : string option
  ; reply_to_message_id : string option
  ; user_id : string
  }

type slack_channel =
  { team_id : string option
  ; channel_id : string
  ; thread_ts : string option
  ; user_id : string
  ; sender_team_id : string option
  ; direct_messages_team_id : string option
  }

type telegram_channel =
  { bot_user_id : string
  ; chat_id : string
  ; direct_messages_topic_id : string option
  ; message_thread_id : int option
  ; reply_to_message_id : int option
  ; user_id : string
  }

type imessage_channel =
  { chat_identifier : string
  ; chat_guid : string option
  ; user_id : string
  }

type judge_asks =
  { patch_id : string
  ; judge_id : string
  ; note : string
  }

type gate_channel =
  { channel : string
  ; workspace_id : string option
  ; conversation_id : string option
  ; user_id : string
  }

(* ── Versioned warm caches ───────────────────────────────────────────────── *)

let gate_mode_cache : (Keeper_gate_mode.t * bool) File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:64 ()
;;

let approval_rules_cache :
    Rules_types.approval_rule list File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:64 ()
;;

let audit_write_gen : int Atomic.t = Atomic.make 0

let (_audit_written_sub : unit -> unit) =
  Audit.subscribe_written (fun _ ->
    ignore (Atomic.fetch_and_add audit_write_gen 1))
;;

type cached_resolved =
  { audit_gen : int
  ; queue_rev : int
  ; dir_stamp : File_version_cache.Strict.version option
  ; month_stamp : File_version_cache.Strict.version option
  ; today_stamp : File_version_cache.Strict.version option
  ; today_path : string
  ; computed_at : float
  ; value : resolved_ready
  }

let resolved_cache_ttl_s = 30.0
let resolved_cache_max_entries = 64
let resolved_cache_mu = Stdlib.Mutex.create ()

let resolved_cache : (string * int * int, cached_resolved) Hashtbl.t =
  Hashtbl.create 16
;;

let recent_resolved_cache_misses_count : int Atomic.t = Atomic.make 0

module For_testing = struct
  let clear_caches () =
    File_version_cache.Strict.clear gate_mode_cache;
    File_version_cache.Strict.clear approval_rules_cache;
    Stdlib.Mutex.protect resolved_cache_mu (fun () ->
      Hashtbl.clear resolved_cache);
    Atomic.set recent_resolved_cache_misses_count 0
  ;;

  let recent_resolved_cache_misses () =
    Atomic.get recent_resolved_cache_misses_count
  ;;
end

(* ── Pure projection helpers ─────────────────────────────────────────────── *)

let clamp_int value ~low ~high = Int.max low (Int.min high value)

let resolve_limit = function
  | None -> Audit.recent_resolved_history_limit
  | Some limit -> clamp_int limit ~low:1 ~high:Audit.recent_resolved_max_limit
;;

let resolve_window_minutes = function
  | None -> Audit.recent_resolved_default_window_minutes
  | Some window ->
    clamp_int
      window
      ~low:Audit.recent_resolved_min_window_minutes
      ~high:Audit.recent_resolved_max_window_minutes
;;

let exact_attempt_status_kind_of = function
  | Rules_types.Exact_dispatch_uncertain -> Status_dispatch_uncertain
  | Rules_types.Exact_released_before_dispatch -> Status_released_before_dispatch
  | Rules_types.Exact_released_recovery_required -> Status_released_recovery_required
  | Rules_types.Exact_quarantined _ -> Status_quarantined
  | Rules_types.Exact_restart_quarantined -> Status_restart_quarantined
  | Rules_types.Exact_completed -> Status_completed
;;

let exact_attempt_quarantine_cause_of = function
  | Rules_types.Exact_quarantined cause -> Some cause
  | Rules_types.Exact_dispatch_uncertain
  | Rules_types.Exact_released_before_dispatch
  | Rules_types.Exact_released_recovery_required
  | Rules_types.Exact_restart_quarantined
  | Rules_types.Exact_completed -> None
;;

let required_string_field fields key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some (`String _) -> Error (Printf.sprintf "%s must be non-blank" key)
  | Some
      ( `Null
      | `Bool _
      | `Int _
      | `Intlit _
      | `Float _
      | `Assoc _
      | `List _ ) -> Error (Printf.sprintf "%s must be a string" key)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let optional_string_field fields key =
  match List.assoc_opt key fields with
  | Some `Null -> Ok None
  | Some (`String value) when String.trim value <> "" -> Ok (Some value)
  | Some (`String _) -> Error (Printf.sprintf "%s must be non-blank" key)
  | Some
      ( `Bool _
      | `Int _
      | `Intlit _
      | `Float _
      | `Assoc _
      | `List _ ) -> Error (Printf.sprintf "%s must be a string or null" key)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let optional_nonnegative_int_field fields key =
  match List.assoc_opt key fields with
  | Some `Null -> Ok None
  | Some (`Int value) when value >= 0 -> Ok (Some value)
  | Some (`Int _) -> Error (Printf.sprintf "%s must be non-negative" key)
  | Some
      ( `Bool _
      | `Intlit _
      | `Float _
      | `String _
      | `Assoc _
      | `List _ ) -> Error (Printf.sprintf "%s must be an integer or null" key)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let required_finite_float_field fields key =
  match List.assoc_opt key fields with
  | Some (`Float value) when Float.is_finite value && value >= 0.0 -> Ok value
  | Some (`Int value) when value >= 0 -> Ok (float_of_int value)
  | Some
      ( `Null
      | `Bool _
      | `Int _
      | `Intlit _
      | `Float _
      | `String _
      | `Assoc _
      | `List _ ) ->
    Error (Printf.sprintf "%s must be a finite non-negative number" key)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let required_json_field fields key =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let decode_resolved_row (json : Yojson.Safe.t) : (resolved_approval, string) result =
  match json with
  | `Assoc fields ->
    let* approval_id = required_string_field fields "id" in
    let* event = required_string_field fields "event" in
    let* keeper_name = required_string_field fields "keeper_name" in
    let* tool_name = required_string_field fields "tool_name" in
    let* held_tool = optional_string_field fields "held_tool" in
    let* decision = required_string_field fields "decision" in
    let* decision_kind_raw = required_string_field fields "decision_kind" in
    let* decision_kind =
      match Audit.decision_kind_of_string decision_kind_raw with
      | Some kind -> Ok kind
      | None -> Error "decision_kind is invalid"
    in
    let* decision_reason = optional_string_field fields "decision_reason" in
    let* resolved_at = required_finite_float_field fields "resolved_at" in
    let* turn_id = optional_nonnegative_int_field fields "turn_id" in
    let* task_id = optional_string_field fields "task_id" in
    let* goal_id = optional_string_field fields "goal_id" in
    let* actor = optional_string_field fields "actor" in
    let* decision_source_raw = required_string_field fields "decision_source" in
    let* decision_source =
      match Rules_types.decision_source_of_string decision_source_raw with
      | Some source -> Ok source
      | None -> Error "decision_source is invalid"
    in
    let* summary_json = required_json_field fields "summary_status" in
    let* summary_status = Rules_types.summary_status_of_yojson_with_error summary_json in
    let* exact_json = required_json_field fields "exact_attempt" in
    let* exact_attempt = Rules_types.exact_attempt_state_of_yojson_with_error exact_json in
    Ok
      { approval_id
      ; event
      ; keeper_name
      ; tool_name
      ; held_tool
      ; decision
      ; decision_kind
      ; decision_reason
      ; resolved_at
      ; turn_id
      ; task_id
      ; goal_id
      ; actor
      ; decision_source
      ; summary_status
      ; exact_attempt
      }
  | `Null
  | `Bool _
  | `Int _
  | `Intlit _
  | `Float _
  | `String _
  | `List _ -> Error "resolved approval row must be an object"
;;

let decode_resolved_rows rows =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
      (match decode_resolved_row row with
       | Ok item -> loop (item :: acc) rest
       | Error _ as err -> err)
  in
  loop [] rows
;;

(* ── Cached workspace readers ────────────────────────────────────────────── *)

let read_judge_lane () : judge_lane =
  let lane_id = Hitl_summary_worker.lane_id in
  match Registry.current () with
  | Error error ->
    Judge_lane_unavailable
      { lane_id; reason = Registry.publication_error_to_string error }
  | Ok registry ->
    (match Registry.resolve_lane registry ~lane_id with
     | Error error ->
       Judge_lane_unavailable
         { lane_id; reason = Registry.lane_resolution_error_to_string error }
     | Ok { Registry.slots } ->
       Judge_lane_available { lane_id; slots = List.map Registry.lane_slot_id slots })
;;

let read_gate_mode_raw ~force ~path ~read_fn ~absent :
    (Keeper_gate_mode.t * bool, string) result =
  if force then File_version_cache.Strict.forget gate_mode_cache path;
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    File_version_cache.Strict.forget gate_mode_cache path;
    Ok (absent, false)
  | { Unix.st_kind = Unix.S_REG; _ } ->
    File_version_cache.Strict.load_lstat_regular gate_mode_cache path
      ~decode:(fun () ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Result.map (fun mode -> mode, Sys.file_exists path) (read_fn ())))
  | { Unix.st_kind =
        Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
    ; _
    } ->
    File_version_cache.Strict.forget gate_mode_cache path;
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Result.map (fun mode -> mode, Sys.file_exists path) (read_fn ()))
  | exception Unix.Unix_error _ ->
    File_version_cache.Strict.forget gate_mode_cache path;
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Result.map (fun mode -> mode, Sys.file_exists path) (read_fn ()))
;;

let project_mode_status ~base_path ~topology_readiness = function
  | Ok (Keeper_gate_mode.Auto_judge, configured) ->
    (match topology_readiness () with
     | Ok () -> Mode_ready { mode = Keeper_gate_mode.Auto_judge; configured }
     | Error detail ->
       Mode_unavailable
         { mode = Keeper_gate_mode.Auto_judge
         ; configured
         ; read_error =
             sanitize_workspace_detail
               ~base_path
               ~fallback:"Auto Judge topology is unavailable"
               detail
         })
  | Ok (((Keeper_gate_mode.Manual | Keeper_gate_mode.Always_allow) as mode), configured) ->
    Mode_ready { mode; configured }
  | Error raw_detail ->
    Log.Keeper.warn
      "graphql.dashboardGate: gate mode read failed base_path=%s: %s"
      base_path
      raw_detail;
    Mode_invalid
      { mode = Keeper_gate_mode.Manual
      ; configured = true
      ; read_error =
          sanitize_workspace_detail
            ~base_path
            ~fallback:"keeper Gate mode state is invalid"
            raw_detail
      }
;;

let read_hitl_status ~base_path ~force : hitl_status =
  let ws_raw =
    read_gate_mode_raw
      ~force
      ~path:(Keeper_gate_path.mode ~base_path)
      ~read_fn:(fun () -> Keeper_gate_mode.read ~base_path)
      ~absent:Keeper_gate_mode.Auto_judge
  in
  let ext_raw =
    read_gate_mode_raw
      ~force
      ~path:(Keeper_gate_path.external_mode ~base_path)
      ~read_fn:(fun () -> Keeper_gate_mode.read_external ~base_path)
      ~absent:Keeper_gate_mode.default_external
  in
  let topology_cache = ref None in
  let topology_readiness () =
    match !topology_cache with
    | Some cached -> cached
    | None ->
      let res = Hitl_summary_worker.snapshot_topology_readiness () in
      topology_cache := Some res;
      res
  in
  { gate_mode = project_mode_status ~base_path ~topology_readiness ws_raw
  ; external_gate_mode = project_mode_status ~base_path ~topology_readiness ext_raw
  ; judge_lane = read_judge_lane ()
  }
;;

let read_approval_queue ~base_path ~now_ts ~reader : queue_result =
  match Keeper_approval_queue.list_pending_entries_for_workspace ~base_path with
  | Ok entries ->
    let waits_for_person = Keeper_gate_person.waits_for_person ~base_path in
    let shown =
      match reader with
      | Decides_requests _ -> entries
      | Reads_keepers reads_keeper ->
        List.filter
          (fun (entry : Rules_types.pending_approval) -> reads_keeper entry.keeper_name)
          entries
    in
    let shown_input (entry : Rules_types.pending_approval) =
      let shown = Keeper_approval_queue_projection.shown_input entry in
      match reader with
      | Decides_requests { decides } when decides entry.keeper_name -> shown
      | Decides_requests _ | Reads_keepers _ -> { shown with original = None }
    in
    let items =
      List.map
        (fun (entry : Rules_types.pending_approval) ->
           { entry
           ; waiting_sec = now_ts -. entry.requested_at
           ; waits_for_person = waits_for_person entry
           ; shown_input = lazy (shown_input entry)
           })
        shown
    in
    Queue_ready items
  | Error error ->
    Log.Keeper.warn
      "graphql.dashboardGate: approval queue unavailable base_path=%s: %s"
      base_path
      (Queue_result.storage_error_to_string error);
    let operator_detail =
      sanitize_workspace_detail
        ~base_path
        ~fallback:"Gate durable queue unavailable"
        (Printf.sprintf
           "%s: %s"
           (relative_path_label ~base_path error.path)
           error.reason)
    in
    Queue_unavailable
      { code = approval_queue_unavailable_code
      ; title = Queue_result.approval_queue_unavailable_title
      ; operator_detail
      ; severity = Queue_result.approval_queue_unavailable_severity
      ; icon = approval_queue_unavailable_icon
      }
;;

let sort_rules_newest_first rules =
  List.sort
    (fun (left : Rules_types.approval_rule) (right : Rules_types.approval_rule) ->
       Float.compare right.created_at left.created_at)
    rules
;;

let read_approval_rules ~base_path ~force : rules_result =
  let path = Keeper_gate_path.always_allowed ~base_path in
  if force then File_version_cache.Strict.forget approval_rules_cache path;
  let load_uncached () =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Rules.list_rules ~base_path () |> Result.map sort_rules_newest_first)
  in
  let loaded =
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      File_version_cache.Strict.forget approval_rules_cache path;
      Ok []
    | { Unix.st_kind = Unix.S_REG; _ } ->
      File_version_cache.Strict.load_lstat_regular
        approval_rules_cache
        path
        ~decode:load_uncached
    | { Unix.st_kind =
          Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
      ; _
      } ->
      File_version_cache.Strict.forget approval_rules_cache path;
      load_uncached ()
    | exception Unix.Unix_error _ ->
      File_version_cache.Strict.forget approval_rules_cache path;
      load_uncached ()
  in
  match loaded with
  | Ok rules -> Rules_ready rules
  | Error error ->
    Log.Keeper.warn
      "graphql.dashboardGate: approval rules unavailable base_path=%s: %s"
      base_path
      (Rules_types.rule_store_error_to_string error);
    let sanitized =
      sanitize_workspace_detail
        ~base_path
        ~fallback:"approval rules store unavailable"
        (Printf.sprintf
           "%s: %s"
           (relative_path_label ~base_path error.path)
           error.reason)
    in
    Rules_unavailable sanitized
;;

let audit_paths ~base_path ~now_ts =
  let location =
    Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Audit_approvals)
  in
  let audit_dir = Dated_jsonl.Store.dir location in
  let dated = Dated_jsonl.Store.dated_path location ~ts:now_ts in
  let month_dir = Filename.concat audit_dir dated.Dated_jsonl.Store.month_dir in
  audit_dir, month_dir, dated.Dated_jsonl.Store.path
;;

let capture_audit_stamps ~audit_dir ~month_dir ~today_path =
  let dir_stamp = File_version_cache.Strict.lstat_any audit_dir in
  let month_stamp = File_version_cache.Strict.lstat_any month_dir in
  let today_stamp = File_version_cache.Strict.lstat_any today_path in
  dir_stamp, month_stamp, today_stamp
;;

let unread_history detail : Audit.read_error =
  { stage = Audit.List_recent_resolved; detail }
;;

let decode_history (history : (Audit.resolved_history, Audit.read_error) result) :
    (resolved_ready, Audit.read_error) result =
  Result.bind history (fun (history : Audit.resolved_history) ->
    match decode_resolved_rows history.resolved_rows with
    | Error detail -> Error (unread_history detail)
    | Ok items ->
      Ok
        { items
        ; page =
            { returned = List.length items
            ; matched = history.resolved_matched
            ; limit = history.resolved_limit
            ; window_minutes = history.resolved_window_minutes
            ; truncated = history.resolved_matched > history.resolved_limit
            ; scan_exhausted = history.resolved_scan_exhausted
            }
        })
;;

let resolved_unavailable ~base_path (error : Audit.read_error) =
  Log.Keeper.warn
    "graphql.dashboardGate: recent resolved unavailable base_path=%s: %s"
    base_path
    (Audit.read_error_to_string error);
  Resolved_unavailable
    { stage = error.stage
    ; error =
        sanitize_workspace_detail
          ~base_path
          ~fallback:"approval audit store unavailable"
          error.detail
    }
;;

(* The decisions of the Keepers this reader may read. The bounds count their
   rows alone, so neither the counts nor the cut-off tell of anyone else's. *)
let read_recent_resolved_of ~(config : Workspace.config) ~now_ts ~limit ~window_minutes
      ~reads_keeper : resolved_result =
  let base_path = config.base_path in
  let names =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_meta_store.persisted_keeper_names_read_only_result config)
  in
  let history =
    match names with
    | Error detail -> Error (unread_history detail)
    | Ok names ->
      let keepers = List.filter reads_keeper names in
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Audit.list_recent_resolved_for_keepers
          ~base_path ~now_ts ~keepers ~limit ~window_minutes
        |> decode_history)
  in
  match history with
  | Ok value -> Resolved_ready value
  | Error error -> resolved_unavailable ~base_path error
;;

let read_recent_resolved ~base_path ~now_ts ~limit ~window_minutes ~force :
    resolved_result =
  let audit_dir, month_dir, today_path = audit_paths ~base_path ~now_ts in
  let key = base_path, limit, window_minutes in
  let before_gen = Atomic.get audit_write_gen in
  let before_qrev = Keeper_approval_queue.store_revision_for_workspace ~base_path in
  let before_dir_stamp, before_month_stamp, before_today_stamp =
    capture_audit_stamps ~audit_dir ~month_dir ~today_path
  in
  let cached_hit =
    if force
    then None
    else
      Stdlib.Mutex.protect resolved_cache_mu (fun () ->
        match Hashtbl.find_opt resolved_cache key with
        | Some entry
          when entry.audit_gen = before_gen
               && entry.queue_rev = before_qrev
               && String.equal entry.today_path today_path
               && Option.equal
                    File_version_cache.Strict.same_version
                    entry.dir_stamp
                    before_dir_stamp
               && Option.equal
                    File_version_cache.Strict.same_version
                    entry.month_stamp
                    before_month_stamp
               && Option.equal
                    File_version_cache.Strict.same_version
                    entry.today_stamp
                    before_today_stamp
               && now_ts -. entry.computed_at >= 0.0
               && now_ts -. entry.computed_at < resolved_cache_ttl_s ->
          Some entry.value
        | Some _ | None -> None)
  in
  match cached_hit with
  | Some value -> Resolved_ready value
  | None ->
    ignore (Atomic.fetch_and_add recent_resolved_cache_misses_count 1);
    let computed =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Audit.list_recent_resolved ~base_path ~now_ts ~limit ~window_minutes ()
        |> decode_history)
    in
    (match computed with
     | Ok value ->
       let after_gen = Atomic.get audit_write_gen in
       let after_qrev =
         Keeper_approval_queue.store_revision_for_workspace ~base_path
       in
       let after_dir_stamp, after_month_stamp, after_today_stamp =
         capture_audit_stamps ~audit_dir ~month_dir ~today_path
       in
       if after_gen = before_gen
          && after_qrev = before_qrev
          && Option.equal
               File_version_cache.Strict.same_version
               before_dir_stamp
               after_dir_stamp
          && Option.equal
               File_version_cache.Strict.same_version
               before_month_stamp
               after_month_stamp
          && Option.equal
               File_version_cache.Strict.same_version
               before_today_stamp
               after_today_stamp
       then
         Stdlib.Mutex.protect resolved_cache_mu (fun () ->
           if (not (Hashtbl.mem resolved_cache key))
              && Hashtbl.length resolved_cache >= resolved_cache_max_entries
           then Hashtbl.clear resolved_cache;
           Hashtbl.replace
             resolved_cache
             key
             { audit_gen = after_gen
             ; queue_rev = after_qrev
             ; dir_stamp = after_dir_stamp
             ; month_stamp = after_month_stamp
             ; today_stamp = after_today_stamp
             ; today_path
             ; computed_at = now_ts
             ; value
             });
       Resolved_ready value
     | Error error ->
       Stdlib.Mutex.protect resolved_cache_mu (fun () ->
         Hashtbl.remove resolved_cache key);
       resolved_unavailable ~base_path error)
;;

let read_snapshot { config; reader } ~limit ~window_minutes ~force : gate_snapshot =
  Eio_guard.check_if_ready ();
  let base_path = config.Workspace.base_path in
  let now_ts = Unix.gettimeofday () in
  let approval_queue = read_approval_queue ~base_path ~now_ts ~reader in
  let recent_resolved =
    match reader with
    | Decides_requests _ ->
      read_recent_resolved ~base_path ~now_ts ~limit ~window_minutes ~force
    | Reads_keepers reads_keeper ->
      read_recent_resolved_of ~config ~now_ts ~limit ~window_minutes ~reads_keeper
  in
  let approval_rules =
    match reader, read_approval_rules ~base_path ~force with
    | Decides_requests _, rules -> rules
    | Reads_keepers _, (Rules_unavailable _ as unavailable) -> unavailable
    | Reads_keepers reads_keeper, Rules_ready rules ->
      Rules_ready
        (List.filter
           (fun (rule : Rules_types.approval_rule) -> reads_keeper rule.keeper_name)
           rules)
  in
  let hitl = read_hitl_status ~base_path ~force in
  { generated_at = Masc_domain.now_iso ()
  ; note = gate_note
  ; approval_queue
  ; recent_resolved
  ; approval_rules
  ; hitl
  }
;;

(* ── GraphQL schema construction ─────────────────────────────────────────── *)

let make_fields (type ctx)
    ~(authorize :
       ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result)
    ~(keeper : (ctx, _) Graphql_node_ref.pointed) :
    (ctx, unit) Schema.field list =
  let gate_mode_enum =
    Schema.enum "DashboardGateMode"
      ~values:
        [ Schema.enum_value "MANUAL" ~value:Keeper_gate_mode.Manual
        ; Schema.enum_value "AUTO_JUDGE" ~value:Keeper_gate_mode.Auto_judge
        ; Schema.enum_value "ALWAYS_ALLOW" ~value:Keeper_gate_mode.Always_allow
        ]
  in
  let queue_phase_enum =
    Schema.enum "DashboardGateApprovalQueuePhase"
      ~values:
        [ Schema.enum_value "QUEUED" ~value:Rules_types.Phase_queued
        ; Schema.enum_value "JUDGING" ~value:Rules_types.Phase_judging
        ; Schema.enum_value "HUMAN_REQUIRED" ~value:Rules_types.Phase_human_required
        ; Schema.enum_value "BLOCKED" ~value:Rules_types.Phase_blocked
        ]
  in
  let advisory_judgment_enum =
    Schema.enum "DashboardGateAdvisoryJudgment"
      ~values:
        [ Schema.enum_value "APPROVE" ~value:Rules_types.Approve
        ; Schema.enum_value "DENY" ~value:Rules_types.Deny
        ; Schema.enum_value "REQUIRE_HUMAN" ~value:Rules_types.Require_human
        ]
  in
  let exact_attempt_status_enum =
    Schema.enum "DashboardGateExactAttemptStatus"
      ~values:
        [ Schema.enum_value "DISPATCH_UNCERTAIN" ~value:Status_dispatch_uncertain
        ; Schema.enum_value
            "RELEASED_BEFORE_DISPATCH"
            ~value:Status_released_before_dispatch
        ; Schema.enum_value
            "RELEASED_RECOVERY_REQUIRED"
            ~value:Status_released_recovery_required
        ; Schema.enum_value "QUARANTINED" ~value:Status_quarantined
        ; Schema.enum_value "RESTART_QUARANTINED" ~value:Status_restart_quarantined
        ; Schema.enum_value "COMPLETED" ~value:Status_completed
        ]
  in
  let exact_attempt_quarantine_cause_enum =
    Schema.enum "DashboardGateExactAttemptQuarantineCause"
      ~values:
        [ Schema.enum_value
            "FLOW_EXECUTION_FAILED"
            ~value:Rules_types.Exact_flow_execution_failed
        ; Schema.enum_value "CANCELLATION" ~value:Rules_types.Exact_cancellation
        ; Schema.enum_value "ATTEMPT_REPLAY" ~value:Rules_types.Exact_attempt_replay
        ; Schema.enum_value
            "DOMAIN_INVALID_OUTPUT"
            ~value:Rules_types.Exact_domain_invalid_output
        ; Schema.enum_value
            "TERMINAL_PERSISTENCE_FAILURE"
            ~value:Rules_types.Exact_terminal_persistence_failure
        ]
  in
  let pre_worker_unavailable_code_enum =
    Schema.enum "DashboardGatePreWorkerUnavailableCode"
      ~values:
        [ Schema.enum_value
            "AUTO_JUDGE_UNAVAILABLE"
            ~value:Rules_types.Summary_pre_worker_auto_judge_unavailable
        ; Schema.enum_value
            "MODE_STATE_INVALID"
            ~value:Rules_types.Summary_pre_worker_mode_state_invalid
        ; Schema.enum_value
            "START_RESERVED"
            ~value:Rules_types.Summary_pre_worker_start_reserved
        ]
  in
  let decision_kind_enum =
    Schema.enum "DashboardGateDecisionKind"
      ~values:
        [ Schema.enum_value "APPROVE" ~value:Audit.Decision_approve
        ; Schema.enum_value "REJECT" ~value:Audit.Decision_reject
        ]
  in
  let decision_source_enum =
    Schema.enum "DashboardGateDecisionSource"
      ~values:
        [ Schema.enum_value "ALWAYS_ALLOWED" ~value:Rules_types.Always_allowed
        ; Schema.enum_value "AUTO_JUDGE" ~value:Rules_types.Auto_judge
        ; Schema.enum_value "HUMAN_OPERATOR" ~value:Rules_types.Human_operator
        ]
  in
  let audit_read_stage_enum =
    Schema.enum "DashboardGateAuditReadStage"
      ~values:
        [ Schema.enum_value "READ_RECENT" ~value:Audit.Read_recent
        ; Schema.enum_value "LIST_RECENT_RESOLVED" ~value:Audit.List_recent_resolved
        ]
  in

  (* Summary status *)
  let context_summary_typ =
    Schema.obj "DashboardGateContextSummary"
      ~fields:
        [ Schema.field "summaryVersion"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) ->
              s.summary_version)
        ; Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) -> s.generated_at)
        ; Schema.field "modelRunId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) -> s.model_run_id)
        ; Schema.field "contextSummary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) ->
              s.context_summary)
        ; Schema.field "keyQuestions"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) ->
              s.key_questions)
        ; Schema.field "judgment"
            ~typ:(Schema.non_null advisory_judgment_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) -> s.judgment)
        ; Schema.field "rationale"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) -> s.rationale)
        ]
  in
  let summary_not_requested_typ =
    Schema.obj "DashboardGateSummaryNotRequested"
      ~fields:
        [ Schema.field "notRequested"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let summary_pending_typ =
    Schema.obj "DashboardGateSummaryPending"
      ~fields:
        [ Schema.field "pending"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let summary_available_typ =
    Schema.obj "DashboardGateSummaryAvailable"
      ~fields:
        [ Schema.field "summary"
            ~typ:(Schema.non_null context_summary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Rules_types.hitl_context_summary) -> s)
        ]
  in
  let summary_failed_typ =
    Schema.obj "DashboardGateSummaryFailed"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let summary_status_typ :
      (ctx, [ `DashboardGateSummaryStatus ]) Schema.abstract_typ =
    Schema.union "DashboardGateSummaryStatus"
  in
  let summary_as_not_requested =
    Schema.add_type summary_status_typ summary_not_requested_typ
  in
  let summary_as_pending =
    Schema.add_type summary_status_typ summary_pending_typ
  in
  let summary_as_available =
    Schema.add_type summary_status_typ summary_available_typ
  in
  let summary_as_failed =
    Schema.add_type summary_status_typ summary_failed_typ
  in
  let wrap_summary_status = function
    | Rules_types.Summary_not_requested -> summary_as_not_requested ()
    | Rules_types.Summary_pending -> summary_as_pending ()
    | Rules_types.Summary_available s -> summary_as_available s
    | Rules_types.Summary_failed { reason } -> summary_as_failed reason
  in

  (* Exact attempt *)
  let exact_attempt_unbound_typ =
    Schema.obj "DashboardGateExactAttemptUnbound"
      ~fields:
        [ Schema.field "unbound"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let exact_attempt_bound_typ =
    Schema.obj "DashboardGateExactAttemptBound"
      ~fields:
        [ Schema.field "approvalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              b.approval_id)
        ; Schema.field "inputHash"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              b.input_hash)
        ; Schema.field "sequence"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              b.sequence)
        ; Schema.field "slotId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) -> b.slot_id)
        ; Schema.field "callId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) -> b.call_id)
        ; Schema.field "planFingerprint"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              b.plan_fingerprint)
        ; Schema.field "requestBodySha256"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              b.request_body_sha256)
        ; Schema.field "status"
            ~typ:(Schema.non_null exact_attempt_status_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              exact_attempt_status_kind_of b.status)
        ; Schema.field "quarantineCause"
            ~typ:exact_attempt_quarantine_cause_enum
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.exact_attempt_binding) ->
              exact_attempt_quarantine_cause_of b.status)
        ]
  in
  let exact_attempt_typ :
      (ctx, [ `DashboardGateExactAttempt ]) Schema.abstract_typ =
    Schema.union "DashboardGateExactAttempt"
  in
  let exact_as_unbound =
    Schema.add_type exact_attempt_typ exact_attempt_unbound_typ
  in
  let exact_as_bound =
    Schema.add_type exact_attempt_typ exact_attempt_bound_typ
  in
  let wrap_exact_attempt = function
    | Rules_types.Exact_unbound -> exact_as_unbound ()
    | Rules_types.Exact_bound b -> exact_as_bound b
  in

  (* Summary attempt disposition *)
  let disp_ready_typ =
    Schema.obj "DashboardGateDispositionReady"
      ~fields:
        [ Schema.field "ready"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let disp_in_flight_typ =
    Schema.obj "DashboardGateDispositionInFlight"
      ~fields:
        [ Schema.field "inFlight"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let disp_identity_unbound_typ =
    Schema.obj "DashboardGateDispositionIdentityUnbound"
      ~fields:
        [ Schema.field "operatorDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ () -> disposition_identity_unbound_detail)
        ]
  in
  let disp_persistence_uncertain_typ =
    Schema.obj "DashboardGateDispositionPersistenceUncertain"
      ~fields:
        [ Schema.field "operatorDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ () -> disposition_persistence_uncertain_detail)
        ]
  in
  let disp_pre_worker_unavailable_typ =
    Schema.obj "DashboardGateDispositionPreWorkerUnavailable"
      ~fields:
        [ Schema.field "reasonCode"
            ~typ:(Schema.non_null pre_worker_unavailable_code_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.summary_attempt_pre_worker_unavailable) ->
              b.reason_code)
        ; Schema.field "operatorDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Rules_types.summary_attempt_pre_worker_unavailable) ->
              b.operator_detail)
        ]
  in
  let disp_settled_typ =
    Schema.obj "DashboardGateDispositionSettled"
      ~fields:
        [ Schema.field "settled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let disposition_typ :
      (ctx, [ `DashboardGateSummaryAttemptDisposition ]) Schema.abstract_typ =
    Schema.union "DashboardGateSummaryAttemptDisposition"
  in
  let disp_as_ready = Schema.add_type disposition_typ disp_ready_typ in
  let disp_as_in_flight = Schema.add_type disposition_typ disp_in_flight_typ in
  let disp_as_identity_unbound =
    Schema.add_type disposition_typ disp_identity_unbound_typ
  in
  let disp_as_persistence_uncertain =
    Schema.add_type disposition_typ disp_persistence_uncertain_typ
  in
  let disp_as_pre_worker_unavailable =
    Schema.add_type disposition_typ disp_pre_worker_unavailable_typ
  in
  let disp_as_settled = Schema.add_type disposition_typ disp_settled_typ in
  let wrap_disposition = function
    | Rules_types.Summary_attempt_ready -> disp_as_ready ()
    | Rules_types.Summary_attempt_in_flight -> disp_as_in_flight ()
    | Rules_types.Summary_attempt_identity_unbound -> disp_as_identity_unbound ()
    | Rules_types.Summary_attempt_persistence_uncertain ->
      disp_as_persistence_uncertain ()
    | Rules_types.Summary_attempt_pre_worker_unavailable blocked ->
      disp_as_pre_worker_unavailable blocked
    | Rules_types.Summary_attempt_settled -> disp_as_settled ()
  in

  (* Approval origin *)
  let origin_admitted_source_typ =
    Schema.obj "DashboardGateOriginAdmittedSource"
      ~fields:
        [ Schema.field "snapshotRef"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Origin.admitted_source) -> s.snapshot_ref)
        ; Schema.field "admittedRevision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Origin.admitted_source) ->
              Int64.to_string s.admitted_revision)
        ; Schema.field "boardPostId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Origin.admitted_source) -> s.board_post_id)
        ]
  in
  let origin_direct_operation_typ =
    Schema.obj "DashboardGateOriginDirectOperation"
      ~fields:
        [ Schema.field "operationId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (op_id : Keeper_operation_id.t) ->
              Keeper_operation_id.to_string op_id)
        ]
  in
  let origin_admitted_sources_typ =
    Schema.obj "DashboardGateOriginAdmittedSources"
      ~fields:
        [ Schema.field "sources"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null origin_admitted_source_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (sources : Origin.admitted_source list) -> sources)
        ]
  in
  let origin_no_admitted_source_typ =
    Schema.obj "DashboardGateOriginNoAdmittedSource"
      ~fields:
        [ Schema.field "noAdmittedSource"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let origin_source_typ :
      (ctx, [ `DashboardGateOriginSource ]) Schema.abstract_typ =
    Schema.union "DashboardGateOriginSource"
  in
  let origin_as_direct =
    Schema.add_type origin_source_typ origin_direct_operation_typ
  in
  let origin_as_admitted =
    Schema.add_type origin_source_typ origin_admitted_sources_typ
  in
  let origin_as_none =
    Schema.add_type origin_source_typ origin_no_admitted_source_typ
  in
  let approval_origin_typ =
    Schema.obj "DashboardGateApprovalOrigin"
      ~fields:
        [ Schema.field "source"
            ~typ:(Schema.non_null origin_source_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (o : Origin.t) ->
              match o.source with
              | Origin.Direct_operation op_id -> origin_as_direct op_id
              | Origin.Admitted_sources sources -> origin_as_admitted sources
              | Origin.No_admitted_source -> origin_as_none ())
        ; Schema.field "turnRef"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (o : Origin.t) ->
              Option.map Ids.Turn_ref.to_string o.turn_ref)
        ]
  in

  (* Continuation channel *)
  let channel_dashboard_typ =
    Schema.obj "DashboardGateChannelDashboard"
      ~fields:
        [ Schema.field "dashboardThreadId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (thread_id : string) -> thread_id)
        ]
  in
  let channel_discord_typ =
    Schema.obj "DashboardGateChannelDiscord"
      ~fields:
        [ Schema.field "guildId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.guild_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.channel_id)
        ; Schema.field "parentChannelId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.parent_channel_id)
        ; Schema.field "threadId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.thread_id)
        ; Schema.field "replyToMessageId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.reply_to_message_id)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : discord_channel) -> c.user_id)
        ]
  in
  let channel_slack_typ =
    Schema.obj "DashboardGateChannelSlack"
      ~fields:
        [ Schema.field "teamId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.team_id)
        ; Schema.field "channelId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.channel_id)
        ; Schema.field "threadTs"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.thread_ts)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.user_id)
        ; Schema.field "senderTeamId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.sender_team_id)
        ; Schema.field "directMessagesTeamId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : slack_channel) -> c.direct_messages_team_id)
        ]
  in
  let channel_telegram_typ =
    Schema.obj "DashboardGateChannelTelegram"
      ~fields:
        [ Schema.field "botUserId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.bot_user_id)
        ; Schema.field "chatId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.chat_id)
        ; Schema.field "directMessagesTopicId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.direct_messages_topic_id)
        ; Schema.field "messageThreadId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.message_thread_id)
        ; Schema.field "telegramReplyToMessageId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.reply_to_message_id)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : telegram_channel) -> c.user_id)
        ]
  in
  let channel_imessage_typ =
    Schema.obj "DashboardGateChannelImessage"
      ~fields:
        [ Schema.field "chatIdentifier"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : imessage_channel) -> c.chat_identifier)
        ; Schema.field "chatGuid"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : imessage_channel) -> c.chat_guid)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : imessage_channel) -> c.user_id)
        ]
  in
  let channel_gate_typ =
    Schema.obj "DashboardGateChannelGate"
      ~fields:
        [ Schema.field "channel"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : gate_channel) -> c.channel)
        ; Schema.field "workspaceId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : gate_channel) -> c.workspace_id)
        ; Schema.field "conversationId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (c : gate_channel) -> c.conversation_id)
        ; Schema.field "userId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (c : gate_channel) -> c.user_id)
        ]
  in
  let channel_keeper_typ =
    Schema.obj "DashboardGateChannelKeeper"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (keeper_name : string) -> keeper_name)
        ; Graphql_node_ref.keeper_field keeper Option.some
        ]
  in
  let channel_unrouted_typ =
    Schema.obj "DashboardGateChannelUnrouted"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let continuation_channel_typ :
      (ctx, [ `DashboardGateContinuationChannel ]) Schema.abstract_typ =
    Schema.union "DashboardGateContinuationChannel"
  in
  let ch_as_dashboard =
    Schema.add_type continuation_channel_typ channel_dashboard_typ
  in
  let ch_as_discord =
    Schema.add_type continuation_channel_typ channel_discord_typ
  in
  let ch_as_slack =
    Schema.add_type continuation_channel_typ channel_slack_typ
  in
  let ch_as_telegram =
    Schema.add_type continuation_channel_typ channel_telegram_typ
  in
  let ch_as_imessage =
    Schema.add_type continuation_channel_typ channel_imessage_typ
  in
  let ch_as_gate =
    Schema.add_type continuation_channel_typ channel_gate_typ
  in
  let ch_as_keeper =
    Schema.add_type continuation_channel_typ channel_keeper_typ
  in
  let ch_as_unrouted =
    Schema.add_type continuation_channel_typ channel_unrouted_typ
  in
  let wrap_channel = function
    | Channel.Dashboard { thread_id } -> ch_as_dashboard thread_id
    | Channel.Discord
        { guild_id
        ; channel_id
        ; parent_channel_id
        ; thread_id
        ; reply_to_message_id
        ; user_id
        } ->
      ch_as_discord
        { guild_id
        ; channel_id
        ; parent_channel_id
        ; thread_id
        ; reply_to_message_id
        ; user_id
        }
    | Channel.Slack
        { team_id
        ; channel_id
        ; thread_ts
        ; user_id
        ; sender_team_id
        ; direct_messages_team_id
        ; registration = _
        } ->
      ch_as_slack
        { team_id
        ; channel_id
        ; thread_ts
        ; user_id
        ; sender_team_id
        ; direct_messages_team_id
        }
    | Channel.Telegram
        { bot_user_id
        ; chat_id
        ; direct_messages_topic_id
        ; message_thread_id
        ; reply_to_message_id
        ; user_id
        } ->
      ch_as_telegram
        { bot_user_id = Int64.to_string bot_user_id
        ; chat_id = Int64.to_string chat_id
        ; direct_messages_topic_id =
            Option.map Int64.to_string direct_messages_topic_id
        ; message_thread_id
        ; reply_to_message_id
        ; user_id = Int64.to_string user_id
        }
    | Channel.Imessage { chat_identifier; chat_guid; user_id } ->
      ch_as_imessage { chat_identifier; chat_guid; user_id }
    | Channel.Gate { channel; workspace_id; conversation_id; user_id } ->
      ch_as_gate { channel; workspace_id; conversation_id; user_id }
    | Channel.Keeper { keeper_name } -> ch_as_keeper keeper_name
    | Channel.Unrouted { reason } -> ch_as_unrouted reason
  in

  (* Why a patch's tool cable left the call to a person *)
  let handover_patches_unread_typ =
    Schema.obj "DashboardGateCableHandoverPatchesUnread"
      ~fields:
        [ Schema.field "patchesUnread"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ () -> true)
        ]
  in
  let handover_judge_asks_typ =
    Schema.obj "DashboardGateCableHandoverJudgeAsks"
      ~fields:
        [ Schema.field "patchId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (asks : judge_asks) -> asks.patch_id)
        ; Schema.field "judgeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (asks : judge_asks) -> asks.judge_id)
        ; Schema.field "note"
            ~doc:"What the patch's judge wrote to the person, in its own words."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (asks : judge_asks) -> asks.note)
        ]
  in
  let cable_handover_typ : (ctx, [ `DashboardGateCableHandover ]) Schema.abstract_typ =
    Schema.union "DashboardGateCableHandover"
  in
  let handover_as_patches_unread =
    Schema.add_type cable_handover_typ handover_patches_unread_typ
  in
  let handover_as_judge_asks =
    Schema.add_type cable_handover_typ handover_judge_asks_typ
  in
  let wrap_cable_handover = function
    | Rules_types.Patches_unread -> handover_as_patches_unread ()
    | Rules_types.Judge_asks { patch_id; judge_id; note } ->
      handover_as_judge_asks { patch_id; judge_id; note }
  in

  (* Pending approval queue *)
  let pending_approval_typ =
    Schema.obj "DashboardGatePendingApproval"
      ~fields:
        [ Schema.field "approvalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.id)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.keeper_name)
        ; Graphql_node_ref.keeper_field keeper
            (fun (p : pending_item) -> Some p.entry.keeper_name)
        ; Schema.field "toolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.tool_name)
        ; Schema.field "heldTool"
            ~doc:
              "When toolName is a review that holds another tool's call, that tool."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Keeper_gate_types.held_tool ~operation:p.entry.tool_name
                ~input:p.entry.input)
        ; Schema.field "inputHash"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.input_hash)
        ; Schema.field "sequence"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.sequence)
        ; Schema.field "requestedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.requested_at)
        ; Schema.field "waitingSec"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.waiting_sec)
        ; Schema.field "turnId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.turn_id)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.task_id)
        ; Schema.field "goalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.goal_id)
        ; Schema.field "cableHandover"
            ~doc:
              "Set when a patch's tool cable left this call to a person. Then the \
               Auto Judge does not answer it, whatever the mode is."
            ~typ:cable_handover_typ
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Option.map wrap_cable_handover p.entry.cable_handover)
        ; Schema.field "origin"
            ~typ:(Schema.non_null approval_origin_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.entry.origin)
        ; Schema.field "continuationChannel"
            ~typ:(Schema.non_null continuation_channel_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              wrap_channel p.entry.continuation_channel)
        ; Schema.field "inputJson"
            ~doc:"The whole input, with its secret values masked."
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Yojson.Safe.to_string (Lazy.force p.shown_input).input)
        ; Schema.field "inputMasked"
            ~doc:"Whether inputJson differs from the input of the call."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> (Lazy.force p.shown_input).masked)
        ; Schema.field "originalInputJson"
            ~doc:
              "The input of the call as it is. Null when nothing is masked, and for \
               a caller that may not decide the request."
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Option.map Yojson.Safe.to_string (Lazy.force p.shown_input).original)
        ; Schema.field "inputPreview"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Keeper_approval_queue_projection.input_preview_of_json
                (Lazy.force p.shown_input).input)
        ; Schema.field "summaryStatus"
            ~typ:(Schema.non_null summary_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              wrap_summary_status p.entry.summary_status)
        ; Schema.field "exactAttempt"
            ~typ:(Schema.non_null exact_attempt_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              wrap_exact_attempt p.entry.exact_attempt)
        ; Schema.field "summaryAttemptDisposition"
            ~typ:(Schema.non_null disposition_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              wrap_disposition p.entry.summary_attempt_disposition)
        ; Schema.field "phase"
            ~typ:(Schema.non_null queue_phase_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Rules_types.phase_of_summary_attempt
                ~disposition:p.entry.summary_attempt_disposition
                ~exact_attempt:p.entry.exact_attempt
                ~summary_status:p.entry.summary_status)
        ; Schema.field "waitsForPerson"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) -> p.waits_for_person)
        ; Schema.field "pushedToOperator"
            ~doc:
              "Whether the server pushes this row to the browsers of the \
               operator's Admin accounts: a row that waits for a person, of \
               the operator's own Keeper. Null when it cannot say whose \
               Keeper asks."
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (p : pending_item) ->
              Result.to_option
                (Operator_wait_push.pushed
                   (Operator_wait_push.Gate_request
                      { keeper_name = p.entry.keeper_name
                      ; waits_for_person = p.waits_for_person
                      })))
        ]
  in
  let approval_queue_ready_typ =
    Schema.obj "DashboardGateApprovalQueueReady"
      ~fields:
        [ Schema.field "items"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null pending_approval_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (items : pending_item list) -> items)
        ]
  in
  let approval_queue_unavailable_typ =
    Schema.obj "DashboardGateApprovalQueueUnavailable"
      ~fields:
        [ Schema.field "code"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : queue_unavailable) -> u.code)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : queue_unavailable) -> u.title)
        ; Schema.field "operatorDetail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : queue_unavailable) -> u.operator_detail)
        ; Schema.field "severity"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : queue_unavailable) -> u.severity)
        ; Schema.field "icon"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : queue_unavailable) -> u.icon)
        ]
  in
  let approval_queue_result_typ :
      (ctx, [ `DashboardGateApprovalQueueResult ]) Schema.abstract_typ =
    Schema.union "DashboardGateApprovalQueueResult"
  in
  let queue_as_ready =
    Schema.add_type approval_queue_result_typ approval_queue_ready_typ
  in
  let queue_as_unavailable =
    Schema.add_type approval_queue_result_typ approval_queue_unavailable_typ
  in

  (* Recent resolved history *)
  let resolved_page_typ =
    Schema.obj "DashboardGateResolvedPage"
      ~fields:
        [ Schema.field "returned"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.returned)
        ; Schema.field "matched"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.matched)
        ; Schema.field "limit"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.limit)
        ; Schema.field "windowMinutes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.window_minutes)
        ; Schema.field "truncated"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.truncated)
        ; Schema.field "scanExhausted"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (p : resolved_page) -> p.scan_exhausted)
        ]
  in
  let resolved_approval_typ =
    Schema.obj "DashboardGateResolvedApproval"
      ~fields:
        [ Schema.field "approvalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.approval_id)
        ; Schema.field "event"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.event)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.keeper_name)
        ; Graphql_node_ref.keeper_field keeper
            (fun (r : resolved_approval) -> Some r.keeper_name)
        ; Schema.field "toolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.tool_name)
        ; Schema.field "heldTool"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.held_tool)
        ; Schema.field "decision"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.decision)
        ; Schema.field "decisionKind"
            ~typ:(Schema.non_null decision_kind_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.decision_kind)
        ; Schema.field "decisionReason"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.decision_reason)
        ; Schema.field "resolvedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.resolved_at)
        ; Schema.field "turnId"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.turn_id)
        ; Schema.field "taskId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.task_id)
        ; Schema.field "goalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.goal_id)
        ; Schema.field "actor"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.actor)
        ; Schema.field "decisionSource"
            ~typ:(Schema.non_null decision_source_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) -> r.decision_source)
        ; Schema.field "summaryStatus"
            ~typ:(Schema.non_null summary_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) ->
              wrap_summary_status r.summary_status)
        ; Schema.field "exactAttempt"
            ~typ:(Schema.non_null exact_attempt_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_approval) ->
              wrap_exact_attempt r.exact_attempt)
        ]
  in
  let recent_resolved_ready_typ =
    Schema.obj "DashboardGateRecentResolvedReady"
      ~fields:
        [ Schema.field "items"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null resolved_approval_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_ready) -> r.items)
        ; Schema.field "page"
            ~typ:(Schema.non_null resolved_page_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : resolved_ready) -> r.page)
        ]
  in
  let recent_resolved_unavailable_typ =
    Schema.obj "DashboardGateRecentResolvedUnavailable"
      ~fields:
        [ Schema.field "stage"
            ~typ:(Schema.non_null audit_read_stage_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (u : resolved_unavailable) -> u.stage)
        ; Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : resolved_unavailable) -> u.error)
        ]
  in
  let recent_resolved_result_typ :
      (ctx, [ `DashboardGateRecentResolvedResult ]) Schema.abstract_typ =
    Schema.union "DashboardGateRecentResolvedResult"
  in
  let resolved_as_ready =
    Schema.add_type recent_resolved_result_typ recent_resolved_ready_typ
  in
  let resolved_as_unavailable =
    Schema.add_type recent_resolved_result_typ recent_resolved_unavailable_typ
  in

  (* Approval rules *)
  let approval_rule_typ =
    Schema.obj "DashboardGateApprovalRule"
      ~fields:
        [ Schema.field "ruleId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.id)
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.keeper_name)
        ; Graphql_node_ref.keeper_field keeper
            (fun (r : Rules_types.approval_rule) -> Some r.keeper_name)
        ; Schema.field "toolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.tool_name)
        ; Schema.field "requestFingerprint"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) ->
              r.request_fingerprint)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.created_at)
        ; Schema.field "createdBy"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.created_by)
        ; Schema.field "sourceApprovalId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) ->
              r.source_approval_id)
        ; Schema.field "expiresAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (r : Rules_types.approval_rule) -> r.expires_at)
        ]
  in
  let approval_rules_ready_typ =
    Schema.obj "DashboardGateApprovalRulesReady"
      ~fields:
        [ Schema.field "rules"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null approval_rule_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (rules : Rules_types.approval_rule list) -> rules)
        ]
  in
  let approval_rules_unavailable_typ =
    Schema.obj "DashboardGateApprovalRulesUnavailable"
      ~fields:
        [ Schema.field "error"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (error : string) -> error)
        ]
  in
  let approval_rules_result_typ :
      (ctx, [ `DashboardGateApprovalRulesResult ]) Schema.abstract_typ =
    Schema.union "DashboardGateApprovalRulesResult"
  in
  let rules_as_ready =
    Schema.add_type approval_rules_result_typ approval_rules_ready_typ
  in
  let rules_as_unavailable =
    Schema.add_type approval_rules_result_typ approval_rules_unavailable_typ
  in

  (* HITL status *)
  let mode_ready_typ =
    Schema.obj "DashboardGateModeReady"
      ~fields:
        [ Schema.field "mode"
            ~typ:(Schema.non_null gate_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_ready) -> m.mode)
        ; Schema.field "configured"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_ready) -> m.configured)
        ]
  in
  let mode_unavailable_typ =
    Schema.obj "DashboardGateModeUnavailable"
      ~fields:
        [ Schema.field "mode"
            ~typ:(Schema.non_null gate_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.mode)
        ; Schema.field "configured"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.configured)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.read_error)
        ]
  in
  let mode_invalid_typ =
    Schema.obj "DashboardGateModeInvalid"
      ~fields:
        [ Schema.field "mode"
            ~typ:(Schema.non_null gate_mode_enum)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.mode)
        ; Schema.field "configured"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.configured)
        ; Schema.field "readError"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (m : mode_error) -> m.read_error)
        ]
  in
  let mode_status_typ :
      (ctx, [ `DashboardGateModeStatus ]) Schema.abstract_typ =
    Schema.union "DashboardGateModeStatus"
  in
  let mode_as_ready = Schema.add_type mode_status_typ mode_ready_typ in
  let mode_as_unavailable = Schema.add_type mode_status_typ mode_unavailable_typ in
  let mode_as_invalid = Schema.add_type mode_status_typ mode_invalid_typ in
  let wrap_mode_status = function
    | Mode_ready m -> mode_as_ready m
    | Mode_unavailable m -> mode_as_unavailable m
    | Mode_invalid m -> mode_as_invalid m
  in
  let judge_lane_available_typ =
    Schema.obj "DashboardGateJudgeLaneAvailable"
      ~fields:
        [ Schema.field "laneId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : judge_lane_available) -> j.lane_id)
        ; Schema.field "slots"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (j : judge_lane_available) -> j.slots)
        ]
  in
  let judge_lane_unavailable_typ =
    Schema.obj "DashboardGateJudgeLaneUnavailable"
      ~fields:
        [ Schema.field "laneId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : judge_lane_unavailable) -> j.lane_id)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (j : judge_lane_unavailable) -> j.reason)
        ]
  in
  let judge_lane_typ :
      (ctx, [ `DashboardGateJudgeLane ]) Schema.abstract_typ =
    Schema.union "DashboardGateJudgeLane"
  in
  let lane_as_available =
    Schema.add_type judge_lane_typ judge_lane_available_typ
  in
  let lane_as_unavailable =
    Schema.add_type judge_lane_typ judge_lane_unavailable_typ
  in
  let hitl_status_typ =
    Schema.obj "DashboardGateHitlStatus"
      ~fields:
        [ Schema.field "gateMode"
            ~typ:(Schema.non_null mode_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : hitl_status) -> wrap_mode_status h.gate_mode)
        ; Schema.field "externalGateMode"
            ~typ:(Schema.non_null mode_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : hitl_status) ->
              wrap_mode_status h.external_gate_mode)
        ; Schema.field "judgeLane"
            ~typ:(Schema.non_null judge_lane_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : hitl_status) ->
              match h.judge_lane with
              | Judge_lane_available a -> lane_as_available a
              | Judge_lane_unavailable u -> lane_as_unavailable u)
        ]
  in

  (* Top-level DashboardGate *)
  let dashboard_gate_typ =
    Schema.obj "DashboardGate"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) -> g.generated_at)
        ; Schema.field "note"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) -> g.note)
        ; Schema.field "approvalQueue"
            ~typ:(Schema.non_null approval_queue_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) ->
              match g.approval_queue with
              | Queue_ready items -> queue_as_ready items
              | Queue_unavailable u -> queue_as_unavailable u)
        ; Schema.field "recentResolved"
            ~typ:(Schema.non_null recent_resolved_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) ->
              match g.recent_resolved with
              | Resolved_ready r -> resolved_as_ready r
              | Resolved_unavailable u -> resolved_as_unavailable u)
        ; Schema.field "approvalRules"
            ~typ:(Schema.non_null approval_rules_result_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) ->
              match g.approval_rules with
              | Rules_ready rules -> rules_as_ready rules
              | Rules_unavailable err -> rules_as_unavailable err)
        ; Schema.field "hitl"
            ~typ:(Schema.non_null hitl_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (g : gate_snapshot) -> g.hitl)
        ]
  in

  let dashboard_gate_field =
    Schema.io_field "dashboardGate"
      ~typ:(Schema.non_null dashboard_gate_typ)
      ~args:
        Arg.
          [ arg "force" ~typ:bool
          ; arg "limit" ~typ:int
          ; arg "windowMinutes" ~typ:int
          ]
      ~resolve:(fun info () force limit window_minutes ->
        let* auth =
          authorize info.Schema.ctx ~parent:"Query" ~field:"dashboardGate"
        in
        let force = Option.value force ~default:false in
        let limit = resolve_limit limit in
        let window_minutes = resolve_window_minutes window_minutes in
        Ok (read_snapshot auth ~limit ~window_minutes ~force))
  in
  [ dashboard_gate_field ]
;;
