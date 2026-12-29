(** MASC Telemetry - event tracking and analytics on date-split JSONL. *)


(** Config type alias *)
type config = Workspace_utils.config

(** Tool-call error classification labels. *)
type error_kind = Error_kind of string

let error_kind_of_string value =
  let trimmed = String.trim value in
  if String.equal trimmed "" then None else Some (Error_kind trimmed)

let error_kind_to_string (Error_kind value) = value
let error_kind_to_yojson kind = `String (error_kind_to_string kind)

let error_kind_of_yojson = function
  | `String value ->
      (match error_kind_of_string value with
       | Some kind -> Ok kind
       | None -> Error "Telemetry_eio.error_kind: blank label")
  | json ->
      Error
        (Printf.sprintf "Telemetry_eio.error_kind: expected string, got %s"
           (Yojson.Safe.to_string json))

let pp_error_kind fmt kind =
  Format.pp_print_string fmt (error_kind_to_string kind)

(** Telemetry event types *)
type event =
  | Agent_session_bound of { agent_id: string; capabilities: string list }
  | Task_started of { task_id: string; agent_id: string }
  | Task_completed of { task_id: string; duration_ms: int option [@default None]; success: bool }
  | Error_occurred of { code: string; message: string; context: string }
  | Tool_called of {
      tool_name: string;
      disposition: Tool_measurement.disposition;
      duration_ms: int;
      agent_id: string option [@default None];
      source: string option [@default None];
      session_id: string option [@default None];
      operation_id: string option [@default None];
      worker_run_id: string option [@default None];
      (* Canonical join key, minted once at the dispatch boundary.
         The tool_calls row for the same execution carries the identical
         value, so a consumer reading both streams can tell one physical
         call reported twice from two calls. [None] on lanes that write no
         tool_calls row — nothing there is a duplicate to begin with. *)
      execution_id: string option [@default None];
      error_kind: error_kind option [@default None];
      error_message: string option [@default None];
      exit_code: int option [@default None];
      stderr_excerpt: string option [@default None];
      (* Typed failure classification preserved alongside [disposition].
         [Failed] without a [failure_class] is now an
         observable gap — a reader takes the class from here and never
         reconstructs it from [error_message] substrings. *)
      failure_class: Tool_result.tool_failure_class option [@default None];
    }
[@@deriving yojson, show]

(** Timestamped event record for storage *)
type event_record = {
  timestamp: float;
  event: event;
} [@@deriving yojson, show]

type tool_usage_stats = {
  count: int;
  success_count: int;
  failure_count: int;
  deferred_count: int;
  last_used_at: float option;
}

type usage_coverage =
  | Store_missing
  | Store_unreadable
  | Scanned of { skipped_rows : int; truncated : bool }

type tool_usage_summary = {
  telemetry_path: string;
  coverage: usage_coverage;
  total_calls: int;
  stats_by_tool: (string, tool_usage_stats) Hashtbl.t;
}

let empty_tool_usage_stats = {
  count = 0;
  success_count = 0;
  failure_count = 0;
  deferred_count = 0;
  last_used_at = None;
}

let update_tool_usage stats_by_tool ~tool_name ~disposition ~timestamp =
  let current =
    match Hashtbl.find_opt stats_by_tool tool_name with
    | Some stats -> stats
    | None -> empty_tool_usage_stats
  in
  let classified =
    match disposition with
    | Tool_measurement.Completed -> { current with success_count = current.success_count + 1 }
    | Tool_measurement.Deferred -> { current with deferred_count = current.deferred_count + 1 }
    | Tool_measurement.Failed -> { current with failure_count = current.failure_count + 1 }
  in
  let updated = { classified with
    count = current.count + 1;
    last_used_at =
      Some
        (match current.last_used_at with
        | Some previous -> max previous timestamp
        | None -> timestamp);
  } in
  Hashtbl.replace stats_by_tool tool_name updated

let telemetry_max_bytes () =
  let value = Env_config_runtime_services.Telemetry.max_bytes () in
  if value > 0 then Some value else None

(** Date-split store: [.masc/telemetry/YYYY-MM/DD.jsonl]. *)
let get_telemetry_store config =
  Dated_jsonl.open_store ?max_bytes:(telemetry_max_bytes ())
    (Dated_jsonl.Store.at
       (Workspace_utils.dated_store_root config)
       Dated_jsonl.Store.Root.Telemetry)

let telemetry_eio_surface = "telemetry_eio"

let observe_telemetry_drop ~count ~reason =
  Otel_metric_store.inc_counter Otel_metric_store.metric_persistence_read_drops
    ~labels:[ ("surface", telemetry_eio_surface); ("reason", reason) ] ~delta:(float_of_int count)
    ()

let report_telemetry_drop ~count ~reason ~path ~detail =
  let reason_wire = Read_drop_reason.to_wire reason in
  Safe_ops.report_persistence_read_drop
    ~on_drop:(fun () -> observe_telemetry_drop ~count ~reason:reason_wire)
    ~surface:telemetry_eio_surface ~reason ~path ~detail

type unreadable = Invalid_json | Invalid_record

let parse_entry = function
  | Dated_jsonl.Parsed json ->
      Result.map_error (fun _ -> Invalid_record) (event_record_of_yojson json)
  | Dated_jsonl.Malformed_json _ -> Error Invalid_json

let event_to_json event =
  let record = {
    timestamp = Time_compat.now ();
    event;
  } in
  event_record_to_yojson record

(** Track an event - appends to date-split telemetry store.
    Thread-safe via Dated_jsonl internal mutex. *)
let track config event : unit =
  let store = get_telemetry_store config in
  Fun.protect ~finally:(fun () ->
    Dashboard_observation_commit.written ~base_path:config.Workspace_utils.base_path
      ~scope:`Workspace `Telemetry)
    (fun () -> Dated_jsonl.append store (event_to_json event))

let recent_events store =
  let path = Dated_jsonl.base_dir store in
  let limit = 100_000 in
  match Dated_jsonl.map_recent_entries_result store (limit + 1) ~f:parse_entry with
  | Error reason ->
      report_telemetry_drop ~count:1 ~reason:Read_drop_reason.Entry_load_error ~path
        ~detail:(Dated_jsonl.read_error_to_string reason);
      Store_unreadable, []
  | Ok [] when not (Sys.file_exists path) -> Store_missing, []
  | Ok entries ->
      let truncated, entries =
        match entries with
        | _ :: rest when List.length entries > limit -> true, rest
        | [] | _ :: _ -> false, entries
      in
      let invalid_json, invalid_records, events =
        List.fold_left (fun (syntax, schema, events) -> function
          | Ok record -> syntax, schema, record :: events
          | Error Invalid_json -> syntax + 1, schema, events
          | Error Invalid_record -> syntax, schema + 1, events)
          (0, 0, []) entries
      in
      let report count reason =
        if count > 0 then
          report_telemetry_drop ~count ~reason ~path
            ~detail:(Printf.sprintf "%d unreadable telemetry rows" count)
      in
      report invalid_json Read_drop_reason.Json_syntax_error;
      report invalid_records Read_drop_reason.Invalid_payload;
      Scanned { skipped_rows = invalid_json + invalid_records; truncated }, List.rev events

let read_all_events config = snd (recent_events (get_telemetry_store config))

(* ── Tool usage summary cache ──────────────────────────────────────
   The dashboard refreshes Tool Monitor / Fleet Health / Tool Quality
   surfaces every 30 s. Each surface calls [summarize_tool_usage] on
   the same store, opening and counting every day-file. With 30
   day-files × 15 MB this becomes a hot read-side load.
   Cache TTL matches the dashboard refresh interval. *)

type tool_usage_cache_entry = {
  telemetry_path : string;
  cached_summary : tool_usage_summary;
  cached_at : float;
}

let tool_usage_cache : tool_usage_cache_entry option Atomic.t = Atomic.make None
let tool_usage_cache_ttl = 30.0  (* seconds *)

let clone_tool_usage_summary (summary : tool_usage_summary) =
  { summary with stats_by_tool = Hashtbl.copy summary.stats_by_tool }

let summarize_tool_usage config : tool_usage_summary =
  let now = Time_compat.now () in
  let store = get_telemetry_store config in
  let telemetry_path = Dated_jsonl.base_dir store in
  match Atomic.get tool_usage_cache with
  | Some entry
    when String.equal entry.telemetry_path telemetry_path
         && now >= entry.cached_at
         && now -. entry.cached_at < tool_usage_cache_ttl ->
      clone_tool_usage_summary entry.cached_summary
  | _ ->
      let coverage, records = recent_events store in
      let stats_by_tool = Hashtbl.create 32 in
      let total_calls = ref 0 in
      List.iter (fun (record : event_record) ->
        match record.event with
        | Tool_called { tool_name; disposition; _ } ->
            incr total_calls;
            update_tool_usage stats_by_tool ~tool_name ~disposition
              ~timestamp:record.timestamp
        | Agent_session_bound _ | Task_started _ | Task_completed _
        | Error_occurred _ -> ()
      ) records;
      let summary = {
        telemetry_path;
        coverage;
        total_calls = !total_calls;
        stats_by_tool;
      } in
      Atomic.set tool_usage_cache
        (Some { telemetry_path; cached_summary = summary; cached_at = now });
      clone_tool_usage_summary summary

let coverage_fields = function
  | Store_missing -> [ "usageCoverage", `String "missing" ]
  | Store_unreadable -> [ "usageCoverage", `String "unreadable" ]
  | Scanned { skipped_rows; truncated } ->
      [ "usageCoverage", `String (if skipped_rows > 0 || truncated then "partial" else "complete")
      ; "usageSkippedRows", `Int skipped_rows
      ; "usageTruncated", `Bool truncated ]

let count_field coverage n =
  match coverage with
  | Store_missing | Store_unreadable -> `Null
  | Scanned _ -> `Int n

let usage_summary_fields (summary : tool_usage_summary) =
  let available =
    match summary.coverage with
    | Store_missing | Store_unreadable -> false
    | Scanned { skipped_rows; truncated } -> skipped_rows = 0 && not truncated
  in
  [ "usageTelemetryAvailable", `Bool available
  ; "usageTelemetryPath", `String summary.telemetry_path
  ; "usageTotalCalls", count_field summary.coverage summary.total_calls ]
  @ coverage_fields summary.coverage

let tool_usage_fields summary tool_name =
  let stats =
    match Hashtbl.find_opt summary.stats_by_tool tool_name with
    | Some stats -> stats
    | None -> empty_tool_usage_stats
  in
  coverage_fields summary.coverage @ [
    ("usageCount", count_field summary.coverage stats.count);
    ("usageSuccessCount", count_field summary.coverage stats.success_count);
    ("usageFailureCount", count_field summary.coverage stats.failure_count);
    ("usageDeferredCount", count_field summary.coverage stats.deferred_count);
    ("usageLastUsedAt",
     match stats.last_used_at with
     | Some timestamp -> `Float timestamp
     | None -> `Null);
  ]

(** Convenience tracking functions *)
let track_agent_session_bound config ~agent_id ?(capabilities=[]) () =
  track config (Agent_session_bound { agent_id; capabilities })

let track_task_started config ~task_id ~agent_id =
  track config (Task_started { task_id; agent_id })

let track_task_completed ?duration_ms config ~task_id ~terminal =
  let success = Task_outcome_measurement.lifecycle_success terminal in
  track config (Task_completed { task_id; duration_ms; success })

let nonempty_error_kind_opt = function
  | Some kind -> error_kind_of_string (error_kind_to_string kind)
  | None -> None

(** #10358: persist classified tool-call failure diagnostics and
    emit paired [Error_occurred] rows for callers that provide an
    [error_kind]. All diagnostic fields are additive/nullable. *)
let track_tool_called config ~tool_name ~disposition ~duration_ms ?agent_id
    ?source ?session_id ?operation_id ?worker_run_id ?execution_id
    ?failure_class ?error_kind
    ?error_message ?exit_code ?stderr_excerpt () =
  let failure_class, error_kind, error_message, exit_code, stderr_excerpt =
    match disposition with
    | Tool_measurement.Completed | Tool_measurement.Deferred -> None, None, None, None, None
    | Tool_measurement.Failed ->
        failure_class, nonempty_error_kind_opt error_kind,
        String_util.option_trim error_message, exit_code, String_util.option_trim stderr_excerpt
  in
  track config
    (Tool_called
       {
         tool_name;
         disposition;
         duration_ms;
         agent_id;
         source;
         session_id;
         operation_id;
         worker_run_id;
         execution_id;
         error_kind;
         error_message;
         exit_code;
         stderr_excerpt;
         failure_class;
       });
  match error_kind with
    | None -> ()
    | Some kind ->
          let trimmed_kind = error_kind_to_string kind in
          let message =
            match error_message with
            | Some m -> m
            | _ ->
                Printf.sprintf "tool %s failed (%s)" tool_name
                  trimmed_kind
          in
          let context_parts =
            List.filter_map
              (fun (k, v) ->
                match v with
                | Some s when String.trim s <> "" ->
                    Some (Printf.sprintf "%s=%s" k s)
                | _ -> None)
              [
                ("tool", Some tool_name);
                ("agent", agent_id);
                ("source", source);
                ("session", session_id);
                ("op", operation_id);
              ]
          in
          let context = String.concat " " context_parts in
          track config
            (Error_occurred { code = trimmed_kind; message; context })
