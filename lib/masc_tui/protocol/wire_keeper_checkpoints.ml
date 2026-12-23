open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_checkpoints_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/checkpoints" (percent_encode keeper)

let keeper_checkpoints_read_path ~keeper =
  Keeper_checkpoints_graphql_query.get_path ~keeper:(String.trim keeper)

type checkpoint_summary = {
  snapshot_id : string;
  source_kind : string;
  is_current : bool;
  status : string;
  created_at : float option;
  message_count : int option;
  system_prompt_present : bool option;
  latest_preview : string option;
  size_bytes : int option;
  error_kind : string option;
  error_detail : string option;
}

type keeper_checkpoints_inventory = {
  keeper : string;
  trace_id : string;
  current_status : string;
  current : checkpoint_summary option;
  current_error_kind : string option;
  current_error_detail : string option;
  history : checkpoint_summary list;
  history_errors : checkpoint_summary list;
}

type checkpoint_purge_report = {
  messages_before : int;
  messages_after : int;
  bytes_before : int;
  bytes_after : int;
  bytes_removed : int;
  reasoning_blocks_stripped : int;
  tool_results_cleared : int;
  messages_dropped_at_structural_break : int;
}

type checkpoint_purge_result = {
  action : string;
  keeper : string;
  trace_id : string;
  apply_allowed : bool;
  applied : bool;
  backup_path : string option;
  report : checkpoint_purge_report;
  warnings : string list;
  inventory : keeper_checkpoints_inventory option;
}

type checkpoint_delete_result = {
  deleted : string list;
  missing : string list;
  refused : string list;
  failed : string list;
  inventory : keeper_checkpoints_inventory option;
}

let string_or_json_opt json key =
  match member key json with
  | `Null -> None
  | `String s ->
      let t = String.trim s in
      if String.equal t "" then None else Some t
  | other -> Some (Yojson.Safe.to_string other)

let decode_checkpoint_summary json =
  let* snapshot_id = required_nonblank_string json "snapshot_id" in
  let* source_kind_opt = optional_nonblank_string json "source_kind" in
  let source_kind = Option.value ~default:"unknown" source_kind_opt in
  let* is_current_opt = optional_bool_field json "is_current" in
  let is_current = Option.value ~default:false is_current_opt in
  let* status_opt = optional_nonblank_string json "status" in
  let status = Option.value ~default:"unknown" status_opt in
  let* created_at = optional_finite_float json "created_at" in
  let* message_count = optional_int_field json "message_count" in
  let* system_prompt_present = optional_bool_field json "system_prompt_present" in
  let* latest_preview = optional_nonblank_string json "latest_preview" in
  let* file_stat = optional_object_field json "file_stat" in
  let* size_bytes =
    match file_stat with
    | Some st -> optional_int_field st "size_bytes"
    | None -> Ok None
  in
  let* error_kind = optional_nonblank_string json "error_kind" in
  let error_detail = string_or_json_opt json "error_detail" in
  Ok
    {
      snapshot_id;
      source_kind;
      is_current;
      status;
      created_at;
      message_count;
      system_prompt_present;
      latest_preview;
      size_bytes;
      error_kind;
      error_detail;
    }

let decode_keeper_checkpoints_inventory json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id_opt = optional_nonblank_string body "trace_id" in
  let trace_id = Option.value ~default:"" trace_id_opt in
  let* current_status_opt = optional_nonblank_string body "current_status" in
  let current_status = Option.value ~default:"missing" current_status_opt in
  let* current_obj = optional_object_field body "current" in
  let* current =
    match current_obj with
    | None -> Ok None
    | Some c -> Result.map Option.some (decode_checkpoint_summary c)
  in
  let* cur_err = optional_object_field body "current_error" in
  let current_error_kind, current_error_detail =
    match cur_err with
    | None -> (None, None)
    | Some e ->
        let k =
          match optional_nonblank_string e "kind" with
          | Ok v -> v
          | Error _ -> None
        in
        let d = string_or_json_opt e "detail" in
        (k, d)
  in
  let* raw_hist = optional_list_field body "history" in
  let* history = decode_list "history" decode_checkpoint_summary raw_hist in
  let* raw_errs = optional_list_field body "history_errors" in
  let* history_errors =
    decode_list "history_errors" decode_checkpoint_summary raw_errs
  in
  Ok
    {
      keeper;
      trace_id;
      current_status;
      current;
      current_error_kind;
      current_error_detail;
      history;
      history_errors;
    }

(* The names a checkpoint row shows, as the route spelled them. *)
let checkpoint_source_kind_token :
    Keeper_checkpoints_graphql_t.source_kind -> string = function
  | Agent_core_current -> "agent_core_current"
  | Agent_core_history -> "agent_core_history"

let checkpoint_status_token : Keeper_checkpoints_graphql_t.status -> string =
  function
  | Available -> "available"
  | Missing -> "missing"
  | Unavailable -> "unavailable"

let checkpoint_error_kind_token :
    Keeper_checkpoints_graphql_t.error_kind -> string = function
  | Kind_not_found -> "not_found"
  | Kind_superseded_version -> "superseded_version"
  | Kind_store_error -> "store_error"
  | Kind_parse_error -> "parse_error"
  | Kind_io_error -> "io_error"
  | Kind_agent_core_error -> "agent_core_error"
  | Kind_objects_invalid -> "objects_invalid"

let decode_checkpoint_wire_summary (s : Keeper_checkpoints_graphql_t.summary) =
  let* snapshot_id =
    required_text ~what:"keeperCheckpoints snapshotId" s.snapshot_id
  in
  let* message_count =
    nonnegative ~what:"keeperCheckpoints messageCount" s.message_count
  in
  let* size_bytes =
    match s.size_bytes with
    | None -> Ok None
    | Some n ->
        Result.map Option.some (nonnegative ~what:"keeperCheckpoints sizeBytes" n)
  in
  Ok
    {
      snapshot_id;
      source_kind = checkpoint_source_kind_token s.source_kind;
      is_current =
        (match s.source_kind with
        | Agent_core_current -> true
        | Agent_core_history -> false);
      status = checkpoint_status_token Keeper_checkpoints_graphql_t.Available;
      created_at = Some s.created_at;
      message_count = Some message_count;
      system_prompt_present = Some s.system_prompt_present;
      latest_preview = Option.bind s.latest_preview nonblank_text;
      size_bytes;
      error_kind = None;
      error_detail = None;
    }

let decode_checkpoint_wire_failure (f : Keeper_checkpoints_graphql_t.failure) =
  let* snapshot_id =
    required_text ~what:"keeperCheckpoints historyErrors snapshotId"
      f.snapshot_id
  in
  let* size_bytes =
    match f.size_bytes with
    | None -> Ok None
    | Some n ->
        Result.map Option.some
          (nonnegative ~what:"keeperCheckpoints historyErrors sizeBytes" n)
  in
  Ok
    {
      snapshot_id;
      source_kind =
        checkpoint_source_kind_token Keeper_checkpoints_graphql_t.Agent_core_history;
      is_current = false;
      status = checkpoint_status_token f.error.status;
      created_at = None;
      message_count = None;
      system_prompt_present = None;
      latest_preview = None;
      size_bytes;
      error_kind = Some (checkpoint_error_kind_token f.error.kind);
      error_detail = Option.bind f.error.detail nonblank_text;
    }

let decode_keeper_checkpoints json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_checkpoints_graphql_t.query_root) =
    try
      Ok
        (Keeper_checkpoints_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper checkpoints GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper checkpoints GraphQL JSON error: " ^ msg)
  in
  let inventory = root.keeper_checkpoints in
  let* keeper = required_text ~what:"keeperCheckpoints keeper" inventory.keeper in
  let* current =
    match inventory.current with
    | None -> Ok None
    | Some c -> Result.map Option.some (decode_checkpoint_wire_summary c)
  in
  let* history =
    decode_list "history" decode_checkpoint_wire_summary inventory.history
  in
  let* history_errors =
    decode_list "historyErrors" decode_checkpoint_wire_failure
      inventory.history_errors
  in
  Ok
    {
      keeper;
      trace_id = String.trim inventory.trace_id;
      current_status = checkpoint_status_token inventory.current_status;
      current;
      current_error_kind =
        Option.map
          (fun (e : Keeper_checkpoints_graphql_t.load_error) ->
            checkpoint_error_kind_token e.kind)
          inventory.current_error;
      current_error_detail =
        Option.bind inventory.current_error
          (fun (e : Keeper_checkpoints_graphql_t.load_error) ->
            Option.bind e.detail nonblank_text);
      history;
      history_errors;
    }

let decode_checkpoint_purge_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* action_opt = optional_nonblank_string body "action" in
  let action = Option.value ~default:"preview_purge" action_opt in
  let* keeper = required_nonblank_string body "keeper" in
  let* trace_id_opt = optional_nonblank_string body "trace_id" in
  let trace_id = Option.value ~default:"" trace_id_opt in
  let* apply_allowed_opt = optional_bool_field body "apply_allowed" in
  let apply_allowed = Option.value ~default:false apply_allowed_opt in
  let* applied_opt = optional_bool_field body "applied" in
  let applied = Option.value ~default:false applied_opt in
  let* backup_path = optional_nonblank_string body "backup_path" in
  let* rpt = required_object_field body "report" in
  let report =
    {
      messages_before = int_or_0_kc rpt "messages_before";
      messages_after = int_or_0_kc rpt "messages_after";
      bytes_before = int_or_0_kc rpt "bytes_before";
      bytes_after = int_or_0_kc rpt "bytes_after";
      bytes_removed = int_or_0_kc rpt "bytes_removed";
      reasoning_blocks_stripped = int_or_0_kc rpt "reasoning_blocks_stripped";
      tool_results_cleared = int_or_0_kc rpt "tool_results_cleared";
      messages_dropped_at_structural_break =
        int_or_0_kc rpt "messages_dropped_at_structural_break";
    }
  in
  let* warnings = optional_string_list body "warnings" in
  let* inv_obj = optional_object_field body "inventory" in
  let inventory =
    match inv_obj with
    | None -> None
    | Some inv -> (
        match decode_keeper_checkpoints_inventory inv with
        | Ok i -> Some i
        | Error _ -> None)
  in
  Ok
    {
      action;
      keeper;
      trace_id;
      apply_allowed;
      applied;
      backup_path;
      report;
      warnings;
      inventory;
    }

let decode_checkpoint_delete_result json =
  let* _, body = unwrap_v2_or_raw json in
  let* deleted = optional_string_list body "deleted_snapshot_ids" in
  let* missing = optional_string_list body "missing_snapshot_ids" in
  let* refused = optional_string_list body "refused_snapshot_ids" in
  let* failed = optional_string_list body "failed_snapshot_ids" in
  let* inv_obj = optional_object_field body "inventory" in
  let inventory =
    match inv_obj with
    | None -> None
    | Some inv -> (
        match decode_keeper_checkpoints_inventory inv with
        | Ok i -> Some i
        | Error _ -> None)
  in
  Ok { deleted; missing; refused; failed; inventory }

let encode_checkpoint_purge_body ~apply =
  `Assoc [ ("action", `String (if apply then "apply_purge" else "preview_purge")) ]

let encode_checkpoint_delete_history_body ~snapshot_ids =
  `Assoc
    [
      ("action", `String "delete_history");
      ("snapshot_ids", `List (List.map (fun s -> `String s) snapshot_ids));
    ]
