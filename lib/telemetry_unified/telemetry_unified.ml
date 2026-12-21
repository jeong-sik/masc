(** Telemetry_unified — Read-only aggregation of scattered telemetry stores.

    Reads from multiple independent {!Dated_jsonl} stores, tags each record
    with a ["source"] discriminator, and returns a merged time-sorted view.

    No existing write paths are modified.  The module creates read-only
    {!Dated_jsonl} handles (no appends, no directory creation).

    Sources (paths are relative to [masc_root]):
    - [<masc_root>/keepers/<name>/metrics/]  — Per-keeper turn metrics
    - [<masc_root>/telemetry/]               — Agent lifecycle + tool call events
    - [<masc_root>/tool_calls/]              — Full I/O for keeper tool calls
    - [<masc_root>/trajectories/<keeper>/]   — Keeper trajectory tool-call rows
    - [<masc_root>/tool_usage/]              — Non-public registered tool calls
    - [<masc_root>/agent-core-events/]              — Durable AGENT_CORE native/custom events
    - [<masc_root>/keepers/<name>/execution-receipts/]
                                             — Keeper execution receipts
    - [<masc_root>/tool-metrics.sqlite3]     — Tool duration/success metrics
    @since 2.251.0 *)

type source = Telemetry_unified_source.source =
  | Keeper_metric
  | Agent_event
  | Tool_call_io
  | Trajectory_tool_call
  | Tool_usage
  | Agent_core_event
  | Execution_receipt
  | Goal_event
  | Tool_metric

let source_to_string = Telemetry_unified_source.source_to_string
let source_of_string = Telemetry_unified_source.source_of_string
let all_sources = Telemetry_unified_source.all_sources

(* Source classification, metadata, and directory discovery extracted to
   [Telemetry_unified_source_meta] (godfile decomp). *)
include Telemetry_unified_source_meta

let trajectory_tool_call_json = function
  | `Assoc fields -> (
      match List.assoc_opt "type" fields with
      | Some (`String ("trajectory_summary" | "thinking")) -> false
      | _ ->
          List.mem_assoc "tool_name" fields
          && List.mem_assoc "ts" fields)
  | _ -> false

(* ── Timestamp extraction ───────────────────────────── *)

let extract_ts (json : Yojson.Safe.t) : float =
  match json with
  | `Assoc fields ->
    let try_numeric_field name =
      match List.assoc_opt name fields with
      | Some (`Float f) -> Some f
      | Some (`Int i) -> Some (Float.of_int i)
      | _ -> None
    in
    let try_iso_field name =
      match List.assoc_opt name fields with
      | Some (`String iso) -> Masc_domain.parse_iso8601_opt iso
      | _ -> None
    in
    let rec first_some f = function
      | [] -> None
      | name :: rest -> (
          match f name with
          | Some value -> Some value
          | None -> first_some f rest)
    in
    (match first_some try_numeric_field [ "ts_unix"; "ts"; "timestamp" ] with
     | Some ts -> ts
     | None ->
       first_some try_iso_field
         [ "ts_iso"; "ts"; "recorded_at"; "ended_at"; "started_at" ]
       |> Option.value ~default:0.0)
  | _ -> 0.0

let day_string_of_unix_seconds ts = Jsonl_writer.day_key ~ts
let effective_day_window ?since_ts ?until_ts () =
  match since_ts, until_ts with
  | None, None -> None
  | _ ->
    let lower = Option.value ~default:0.0 since_ts in
    let upper =
      match until_ts with
      | Some ts -> ts
      | None -> max lower (Unix.gettimeofday ())
    in
    Some (day_string_of_unix_seconds lower, day_string_of_unix_seconds upper)

let within_requested_window ?since_ts ?until_ts (json : Yojson.Safe.t) : bool =
  match since_ts, until_ts with
  | None, None -> true
  | _ ->
    let ts = extract_ts json in
    let after_lower =
      match since_ts with
      | None -> true
      | Some lower -> ts >= lower
    in
    let before_upper =
      match until_ts with
      | None -> true
      | Some upper -> ts <= upper
    in
    after_lower && before_upper

let max_ts_opt current candidate =
  match current with
  | Some existing when existing >= candidate -> current
  | _ -> Some candidate

let latest_ts_of_entries (entries : Yojson.Safe.t list) : float option =
  List.fold_left
    (fun acc json ->
      let ts = extract_ts json in
      if ts > 0.0 then max_ts_opt acc ts else acc)
    None entries

(* How many newest rows a freshness probe scans. Rows are append-ordered by
   time, but a row can carry no usable timestamp, so the probe takes the max
   over a small window rather than trusting the newest row alone. *)
let latest_ts_probe_rows = 64

(* Projects each scanned row to its timestamp instead of returning the parsed
   rows: this runs once per store, and the summary path runs it once per
   keeper, so retaining [latest_ts_probe_rows] trees per store made the
   resident set scale with keeper count. Same value as [latest_ts_of_entries]
   over the same window.

   The summary reruns on every trajectory write, at most once a second, and
   probes every keeper's metric and receipt store each time, while a minute
   changes only a few of them (3 of 29 metric stores and 1 of 29 receipt
   stores, 2026-11-13). Re-parsing the unchanged ones was 13.6% of the
   server's sampled allocation (memprof, 1.1 GB in 50 s), so the view keeps
   each store's answer until its files change. *)
let latest_ts_view =
  Dated_jsonl.recent_view latest_ts_probe_rows ~f:(fun json ->
    let ts = extract_ts json in
    if ts > 0.0 then Some ts else None)

let store_summary_stats source location label =
  if not (Sys.file_exists (Dated_jsonl.Store.dir location)) then 0, None
  else
    match Dated_jsonl.open_store location with
    | store ->
      let count, timestamps = Dated_jsonl.count_and_read_recent_view latest_ts_view store in
      count, List.fold_left max_ts_opt None timestamps
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception exn ->
      observe_source_read_failure_exn source ~site:"store_summary_stats" exn;
      Log.Telemetry.warn "store_summary_stats: %s store open failed" label;
      0, None

let sort_newest_first entries =
  List.sort (fun a b -> Float.compare (extract_ts b) (extract_ts a)) entries

let freshness_fields ~now latest_ts =
  match latest_ts with
  | Some ts ->
    let age = max 0.0 (now -. ts) in
    [
      ("latest_ts_unix", `Float ts);
      ("latest_ts_iso", `String (Masc_domain.iso8601_of_unix_seconds ts));
      ("latest_age_s", `Float age);
    ]
  | None ->
    [ ("latest_ts_unix", `Null); ("latest_ts_iso", `Null); ("latest_age_s", `Null) ]

type source_health =
  | Health_coverage_gap of Yojson.Safe.t
  | Health_read_failed
  | Health_not_yet
  | Health_missing
  | Health_empty
  | Health_stale
  | Health_current of float option

let observe_source_health ~now ~exists ~entry_count ~latest_ts ~freshness_slo_s
    ?(optional_when_missing = false) ?(read_error = false)
    ?(producer_active = false) ?coverage_gap () =
  let state = match coverage_gap with
    | Some gap -> Health_coverage_gap gap
    | None ->
      if read_error then Health_read_failed
      else if not exists && optional_when_missing then Health_not_yet
      else if not exists then Health_missing
      else if entry_count = 0 then Health_empty
      else match latest_ts with
        | None -> Health_empty
        | Some ts ->
          let latest_age_s = max 0.0 (now -. ts) in
          if latest_age_s > freshness_slo_s && not producer_active then Health_stale
          else
            let at = Float.next_after (ts +. freshness_slo_s) infinity in
            Health_current (if producer_active || not (Float.is_finite at)
              then None else Some at)
  in
  let health, reason, deadline = match state with
    | Health_coverage_gap gap ->
      "coverage_gap", `String (Safe_ops.json_string ~default:"coverage_gap" "stale_reason" gap), None
    | Health_read_failed -> "error", `String "read_failed", None
    | Health_not_yet -> "not_yet", `String "no_entries_yet", None
    | Health_missing -> "missing", `String "store_missing", None
    | Health_empty -> "empty", `String "no_entries", None
    | Health_stale -> "stale", `String "freshness_slo_exceeded", None
    | Health_current deadline -> "ok", `Null, deadline
  in
  ["health", `String health; "stale_reason", reason], deadline, read_error

let source_optional_when_missing = function
  | Goal_event -> true
  | Keeper_metric | Agent_event | Tool_call_io | Trajectory_tool_call
  | Tool_usage | Agent_core_event | Execution_receipt | Tool_metric -> false

let coverage_gap_recovered ~latest_ts gap =
  match latest_ts, extract_ts gap with
  | Some source_ts, gap_ts
    when gap_ts > 0.0 && Float.compare source_ts gap_ts >= 0 ->
      true
  | _ -> false

let coverage_gaps_for_source gaps source =
  let source_name = source_to_string source in
  gaps
  |> List.filter (fun gap ->
       String.equal
         (Safe_ops.json_string ~default:"" "source" gap)
         source_name)

let active_coverage_gaps ~latest_ts gaps =
  List.filter (fun gap -> not (coverage_gap_recovered ~latest_ts gap)) gaps

let coverage_gap_status_fields gaps source ~latest_ts =
  let source_gaps = coverage_gaps_for_source gaps source in
  let active_gaps = active_coverage_gaps ~latest_ts source_gaps in
  ( [
      ("coverage_gap_count", `Int (List.length source_gaps));
      ("active_coverage_gap_count", `Int (List.length active_gaps));
    ],
    List.rev active_gaps |> List.find_opt (fun _ -> true) )

(* ── Semantic duplicate suppression ───────────────── *)

let string_field name json =
  match Json_field.string json name |> Json_field.to_option with
  | None -> None
  | Some value ->
    let value = String.trim value in
    if value = "" then None else Some value
;;

module Execution_id_set = Set.Make (String)

(* Both streams report the same physical tool call. [execution_id] is the
   join key: minted once at the MCP dispatch boundary, written to the
   tool_calls row and carried on the [Tool_called] event for the same
   execution. A row without one is not matched against — an unidentified
   event is kept, because nothing proves it is a duplicate. *)
let tool_call_io_execution_id json =
  match string_field "source" json with
  | Some "tool_call_io" -> string_field "execution_id" json
  | _ -> None

let tool_called_detail_from_fields fields =
  match List.assoc_opt "event" fields with
  | Some (`List (`String tag :: detail :: _))
    when tag = "Tool_called" || tag = "tool_called" -> (
      match detail with
      | `Assoc _ -> Some detail
      | _ -> None)
  | _ -> None

let tool_called_event_detail json =
  match string_field "source" json, json with
  | Some "agent_event", `Assoc fields -> tool_called_detail_from_fields fields
  | _ -> None

let keeper_tool_called_execution_id json =
  match tool_called_event_detail json with
  | None -> None
  | Some detail -> string_field "execution_id" detail

let suppress_shadow_keeper_tool_events entries =
  let logged_executions =
    entries
    |> List.filter_map tool_call_io_execution_id
    |> List.fold_left (fun acc id -> Execution_id_set.add id acc) Execution_id_set.empty
  in
  if Execution_id_set.is_empty logged_executions
  then entries
  else
    List.filter
      (fun json ->
         match keeper_tool_called_execution_id json with
         | None -> true
         | Some execution_id -> not (Execution_id_set.mem execution_id logged_executions))
      entries

(* ── Entry tagging ──────────────────────────────────── *)

let promote_detail_field_if_absent name detail_fields fields =
  if List.mem_assoc name fields then fields
  else
    match List.assoc_opt name detail_fields with
    | Some (`String value) when String.trim value <> "" ->
        (name, `String value) :: fields
    | Some (`Bool _ as value)
    | Some (`Int _ as value)
    | Some (`Float _ as value)
    | Some (`Intlit _ as value) ->
        (name, value) :: fields
    | Some _ | None -> fields

let promote_keeper_tool_called_scope source fields =
  match source, tool_called_detail_from_fields fields with
  | Agent_event, Some (`Assoc detail_fields) ->
      List.fold_left
        (fun acc name -> promote_detail_field_if_absent name detail_fields acc)
        fields
        [
          "agent_id";
          "tool_name";
          "success";
          "duration_ms";
          "session_id";
          "operation_id";
          "worker_run_id";
        ]
  | ( Keeper_metric | Tool_call_io | Trajectory_tool_call | Tool_usage
    | Agent_core_event | Execution_receipt | Goal_event | Tool_metric ), _
  | Agent_event, (None | Some _) -> fields

let tag_entry source (json : Yojson.Safe.t) : Yojson.Safe.t =
  match json with
  | `Assoc fields ->
    let fields = promote_keeper_tool_called_scope source fields in
    `Assoc (("source", `String (source_to_string source)) :: fields)
  | other ->
    `Assoc [("source", `String (source_to_string source)); ("data", other)]

(* ── Keeper/agent name extraction for filtering ─────── *)

let matches_keeper name (json : Yojson.Safe.t) : bool =
  match json with
  | `Assoc fields ->
    let check field =
      match List.assoc_opt field fields with
      | Some (`String k) -> String.equal k name
      | _ -> false
    in
    let check_runtime_contract () =
      match List.assoc_opt "runtime_contract" fields with
      | Some (`Assoc runtime_fields) -> (
          match List.assoc_opt "keeper_name" runtime_fields with
          | Some (`String k) -> String.equal k name
          | _ -> false)
      | _ -> false
    in
    (* keeper_metric: "name" field; tool_call_io: "keeper"; agent_core_event: "agent_name" *)
    check "name"
    || check "keeper"
    || check "keeper_name"
    || check "caller"
    || check "agent_id"
    || check "agent_name"
    || check "agent"
    || check_runtime_contract ()
  | _ -> false

let matches_field fields field expected =
  match List.assoc_opt field fields with
  | Some (`String value) -> String.equal value expected
  | _ -> false

let matches_scope ?session_id ?operation_id ?worker_run_id (json : Yojson.Safe.t) :
    bool =
  let matches ~top_fields ~runtime_contract_fields = function
    | None -> true
    | Some expected -> (
        match json with
        | `Assoc fields ->
          List.exists
            (fun field -> matches_field fields field expected)
            top_fields
          ||
          (match List.assoc_opt "runtime_contract" fields with
           | Some (`Assoc runtime_fields) ->
             List.exists
               (fun field -> matches_field runtime_fields field expected)
               runtime_contract_fields
           | _ -> false)
        | _ -> false)
  in
  matches ~top_fields:[ "session_id" ]
    ~runtime_contract_fields:[ "session_id" ]
    session_id
  && matches ~top_fields:[ "operation_id" ]
       ~runtime_contract_fields:[ "operation_id" ]
       operation_id
  && matches ~top_fields:[ "worker_run_id" ]
       ~runtime_contract_fields:[ "worker_run_id"; "trace_id" ]
       worker_run_id

(* ── Read from a single fixed-path source ───────────── *)

(* A non-positive [n] means "unlimited" at the call sites (dashboard /telemetry
   sends no [n], so [read_unified_result] derives per_source = 0). Scanning the
   entire store for that case Yojson-parsed every entry over 1970->today on the
   keeper's Eio domain, and major-GC starved keeper fibers (measured: a single
   no-[n] /api/v1/dashboard/telemetry request held one core at 100%+ for ~8s on
   a 224MB execution-receipts store, blocking turns). Clamp "unlimited" to this
   cap so every read goes through the tail-bounded readers instead of a
   full-store [read_range]. The cap is large enough that real dashboard windows
   never hit it; if a future caller needs more, raise it deliberately rather
   than reintroducing an unbounded scan. *)
let unbounded_window_scan_cap = 50_000

(* The per-REQUEST ceiling, as opposed to [unbounded_window_scan_cap]
   above which is per STORE. The distinction is the defect: with nine sources,
   three fanning out per keeper, a per-store cap lets one request materialise
   ~30 x 50k entries, and adding a keeper raises that ceiling. A bound that
   grows with the data it bounds is not a bound.

   [read_limit] is abstract in the mli so "unbounded" cannot be constructed.
   It caps what a caller may ask for, and the allowance spans stores instead
   of applying to each.

   The ceiling is measured, not chosen. A load run (8 keepers x 20k entries)
   measured peak RSS on this same reader:

     n =  2_000 ->  80.2 MB, 0.49 s
     n =  5_000 -> 129.4 MB, 1.03 s
     n = 10_000 -> 185.1 MB, 2.29 s

   That is roughly 13 KB of heap per entry (a ~25x expansion over the 521-byte
   JSON rows) on top of a ~54 MB fixed cost. 10_000 buys a 5 MB response for
   185 MB of heap; 2_000 keeps the response near 1 MB and the heap near 80 MB,
   and it matches [default_windowed_telemetry_limit] so the widest default
   request is also the widest possible one. Callers needing more paginate via
   [offset]. *)
let max_read_entries = 2_000

let default_read_entries = 100

type read_limit = int (* invariant: 1 <= v <= max_read_entries *)

let read_limit_of_int n =
  if n <= 0 then default_read_entries
  else if n > max_read_entries then max_read_entries
  else n
;;

let read_limit_to_int limit = limit

let default_read_limit = default_read_entries

(* Shared read path for directory-backed Dated_jsonl stores. Always routes
   through the tail-bounded readers ([read_recent] / [read_range_recent]) so a
   wide window or an "unlimited" ([n] <= 0) request cannot parse the whole
   store. Returns entries filtered to the requested timestamp window, untagged;
   callers tag with their source. *)
let bounded_entries_for_window store ~n ?since_ts ?until_ts () =
  let effective_n = if n <= 0 then unbounded_window_scan_cap else n in
  let entries =
    match effective_day_window ?since_ts ?until_ts () with
    | None -> Dated_jsonl.read_recent store effective_n
    | Some (since_day, until_day) ->
      Dated_jsonl.read_range_recent store ~since:since_day ~until:until_day
        effective_n
  in
  List.filter (within_requested_window ?since_ts ?until_ts) entries

(* Merge per-store slices while holding only the newest [target] entries.

   [List.concat_map] materialises every store's slice before anything is
   trimmed, so the working set scales with store count: at 8 keepers the
   per-keeper sources alone hold 8x what the caller asked for, and each added
   keeper adds another multiple. Folding with a trim after each store keeps the
   working set at O(target + one store's slice).

   The merged result is unchanged. Each store is already newest-first, so an
   entry beyond a store's own newest [target] is older than that store's newest
   [target] and cannot reach the merged head. Trimming per store therefore
   discards only entries that the final [List.take target] would have dropped
   anyway.

   [target <= 0] keeps the old concat behaviour; callers inside this module
   always pass a positive limit, but the guard keeps the helper total. *)
let merge_newest_bounded ~target ~read items =
  if target <= 0 then List.concat_map read items
  else
    List.fold_left
      (fun acc item ->
         match read item with
         | [] -> acc
         | slice -> sort_newest_first (slice @ acc) |> List.take target)
      []
      items
;;

let read_fixed_source location source ~n ?since_ts ?until_ts () : Yojson.Safe.t list =
  match
    classify_store_dir source ~site:"read_fixed_source_dir"
      (Dated_jsonl.Store.dir location)
  with
  | Store_missing | Store_invalid -> []
  | Store_directory ->
    match Dated_jsonl.open_store location with
    | store ->
      bounded_entries_for_window store ~n ?since_ts ?until_ts ()
      |> List.map (tag_entry source)
    | exception (Eio.Cancel.Cancelled _ as e) -> raise e
    | exception exn ->
      observe_source_read_failure_exn source ~site:"read_fixed_source" exn;
      []

let read_tool_metrics ~masc_root ?keeper_name ~n ?since_ts ?until_ts () =
  match
    Tool_metrics_store.read_recent_with_caller
      ~masc_root
      ?caller:keeper_name
      ?since_ts
      ?until_ts
      ~n
      ()
  with
  | Ok rows ->
    List.map
      (fun (row, caller) ->
         Tool_metrics_store.row_to_json ?caller row |> tag_entry Tool_metric)
      rows
  | Error error ->
    observe_source_read_failure
      Tool_metric
      ~site:"read_tool_metrics"
      ~error;
    []

(* The probe stage of [read_keeper_metrics_fast_top] needs one number per
   keeper directory: the newest timestamp that directory can offer. Reading its
   rows and keeping them made the resident set scale with keeper count — up to
   64 parsed rows per directory, held for every directory at once, at the
   ~13 KB per entry this module measured above. Adding a keeper must not
   raise the ceiling.

   Projecting to the timestamp during the read costs one float per row instead
   of one tree, and reuses [latest_ts_view]'s file-identity cache shared with
   [store_summary_stats]. Both store open and recent-view read are guarded so a
   single unreadable or concurrently truncated keeper store degrades to
   [Probe_skip] instead of failing the unified read. *)
type latest_ts_probe =
  | Probe_skip
  | Probe_no_ts
  | Probe_latest of float

let probe_latest_ts location source : latest_ts_probe =
  match
    classify_store_dir source ~site:"probe_latest_ts_dir"
      (Dated_jsonl.Store.dir location)
  with
  | Store_missing | Store_invalid -> Probe_skip
  | Store_directory ->
    (try
       let store = Dated_jsonl.open_store location in
       match
         Dated_jsonl.read_recent_view latest_ts_view store
         |> List.fold_left max_ts_opt None
       with
       | Some ts -> Probe_latest ts
       | None -> Probe_no_ts
     with
     | Eio.Cancel.Cancelled _ as e -> raise e
     | exn ->
       observe_source_read_failure_exn source ~site:"probe_latest_ts" exn;
       Probe_skip)

(* Stores are append-ordered; skipping a directory whose newest 64 rows all
   predate [since_ts] avoids opening idle keeper stores on windowed queries.
   [Probe_skip] avoids re-opening a missing/invalid store or double-counting
   its failure metric; [Probe_no_ts] falls through conservatively. *)
let store_may_contain_since location source ~since_ts =
  match since_ts with
  | None -> true
  | Some since ->
    (match probe_latest_ts location source with
     | Probe_skip -> false
     | Probe_latest latest -> latest >= since
     | Probe_no_ts -> true)

(* ── Read keeper metrics (per-keeper directories) ───── *)

let read_keeper_metrics ~masc_root ?keeper_name ?since_ts ?until_ts ~n () :
    Yojson.Safe.t list =
  let dirs = discover_keeper_metric_dirs masc_root in
  let dirs = match keeper_name with
    | None -> dirs
    | Some name -> List.filter (fun (k, _) -> String.equal k name) dirs
  in
  merge_newest_bounded ~target:n dirs ~read:(fun (name, _dir) ->
    let location = keeper_metric_location ~masc_root name in
    if not (store_may_contain_since location Keeper_metric ~since_ts) then []
    else
      read_fixed_source location Keeper_metric ~n ?since_ts ?until_ts ())

let read_keeper_metrics_fast_top ~masc_root ~n () : Yojson.Safe.t list =
  let target = n + 1 in
  if target <= 0 then []
  else
  let dirs = discover_keeper_metric_dirs masc_root in
  let probes =
    List.filter_map
      (fun (name, _dir) ->
        let location = keeper_metric_location ~masc_root name in
        match probe_latest_ts location Keeper_metric with
        | Probe_skip | Probe_no_ts -> None
        | Probe_latest latest_ts -> Some (name, location, latest_ts))
      dirs
    |> List.sort (fun (_, _, a) (_, _, b) -> Float.compare b a)
  in
  let rec loop acc = function
    | [] -> acc
    | (_name, location, latest_ts) :: rest ->
      let cutoff =
        if List.length acc < target then None
        else List.nth_opt acc (target - 1) |> Option.map extract_ts
      in
      (match cutoff with
       | Some ts when latest_ts < ts -> acc
       | Some _ | None ->
         (* Re-read rather than reusing probe rows. Holding them to save this
            read for small [target] is what made the probe cost scale with
            keeper count; the cutoff above already skips most directories, so
            the reads this adds are the ones that contribute to the result. *)
         let entries = read_fixed_source location Keeper_metric ~n:target () in
         loop (sort_newest_first (entries @ acc) |> List.take target) rest)
  in
  loop [] probes

(* Execution-receipt stores read through the same tail-bounded helper as the
   fixed sources. Previously an "unlimited" ([n] <= 0) request here scanned
   1970->today via [read_range] — the measured GC-starvation path for the
   dashboard /telemetry endpoint. *)
let dated_jsonl_entries store ~n ?since_ts ?until_ts () =
  bounded_entries_for_window store ~n ?since_ts ?until_ts ()

let read_execution_receipt_store ~location ~dir ~n ?since_ts ?until_ts () =
  try
    let store = Dated_jsonl.open_store location in
    dated_jsonl_entries store ~n ?since_ts ?until_ts ()
    |> List.map (tag_entry Execution_receipt)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    observe_source_read_failure_exn Execution_receipt
      ~site:"read_execution_receipts" exn;
    Log.Telemetry.warn
      "read_execution_receipts: store open failed for %s" dir;
    []

let read_execution_receipts ~masc_root ?keeper_name ?since_ts ?until_ts ~n ()
    : Yojson.Safe.t list =
  let dirs = discover_execution_receipt_dirs masc_root in
  let dirs =
    match keeper_name with
    | None -> dirs
    | Some name -> List.filter (fun (k, _) -> String.equal k name) dirs
  in
  merge_newest_bounded ~target:n dirs
    ~read:(fun (name, dir) ->
      let location = execution_receipt_location ~masc_root name in
      if not (store_may_contain_since location Execution_receipt ~since_ts) then []
      else read_execution_receipt_store ~location ~dir ~n ?since_ts ?until_ts ())

let read_execution_receipts_fast_top ~masc_root ~n () : Yojson.Safe.t list =
  let target = n + 1 in
  if target <= 0 then []
  else
  let dirs = discover_execution_receipt_dirs masc_root in
  let probes =
    List.filter_map
      (fun (name, dir) ->
        let location = execution_receipt_location ~masc_root name in
        match probe_latest_ts location Execution_receipt with
        | Probe_skip | Probe_no_ts -> None
        | Probe_latest latest_ts -> Some (dir, location, latest_ts))
      dirs
    |> List.sort (fun (_, _, a) (_, _, b) -> Float.compare b a)
  in
  let rec loop acc = function
    | [] -> acc
    | (dir, location, latest_ts) :: rest ->
      let cutoff =
        if List.length acc < target then None
        else List.nth_opt acc (target - 1) |> Option.map extract_ts
      in
      (match cutoff with
       | Some ts when latest_ts < ts -> acc
       | Some _ | None ->
         let entries =
           read_execution_receipt_store ~location ~dir ~n:target ()
         in
         loop (sort_newest_first (entries @ acc) |> List.take target) rest)
  in
  loop [] probes

let read_trajectory_file path ~max_lines ?since_ts ?until_ts () =
  if
    not
      (is_jsonl_file Trajectory_tool_call
         ~site:"read_trajectory_file_stat" path)
  then []
  else
    protect_source_read Trajectory_tool_call ~site:"read_trajectory_file"
      ~default:[] (fun () ->
      let parse_error_count = ref 0 in
      let entries =
        (* Tail-bounded read: trajectory trace files grow append-only (one
           measured at 12MB); [load_file] parsed the whole file on the keeper
           Eio domain. Measured post-#20659/#20662: the trajectory source was
           ~6.9s of an 8.3s /telemetry request — the dominant keeper-fleet
           freeze cost, since [read_trajectory_tool_calls] ignored its [n] and
           full-parsed every trace. Read only the newest [max_lines] from the
           tail; trajectories are append-ordered so the tail is the recent
           window the dashboard reads. *)
        Dated_jsonl.load_tail_lines path ~max_lines
        |> List.filter_map (fun line ->
             let line = String.trim line in
             if line = "" then None
             else
               try
                 let json = Yojson.Safe.from_string line in
                 if trajectory_tool_call_json json
                    && within_requested_window ?since_ts ?until_ts json
                 then Some json
                 else None
               with Yojson.Json_error _ ->
                 incr parse_error_count;
                 None)
      in
      if !parse_error_count > 0 then
        observe_source_read_failure Trajectory_tool_call
          ~site:"read_trajectory_file_parse"
          ~error:
            (Printf.sprintf "%s has %d malformed JSONL line(s)" path
               !parse_error_count);
      entries)

(* A trace file whose last write predates [since_ts] cannot hold entries in the
   requested window: traces are append-ordered, so the file mtime tracks the
   newest entry. Ordering candidate trace files newest-mtime first lets both
   windowed and unwindowed top-N reads stop as soon as [max_lines] entries are
   strictly newer than the remaining files' mtimes (with a conservative 60 s
   clock-skew margin). Conservative on stat failure ([Float.infinity], read
   first and never skipped). *)
let trace_file_mtime_skew_margin_s = 60.0

let stat_trace_file_mtime path =
  match Unix.stat path with
  | st -> Some st.Unix.st_mtime
  | exception _ -> None  (* cancel-guard-ok: guards a blocking syscall: no Eio cancellation point *)

let read_trajectory_tool_calls ~masc_root ?keeper_name ?since_ts ?until_ts ~n ()
    : Yojson.Safe.t list =
  let dirs = discover_trajectory_keeper_dirs masc_root in
  let dirs =
    match keeper_name with
    | None -> dirs
    | Some name -> List.filter (fun (k, _) -> String.equal k name) dirs
  in
  (* Bound the per-file tail read. A non-positive [n] ("unlimited") clamps to
     [unbounded_window_scan_cap] so no trace file is full-parsed. The final
     [List.take n] still trims the merged set; this only stops the read itself
     from being unbounded (the freeze cause). *)
  let max_lines = if n <= 0 then unbounded_window_scan_cap else n in
  let candidate_files =
    List.concat_map
      (fun (_name, dir) ->
        protect_source_read Trajectory_tool_call
          ~site:"read_trajectory_tool_calls_readdir" ~default:[] (fun () ->
          Sys.readdir dir
          |> Array.to_list
          |> List.filter_map (fun name ->
               if not (Filename.check_suffix name ".jsonl") then None
               else
                 let path = Filename.concat dir name in
                 match stat_trace_file_mtime path, since_ts with
                 | Some mtime, Some since when mtime < since -> None
                 | Some mtime, (Some _ | None) -> Some (path, mtime)
                 | None, (Some _ | None) -> Some (path, Float.infinity))))
      dirs
    |> List.sort (fun (_, a) (_, b) -> Float.compare b a)
  in
  let rec loop acc = function
    | [] -> acc
    | (path, file_mtime) :: rest ->
      let cutoff =
        if List.length acc < max_lines then None
        else List.nth_opt acc (max_lines - 1) |> Option.map extract_ts
      in
      (match cutoff with
       | Some ts
         when Float.is_finite file_mtime
              && ts -. trace_file_mtime_skew_margin_s > file_mtime ->
         acc
       | Some _ | None ->
         let slice =
           read_trajectory_file path ~max_lines ?since_ts ?until_ts ()
         in
         let next_acc =
           match slice with
           | [] -> acc
           | _ -> sort_newest_first (slice @ acc) |> List.take max_lines
         in
         loop next_acc rest)
  in
  let entries = loop [] candidate_files in
  let entries = sort_newest_first entries in
  let entries = if n <= 0 then entries else List.take n entries in
  List.map (tag_entry Trajectory_tool_call) entries

let goal_events_path ~masc_root =
  Filename.concat masc_root "goal_events.jsonl"

let read_goal_events ~masc_root ?since_ts ?until_ts ~n () : Yojson.Safe.t list =
  let path = goal_events_path ~masc_root in
  if not (Sys.file_exists path) then []
  else
    let entries =
      protect_source_read Goal_event ~site:"read_goal_events" ~default:[]
        (fun () ->
          (* Streaming filter — the time-window predicate drops most
             entries on the typical {since_ts,until_ts} request shape,
             so folding lets us hold only the survivors instead of the
             full goal_events.jsonl content. The subsequent sort still
             needs the filtered set in memory; that part can't stream. *)
          Fs_compat.fold_jsonl_lines
            ~init:[]
            ~f:(fun acc ~line_no:_ json ->
              if within_requested_window ?since_ts ?until_ts json
              then json :: acc
              else acc)
            path
          |> List.rev)
    in
    let entries = sort_newest_first entries in
    let entries = if n <= 0 then entries else List.take n entries in
    List.map (tag_entry Goal_event) entries

(* ── Unified read ───────────────────────────────────── *)

let read_unified_result ~masc_root ?(sources = all_sources)
    ?keeper_name ?session_id ?operation_id ?worker_run_id ?since_ts ?until_ts
    ?(limit = default_read_limit) ?(offset = 0) () : read_result =
  (* [n] is positive by construction ([read_limit]), so the former
     [limited = n > 0] branch — and with it the unbounded per_source = 0 path
     that let one request scan every store to its own cap — is gone. *)
  let n = read_limit_to_int limit in
  let offset = max 0 offset in
  let has_filter =
    Option.is_some keeper_name || Option.is_some session_id
    || Option.is_some operation_id || Option.is_some worker_run_id
    || Option.is_some since_ts || Option.is_some until_ts
  in
  let per_source =
    if has_filter then max (n + offset) ((n + offset) * 2)
    else n + offset + 1
  in
  (* Applied per source, before merging, so the bounded merge below keeps the
     newest [per_source] entries that SURVIVE filtering. Filtering after the
     merge (as this did previously) would let a trimmed merge drop entries the
     filter would have kept, so the predicate has to travel with the read. *)
  let keep json =
    let keeper_ok =
      match keeper_name with
      | None -> true
      | Some name ->
        (match json with
         | `Assoc fields ->
           (match List.assoc_opt "source" fields with
            | Some (`String "keeper_metric") -> true (* already filtered by dir *)
            | _ -> matches_keeper name json)
         | _ -> true)
    in
    keeper_ok && matches_scope ?session_id ?operation_id ?worker_run_id json
  in
  let all_entries =
    merge_newest_bounded ~target:per_source sources ~read:(fun source ->
      (match source with
      | Keeper_metric ->
        if Option.is_none keeper_name && not has_filter then
          read_keeper_metrics_fast_top ~masc_root ~n:(n + offset) ()
        else
          read_keeper_metrics ~masc_root ?keeper_name ?since_ts ?until_ts
            ~n:per_source ()
      | Trajectory_tool_call ->
        read_trajectory_tool_calls ~masc_root ?keeper_name ?since_ts ?until_ts
          ~n:per_source ()
      | Execution_receipt ->
        if Option.is_none keeper_name && not has_filter then
          read_execution_receipts_fast_top ~masc_root ~n:(n + offset) ()
        else
          read_execution_receipts ~masc_root ?keeper_name ?since_ts ?until_ts
            ~n:per_source ()
      | Goal_event ->
        read_goal_events ~masc_root ?since_ts ?until_ts ~n:per_source ()
      | Tool_metric ->
        read_tool_metrics ~masc_root ?keeper_name ~n:per_source ?since_ts ?until_ts ()
      (* Fixed-path sources: Agent_event, Tool_call_io, Tool_usage,
         Agent_core_event use directory-based storage. *)
      | Agent_event | Tool_call_io | Tool_usage | Agent_core_event ->
        match fixed_store_location ~masc_root source with
        | Some location ->
          read_fixed_source location source ~n:per_source ?since_ts ?until_ts ()
        | None -> [])
      |> List.filter keep)
  in
  (* Filter by keeper_name for non-keeper-metric sources *)
  (* [keep] already ran per source inside the merge above. *)
  let filtered = all_entries in
  let filtered =
    if List.mem Agent_event sources && List.mem Tool_call_io sources then
      suppress_shadow_keeper_tool_events filtered
    else filtered
  in
  (* Sort by timestamp descending (newest first) *)
  let sorted = sort_newest_first filtered in
  let total_matching_entries = List.length sorted in
  let entries = sorted |> List.drop offset |> List.take n in
  { entries; total_matching_entries; truncated = total_matching_entries > offset + n }

let read_unified ~masc_root ?sources ?keeper_name ?session_id
    ?operation_id ?worker_run_id ?since_ts ?until_ts ?limit ?offset () :
    Yojson.Safe.t list =
  (read_unified_result ~masc_root ?sources ?keeper_name ?session_id
     ?operation_id ?worker_run_id ?since_ts ?until_ts ?limit ?offset ()).entries

(* ── Summary ────────────────────────────────────────── *)

let execution_receipt_summary_stats ~masc_root dirs =
  List.fold_left
       (fun (count_acc, latest_acc) (name, _dir) ->
         let count, latest = store_summary_stats Execution_receipt
           (execution_receipt_location ~masc_root name) "execution_receipt" in
         count_acc + count,
         match latest with
         | Some ts -> max_ts_opt latest_acc ts
         | None -> latest_acc)
       (0, None) dirs

(* Per-trace-file incremental summary cache for the snapshot loop.

   The 2 s [Dashboard_snapshot.refresh_loop] calls [summary_json] on every
   cycle; until 2026-06-10 this path tail-re-parsed every trace file in
   every keeper dir (~480 MB store) through Yojson on each cycle, pegging
   Executor_pool worker domains from boot — the measured CPU burn behind
   the 16-keeper fleet freeze (capture:
   .tmp/masc-freeze-captures/20260610-094442).

   Trace files are append-only whole-line JSONL, so (tool-call count,
   latest tool-call ts) up to a byte boundary is a pure function of the
   file prefix: closed trace files hit the cache forever and the live
   trace file re-parses only the bytes appended since the previous cycle.
   A boundary past the current size (rotation/manual edit) or a changed
   (dev, ino) (replacement/rotation, even when the new file grew) rescans
   from byte 0. Entries for deleted files are pruned when the cache is
   loaded or saved. *)
type trajectory_cache_origin =
  | Observed
  | Restored

type trajectory_file_summary =
  { tfs_dev : int
  ; tfs_ino : int
  ; tfs_boundary : int
  ; tfs_tool_calls : int
  ; tfs_latest_ts : float option
  ; tfs_mtime : float option
  ; tfs_ctime : float option
  ; tfs_origin : trajectory_cache_origin
  }

let trajectory_summary_cache : (string, trajectory_file_summary) Hashtbl.t =
  Hashtbl.create 64

let trajectory_summary_cache_mu = Stdlib.Mutex.create ()

let reset_trajectory_summary_cache_for_testing () =
  Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
    Hashtbl.reset trajectory_summary_cache)

(* Same restart problem [Dated_jsonl]'s count cache had: this table makes
   [trajectory_file_summary] incremental, and it lived only in process
   memory, so every boot re-read the whole trajectories store. On 2026-08-29
   that store was 654MB, masc bootstrapped 24 times, and telemetry_summary's
   first call after a boot was the heavy one every time.

   Persisting the same (path, dev, ino, boundary, tool_calls, latest_ts,
   mtime, ctime) rows keeps the incremental read across a restart. The file
   is a cache and never an authority: each row is still checked against its
   file's current (dev, ino, size) before use (and restored exact-size rows
   additionally check mtime/ctime when present), so a replaced inode, a
   same-size rewrite, or a boundary past the size falls back to the full
   rescan, growth behind a matching restored boundary is read, and a missing
   or unreadable file costs exactly what a cold boot costs today. *)

let trajectory_summary_rows () =
  Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
    Hashtbl.fold
      (fun path entry acc -> (path, entry) :: acc)
      trajectory_summary_cache
      [])
;;

(* Merged, not replaced: a row this process already measured for a different
   inode or advanced past the loaded boundary is the one measured against a
   file state this process saw. *)
let install_trajectory_summary_rows rows =
  Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
    List.iter
      (fun (path, entry) ->
         if String.length path > 0
            && entry.tfs_boundary >= 0
            && entry.tfs_tool_calls >= 0
         then (
           match Hashtbl.find_opt trajectory_summary_cache path with
           | Some existing
             when existing.tfs_dev <> entry.tfs_dev
                  || existing.tfs_ino <> entry.tfs_ino
                  || existing.tfs_boundary >= entry.tfs_boundary -> ()
           | Some _ | None -> Hashtbl.replace trajectory_summary_cache path entry))
      rows)
;;

let trajectory_summary_cache_version = 2

let opt_float_to_json = function
  | None -> `Null
  | Some v -> if Float.is_finite v then `Float v else `Null
;;

let opt_finite_float_field fields name =
  match List.assoc_opt name fields with
  | Some (`Float v) -> if Float.is_finite v then Some v else None
  | Some (`Int v) -> Some (float_of_int v)
  | Some _ | None -> None
;;

let trajectory_summary_to_json rows =
  let rows =
    List.map
      (fun (path, entry) ->
         `Assoc
           [ "path", `String path
           ; "dev", `Int entry.tfs_dev
           ; "ino", `Int entry.tfs_ino
           ; "boundary", `Int entry.tfs_boundary
           ; "tool_calls", `Int entry.tfs_tool_calls
           ; "latest_ts", opt_float_to_json entry.tfs_latest_ts
           ; "mtime", opt_float_to_json entry.tfs_mtime
           ; "ctime", opt_float_to_json entry.tfs_ctime
           ])
      rows
  in
  `Assoc
    [ "version", `Int trajectory_summary_cache_version
    ; "rows", `List rows
    ]
;;

let trajectory_summary_of_json json =
  let entries =
    match json with
    | `Assoc fields ->
      (match List.assoc_opt "version" fields, List.assoc_opt "rows" fields with
       | Some (`Int version), Some (`List rows)
         when version = trajectory_summary_cache_version ->
         rows
       | _ -> [])
    | _ -> []
  in
  List.filter_map
    (function
      | `Assoc fields ->
        (match
           ( List.assoc_opt "path" fields
           , List.assoc_opt "dev" fields
           , List.assoc_opt "ino" fields
           , List.assoc_opt "boundary" fields
           , List.assoc_opt "tool_calls" fields )
         with
         | ( Some (`String path)
           , Some (`Int dev)
           , Some (`Int ino)
           , Some (`Int boundary)
           , Some (`Int tool_calls) )
           when String.length path > 0 && boundary >= 0 && tool_calls >= 0 ->
           let latest = opt_finite_float_field fields "latest_ts" in
           let mtime = opt_finite_float_field fields "mtime" in
           let ctime = opt_finite_float_field fields "ctime" in
           Some
             ( path
             , { tfs_dev = dev
               ; tfs_ino = ino
               ; tfs_boundary = boundary
               ; tfs_tool_calls = tool_calls
               ; tfs_latest_ts = latest
               ; tfs_mtime = mtime
               ; tfs_ctime = ctime
               ; tfs_origin = Restored
               } )
         | _ -> None)
      | _ -> None)
    entries
;;

let prune_and_collect_trajectory_summary_rows () =
  let snapshot = trajectory_summary_rows () in
  let live, dead =
    List.partition (fun (row_path, _) -> Sys.file_exists row_path) snapshot
  in
  if dead <> [] then
    Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
      List.iter
        (fun (row_path, dead_entry) ->
           match Hashtbl.find_opt trajectory_summary_cache row_path with
           | Some current when current == dead_entry ->
             Hashtbl.remove trajectory_summary_cache row_path
           | Some _ | None -> ())
        dead);
  live
;;

let load_existing_trajectory_summary_rows ~path =
  try
    trajectory_summary_of_json
      (Yojson.Safe.from_string (Fs_compat.load_file path))
    |> List.filter (fun (row_path, _) -> Sys.file_exists row_path)
  with
  | Yojson.Json_error _ | Sys_error _ | Unix.Unix_error _ -> []
;;

let merge_trajectory_summary_rows ~disk ~memory =
  let tbl = Hashtbl.create (List.length disk + List.length memory) in
  List.iter (fun (row_path, entry) -> Hashtbl.replace tbl row_path entry) disk;
  List.iter (fun (row_path, entry) -> Hashtbl.replace tbl row_path entry) memory;
  Hashtbl.fold (fun row_path entry acc -> (row_path, entry) :: acc) tbl []
;;

let trajectory_summary_cache_filename = "trajectory-summary-cache.json"

let save_trajectory_summary_cache ~path =
  let memory_rows = prune_and_collect_trajectory_summary_rows () in
  let disk_exists = Sys.file_exists path in
  let disk_rows =
    if disk_exists then load_existing_trajectory_summary_rows ~path else []
  in
  let rows = merge_trajectory_summary_rows ~disk:disk_rows ~memory:memory_rows in
  match rows with
  | [] when not disk_exists -> Ok ()
  | rows ->
    (* A fixed "<path>.tmp" collided when the server and the TUI wrote the
       cache in the same directory at once; write_file_atomic_strict_staged
       stages in a unique temp file next to the target, sets 0o600 before
       rename, and fsyncs payload and parent directory. *)
    (match
       (try Ok (Fs_compat.mkdir_p (Filename.dirname path)) with
        | Sys_error detail -> Error detail
        | Unix.Unix_error (err, op, arg) ->
          Error (Printf.sprintf "%s(%s): %s" op arg (Unix.error_message err)))
     with
     | Error _ as e -> e
     | Ok () ->
       let payload = Yojson.Safe.to_string (trajectory_summary_to_json rows) in
       (match
          Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
            Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
            output_string oc payload;
            flush oc)
        with
        | Ok () -> Ok ()
        | Error failure ->
          Error (Fs_compat.atomic_replace_failure_to_string failure)))
;;

let load_trajectory_summary_cache ~path =
  if not (Sys.file_exists path)
  then Ok 0
  else (
    try
      let rows =
        trajectory_summary_of_json
          (Yojson.Safe.from_string (Fs_compat.load_file path))
        |> List.filter (fun (row_path, _) -> Sys.file_exists row_path)
      in
      install_trajectory_summary_rows rows;
      Ok (List.length rows)
    with
    | Yojson.Json_error detail -> Error detail
    | Sys_error detail -> Error detail
    | Unix.Unix_error (err, op, arg) ->
      Error (Printf.sprintf "%s(%s): %s" op arg (Unix.error_message err)))
;;

let restored_stamp_mismatch (e : trajectory_file_summary) (st : Unix.stats) =
  match e.tfs_origin with
  | Observed -> false
  | Restored ->
    let mtime_mismatch =
      match e.tfs_mtime with
      | None -> false
      | Some m -> not (Float.equal m st.Unix.st_mtime)
    in
    let ctime_mismatch =
      match e.tfs_ctime with
      | None -> false
      | Some c -> not (Float.equal c st.Unix.st_ctime)
    in
    mtime_mismatch || ctime_mismatch
;;

let trajectory_file_summary path : trajectory_file_summary option =
  match Unix.stat path with
  | exception (Unix.Unix_error _ | Sys_error _) -> None
  | st ->
    let dev = st.Unix.st_dev in
    let ino = st.Unix.st_ino in
    let size = st.Unix.st_size in
    let cached =
      Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
        Hashtbl.find_opt trajectory_summary_cache path)
    in
    (match cached with
     | Some e
       when e.tfs_dev = dev
            && e.tfs_ino = ino
            && e.tfs_boundary = size
            && not (restored_stamp_mismatch e st) ->
       Some e
     | cached ->
       let from, count0, latest0 =
         match cached with
         | Some e when e.tfs_dev = dev && e.tfs_ino = ino && e.tfs_boundary < size ->
           e.tfs_boundary, e.tfs_tool_calls, e.tfs_latest_ts
         | Some _ ->
           (* dev/ino changed (replacement/rotation), restored exact-size stamp
              changed (same-size rewrite), or boundary past the file size
              (shrink/rotation) — full re-parse *)
           Otel_metric_store_core.inc_counter
             Otel_builtin_metric_names.metric_telemetry_cache_rescans
             ~labels:[ ("store", "trajectories") ]
             ();
           0, 0, None
         | None -> 0, 0, None
       in
       let (count, latest), boundary =
         Fs_compat.fold_appended_lines ~path ~from ~init:(count0, latest0)
           ~f:(fun (count, latest) line ->
             match Yojson.Safe.from_string line with
             | exception Yojson.Json_error _ -> count, latest
             | json ->
               if trajectory_tool_call_json json
               then begin
                 let latest =
                   match extract_ts json with
                   | ts when ts > 0.0 -> max_ts_opt latest ts
                   | _ -> latest
                 in
                 count + 1, latest
               end
               else count, latest)
       in
       Otel_metric_store_core.inc_counter
         Otel_builtin_metric_names.metric_telemetry_scanned_bytes
         ~labels:[ ("store", "trajectories") ]
         ~delta:(Float.of_int (max 0 (boundary - from)))
         ();
       let entry =
         { tfs_dev = dev
         ; tfs_ino = ino
         ; tfs_boundary = boundary
         ; tfs_tool_calls = count
         ; tfs_latest_ts = latest
         ; tfs_mtime = Some st.Unix.st_mtime
         ; tfs_ctime = Some st.Unix.st_ctime
         ; tfs_origin = Observed
         }
       in
       Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () ->
         Hashtbl.replace trajectory_summary_cache path entry);
       Some entry)

let trajectory_tool_call_summary_stats dirs =
  List.fold_left
       (fun (count_acc, latest_acc) (_name, dir) ->
         protect_source_read Trajectory_tool_call
           ~site:"trajectory_tool_call_summary_readdir"
           ~default:(count_acc, latest_acc)
           (fun () ->
             if not (Sys.file_exists dir) then (count_acc, latest_acc)
             else
               Sys.readdir dir
               |> Array.to_list
               |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
               |> List.fold_left
                    (fun (count_acc, latest_acc) name ->
                      match
                        trajectory_file_summary (Filename.concat dir name)
                      with
                      | None -> count_acc, latest_acc
                      | Some s ->
                        ( count_acc + s.tfs_tool_calls,
                          match s.tfs_latest_ts with
                          | Some ts -> max_ts_opt latest_acc ts
                          | None -> latest_acc ))
                    (count_acc, latest_acc)))
       (0, None) dirs

type goal_event_file_summary =
  { gef_dev : int
  ; gef_ino : int
  ; gef_size : int
  ; gef_mtime : float
  ; gef_ctime : float
  ; gef_count : int
  ; gef_latest_ts : float option
  }

let goal_event_summary_cache : (string, goal_event_file_summary) Hashtbl.t =
  Hashtbl.create 4

let goal_event_summary_cache_mu = Stdlib.Mutex.create ()

let evict_goal_event_summary_cache path =
  Stdlib.Mutex.protect goal_event_summary_cache_mu (fun () ->
    Hashtbl.remove goal_event_summary_cache path)

let goal_event_summary_matches_stat (cached : goal_event_file_summary) (st : Unix.stats) =
  cached.gef_dev = st.st_dev
  && cached.gef_ino = st.st_ino
  && cached.gef_size = st.st_size
  && Float.equal cached.gef_mtime st.st_mtime
  && Float.equal cached.gef_ctime st.st_ctime

let goal_event_summary_stats ~masc_root =
  let path = goal_events_path ~masc_root in
  match Unix.stat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    evict_goal_event_summary_cache path;
    (0, None)
  | exception (Unix.Unix_error _ | Sys_error _) ->
    evict_goal_event_summary_cache path;
    let entries =
      protect_source_read Goal_event ~site:"goal_event_summary_stats"
        ~default:[] (fun () -> Fs_compat.load_jsonl path)
    in
    (List.length entries, latest_ts_of_entries entries)
  | st ->
    let cached =
      Stdlib.Mutex.protect goal_event_summary_cache_mu (fun () ->
        Hashtbl.find_opt goal_event_summary_cache path)
    in
    (match cached with
     | Some entry when goal_event_summary_matches_stat entry st ->
       (entry.gef_count, entry.gef_latest_ts)
     | Some _ | None ->
       let read_ok = ref false in
       let entries =
         protect_source_read Goal_event ~site:"goal_event_summary_stats"
           ~default:[] (fun () ->
             let rows = Fs_compat.load_jsonl path in
             read_ok := true;
             rows)
       in
       let count = List.length entries in
       let latest_ts = latest_ts_of_entries entries in
       if !read_ok then (
         match Unix.stat path with
         | after
           when after.st_dev = st.st_dev
                && after.st_ino = st.st_ino
                && after.st_size = st.st_size
                && Float.equal after.st_mtime st.st_mtime
                && Float.equal after.st_ctime st.st_ctime ->
           Stdlib.Mutex.protect goal_event_summary_cache_mu (fun () ->
             Hashtbl.replace goal_event_summary_cache path
               { gef_dev = st.st_dev
               ; gef_ino = st.st_ino
               ; gef_size = st.st_size
               ; gef_mtime = st.st_mtime
               ; gef_ctime = st.st_ctime
               ; gef_count = count
               ; gef_latest_ts = latest_ts
               })
         | _ -> evict_goal_event_summary_cache path
         | exception (Unix.Unix_error _ | Sys_error _) ->
           evict_goal_event_summary_cache path)
       else
         evict_goal_event_summary_cache path;
       (count, latest_ts))

type summary_observation = {
  json : Yojson.Safe.t;
  next_change_at_unix : float option;
  read_failed : bool;
}

let observe_summary ~now ?keeper_keepalive_interval_s
    ?(keeper_metric_producer_active = false) ~masc_root ()
  =
  let next_change = ref None and read_failed = ref false in
  let source_health_fields ~now ~exists ~entry_count ~latest_ts ~freshness_slo_s
      ?optional_when_missing ?read_error ?producer_active ?coverage_gap () =
    let fields, deadline, failed = observe_source_health ~now ~exists ~entry_count
        ~latest_ts ~freshness_slo_s ?optional_when_missing ?read_error
        ?producer_active ?coverage_gap () in
    next_change := (match !next_change, deadline with
      | None, value | value, None -> value
      | Some left, Some right -> Some (Float.min left right));
    read_failed := !read_failed || failed;
    fields
  in
  let coverage_gaps = Telemetry_coverage_gap.read_recent ~masc_root ~n:50 in
  let keeper_dirs = discover_keeper_metric_dirs masc_root in
  let keeper_total, keeper_latest_ts =
    List.fold_left
      (fun (total, latest) (name, _dir) ->
        let count, timestamp = store_summary_stats Keeper_metric
          (keeper_metric_location ~masc_root name) (Printf.sprintf "keeper %s" name) in
        total + count,
        match timestamp with Some ts -> max_ts_opt latest ts | None -> latest)
      (0, None) keeper_dirs
  in
  let source_json_and_count source =
    let freshness_slo_s =
      source_freshness_slo_s ?keeper_keepalive_interval_s source
    in
    let metadata_fields =
      source_metadata_fields
        ?keeper_keepalive_interval_s
        ~masc_root
        source
    in
    let keeper_dir_fields dirs =
      [
        ( "keepers",
          `List
            (List.map
               (fun (name, dir) ->
                 `Assoc [ ("name", `String name); ("path", `String dir) ])
               dirs) );
        ("keeper_count", `Int (List.length dirs));
      ]
    in
    match source with
    | Keeper_metric ->
      let exists = keeper_dirs <> [] in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source
          ~latest_ts:keeper_latest_ts
      in
      ( `Assoc
          ([
             ("source", `String (source_to_string source));
             ( "keepers",
               `List
                 (List.map
                    (fun (name, dir) ->
                      `Assoc [ ("name", `String name); ("path", `String dir) ])
                    keeper_dirs) );
             ("keeper_count", `Int (List.length keeper_dirs));
             ("entry_count", `Int keeper_total);
             ("producer_active", `Bool keeper_metric_producer_active);
          ]
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now keeper_latest_ts
          @ source_health_fields ~now ~exists ~entry_count:keeper_total
              ~latest_ts:keeper_latest_ts ~freshness_slo_s
              ~producer_active:keeper_metric_producer_active
              ~optional_when_missing:(source_optional_when_missing source)
              ?coverage_gap ()),
        keeper_total )
    | Trajectory_tool_call ->
      let trajectories_root = Filename.concat masc_root "trajectories" in
      let dir_state =
        classify_store_dir Trajectory_tool_call
          ~site:"summary_trajectory_root" trajectories_root
      in
      let dirs =
        match dir_state with
        | Store_directory ->
            discover_trajectory_keeper_dirs_in_root trajectories_root
        | Store_missing | Store_invalid -> []
      in
      let exists = match dir_state with
        | Store_directory | Store_invalid -> true
        | Store_missing -> false
      in
      let read_error = match dir_state with
        | Store_invalid -> true
        | Store_missing | Store_directory -> false
      in
      let count, latest_ts =
        if dir_state = Store_directory then trajectory_tool_call_summary_stats dirs
        else (0, None)
      in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source ~latest_ts
      in
      ( `Assoc
          ([
             ("source", `String (source_to_string source));
             ("path", `String trajectories_root);
             ("exists", `Bool exists);
             ("entry_count", `Int count);
          ]
          @ keeper_dir_fields dirs
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now latest_ts
          @ source_health_fields ~now ~exists ~entry_count:count ~latest_ts
              ~freshness_slo_s
              ~optional_when_missing:(source_optional_when_missing source)
              ~read_error ?coverage_gap ()),
        count )
    | Execution_receipt ->
      let keepers_root = Filename.concat masc_root Common.keepers_runtime_dirname in
      let dirs = discover_execution_receipt_dirs masc_root in
      let dir_state =
        classify_store_dir Execution_receipt
          ~site:"summary_execution_receipt_root" keepers_root
      in
      let exists = match dir_state with
        | Store_directory | Store_invalid -> true
        | Store_missing -> false
      in
      let read_error = match dir_state with
        | Store_invalid -> true
        | Store_missing | Store_directory -> false
      in
      let count, latest_ts =
        if dir_state = Store_directory then execution_receipt_summary_stats ~masc_root dirs
        else (0, None)
      in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source ~latest_ts
      in
      ( `Assoc
          ([
             ("source", `String (source_to_string source));
             ("path", `String (Filename.concat keepers_root "*/execution-receipts"));
             ("exists", `Bool exists);
             ("entry_count", `Int count);
          ]
          @ keeper_dir_fields dirs
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now latest_ts
          @ source_health_fields ~now ~exists ~entry_count:count ~latest_ts
              ~freshness_slo_s
              ~optional_when_missing:(source_optional_when_missing source)
              ~read_error ?coverage_gap ()),
        count )
    | Goal_event ->
      let path = goal_events_path ~masc_root in
      let exists = Sys.file_exists path in
      let count, latest_ts =
        if exists then goal_event_summary_stats ~masc_root
        else (
          evict_goal_event_summary_cache path;
          (0, None))
      in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source ~latest_ts
      in
      ( `Assoc
          ([
             ("source", `String (source_to_string source));
             ("path", `String path);
             ("exists", `Bool exists);
             ("entry_count", `Int count);
          ]
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now latest_ts
          @ source_health_fields ~now ~exists ~entry_count:count ~latest_ts
              ~freshness_slo_s
              ~optional_when_missing:(source_optional_when_missing source)
              ?coverage_gap ()),
        count )
    | Tool_metric ->
      let path = Tool_metrics_store.database_path ~masc_root in
      let summary, read_error =
        match Tool_metrics_store.summary ~masc_root with
        | Ok summary -> summary, false
        | Error error ->
          observe_source_read_failure
            Tool_metric
            ~site:"summary_tool_metrics"
            ~error;
          ( { Tool_metrics_store.path
            ; exists = Sys.file_exists path
            ; entry_count = 0
            ; latest_ts = None
            }
          , true )
      in
      let count = summary.Tool_metrics_store.entry_count in
      let latest_ts = summary.latest_ts in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source ~latest_ts
      in
      ( `Assoc
          ([ ("source", `String (source_to_string source))
           ; ("path", `String summary.path)
           ; ("exists", `Bool summary.exists)
           ; ("entry_count", `Int count)
           ]
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now latest_ts
          @ source_health_fields ~now ~exists:summary.exists
              ~entry_count:count ~latest_ts ~freshness_slo_s ~read_error
              ?coverage_gap ()),
        count )
    (* Fixed-path sources: Agent_event, Tool_call_io, Tool_usage, and
       Agent_core_event use directory-based storage. *)
    | Agent_event | Tool_call_io | Tool_usage | Agent_core_event ->
      let dir = match fixed_store_dir ~masc_root source with
        | Some d -> d | None -> "" in
      let dir_state =
        if dir = "" then Store_missing
        else classify_store_dir source ~site:"summary_fixed_source_dir" dir
      in
      let exists = match dir_state with
        | Store_directory | Store_invalid -> true
        | Store_missing -> false
      in
      let read_error = match dir_state with
        | Store_invalid -> true
        | Store_missing | Store_directory -> false
      in
      let count, latest_ts =
        match dir_state, fixed_store_location ~masc_root source with
        | Store_directory, Some location ->
          store_summary_stats source location (source_to_string source)
        | (Store_directory | Store_missing | Store_invalid), _ -> 0, None
      in
      let coverage_gap_fields, coverage_gap =
        coverage_gap_status_fields coverage_gaps source ~latest_ts
      in
      ( `Assoc
          ([
             ("source", `String (source_to_string source));
             ("path", `String dir);
             ("exists", `Bool exists);
             ("entry_count", `Int count);
          ]
          @ metadata_fields
          @ coverage_gap_fields
          @ freshness_fields ~now latest_ts
          @ source_health_fields ~now ~exists ~entry_count:count ~latest_ts
              ~freshness_slo_s
              ~optional_when_missing:(source_optional_when_missing source)
              ~read_error ?coverage_gap ()),
        count )
  in
  let source_summaries = List.map source_json_and_count all_sources in
  let total_entries =
    List.fold_left (fun acc (_json, count) -> acc + count) 0 source_summaries
  in
  let json = `Assoc [
    ("generated_at", `String (Masc_domain.iso8601_of_unix_seconds now));
    ("sources", `List (List.map fst source_summaries));
    ("coverage_gaps", `List coverage_gaps);
    ("total_entries", `Int total_entries);
  ] in
  { json; next_change_at_unix = !next_change; read_failed = !read_failed }

let summary_json ?keeper_keepalive_interval_s ?keeper_metric_producer_active
    ~masc_root () =
  (observe_summary ~now:(Unix.gettimeofday ()) ?keeper_keepalive_interval_s
     ?keeper_metric_producer_active ~masc_root ()).json

module For_testing = struct
  let trajectory_tool_call_summary_stats ~masc_root =
    trajectory_tool_call_summary_stats (discover_trajectory_keeper_dirs masc_root)

  let reset_trajectory_summary_cache_for_testing =
    reset_trajectory_summary_cache_for_testing
end

(* For [Heap_roots]: walk the table under its own lock, so the diagnostic
   never counts a bucket array another domain is resizing. Never called from
   inside this module's critical sections; the lock is not reentrant. *)
let heap_root walk = Stdlib.Mutex.protect trajectory_summary_cache_mu (fun () -> walk (Obj.repr trajectory_summary_cache))
