(** Dashboard_tool_source_freshness -- source freshness metadata helpers. *)

let tool_call_freshness_slo_s = 300.0

let numeric_ts_field fields name =
  match List.assoc_opt name fields with
  | Some (`Float ts) -> Some ts
  | Some (`Int ts) -> Some (Float.of_int ts)
  | _ -> None

let latest_ts_of_record = function
  | `Assoc fields -> (
      match numeric_ts_field fields "ts_unix" with
      | Some ts -> Some ts
      | None -> (
          match numeric_ts_field fields "ts" with
          | Some ts -> Some ts
          | None -> (
              match numeric_ts_field fields "timestamp" with
              | Some ts -> Some ts
              | None -> (
                  match List.assoc_opt "ts_iso" fields with
                  | Some (`String iso) -> Masc_domain.parse_iso8601_opt iso
                  | _ -> None))))
  | _ -> None

let freshness_fields ~now latest_ts =
  match latest_ts with
  | Some ts ->
    [
      ("latest_ts_unix", `Float ts);
      ("latest_ts_iso", `String (Masc_domain.iso8601_of_unix_seconds ts));
      ("latest_age_s", `Float (Stdlib.Float.max 0.0 (now -. ts)));
    ]
  | None ->
    [
      ("latest_ts_unix", `Null);
      ("latest_ts_iso", `Null);
      ("latest_age_s", `Null);
    ]

let coverage_gap_recovered ~latest_ts gap =
  match latest_ts, latest_ts_of_record gap with
  | Some source_ts, Some gap_ts when Stdlib.Float.compare source_ts gap_ts >= 0
    ->
    true
  | _ -> false

let active_coverage_gaps ~latest_ts gaps =
  List.filter (fun gap -> not (coverage_gap_recovered ~latest_ts gap)) gaps

let health_fields ~now ~exists ~entry_count ~latest_ts ~freshness_slo_s
    ?coverage_gap () =
  let health, stale_reason =
    match coverage_gap with
    | Some gap ->
      ( "coverage_gap",
        Safe_ops.json_string ~default:"coverage_gap" "stale_reason" gap )
    | None ->
      if not exists then ("missing", "store_missing")
      else if entry_count = 0 then ("empty", "no_entries")
      else
        match latest_ts with
        | None -> ("empty", "no_entries")
        | Some ts ->
          let latest_age_s = Stdlib.Float.max 0.0 (now -. ts) in
          if Stdlib.Float.compare latest_age_s freshness_slo_s > 0 then
            ("stale", "freshness_slo_exceeded")
          else
            ("ok", "")
  in
  [
    ("health", `String health);
    ( "stale_reason",
      if String.equal stale_reason "" then `Null else `String stale_reason );
  ]

let next_health_change_unix ~now ~exists ~entry_count ~latest_ts
    ~freshness_slo_s ?coverage_gap () =
  match coverage_gap, latest_ts with
  | None, Some ts when exists && entry_count > 0
      && Float.is_finite now && Float.is_finite ts
      && Float.is_finite freshness_slo_s
      && max 0.0 (now -. ts) <= freshness_slo_s ->
      (* Health uses strict [age > slo], so the boundary itself is still
         healthy. One representable instant later consumes that transition. *)
      let deadline = Float.next_after (ts +. freshness_slo_s) infinity in
      if Float.is_finite deadline then Some deadline else None
  | (Some _ | None), (Some _ | None) -> None
;;

let coverage_gaps_for_store ~source_name ~durable_store =
  if String.equal durable_store "" then []
  else
    let masc_root = Filename.dirname durable_store in
    Telemetry_coverage_gap.read_recent ~masc_root ~n:50
    |> List.filter (fun gap ->
         String.equal source_name
           (Safe_ops.json_string ~default:"" "source" gap))

let metadata_fields ~source_name ~source_producer ~dashboard_surface
    ~freshness_slo_s ~durable_store ~count_entries ~latest_record () =
  let now = Unix.gettimeofday () in
  let exists = not (String.equal durable_store "") && Sys.file_exists durable_store in
  let entry_count = if exists then count_entries () else 0 in
  let latest_ts =
    if exists then Option.bind latest_record latest_ts_of_record else None
  in
  let coverage_gaps = coverage_gaps_for_store ~source_name ~durable_store in
  let active_coverage_gaps = active_coverage_gaps ~latest_ts coverage_gaps in
  let coverage_gap =
    List.rev active_coverage_gaps |> List.find_opt (fun _ -> true)
  in
  [
    ("source", `String source_name);
    ("producer", `String source_producer);
    ("durable_store", `String durable_store);
    ("dashboard_surface", `String dashboard_surface);
    ("freshness_slo_s", `Float freshness_slo_s);
    ("entry_count", `Int entry_count);
    ("exists", `Bool exists);
    ("coverage_gaps", `List coverage_gaps);
    ("coverage_gap_count", `Int (List.length coverage_gaps));
    ("active_coverage_gap_count", `Int (List.length active_coverage_gaps));
  ]
  @ freshness_fields ~now latest_ts
  @ health_fields ~now ~exists ~entry_count ~latest_ts ~freshness_slo_s
      ?coverage_gap ()

let keeper_tool_call_io_fields ~dashboard_surface () =
  (* One read of the log's store, so the directory and the count name the
     same store even if the log is initialized again meanwhile. *)
  let store = Keeper_tool_call_log.store () in
  metadata_fields
    ~source_name:"tool_call_io"
    ~source_producer:"keeper_hooks_agent_core|mcp_server_eio_call_tool"
    ~dashboard_surface
    ~freshness_slo_s:tool_call_freshness_slo_s
    ~durable_store:(Option.fold ~none:"" ~some:Dated_jsonl.base_dir store)
    ~count_entries:(fun () -> Option.fold ~none:0 ~some:Dated_jsonl.count_entries store)
    ~latest_record:(Keeper_tool_call_log.read_latest ())
    ()
