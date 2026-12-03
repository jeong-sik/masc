(** Keeper status projections over the current metrics-ledger contract. *)

type metrics_summary =
  { sample_points : int
  ; turn_points : int
  ; heartbeat_points : int
  ; proactive_points : int
  }

type tool_audit_snapshot =
  { latest_tool_names : string list
  ; latest_tool_call_count : int option
  ; latest_action_source : string option
  ; tool_audit_source : string option
  ; tool_audit_at : string option
  }

let metrics_summary_persistence_surface = "keeper_status_metrics"
let metrics_tool_audit_persistence_surface =
  "keeper_status_runtime_keeper_metrics"

let report_persistence_read_drop ~surface ~reason ~path ~detail =
  let reason_wire = Read_drop_reason.to_wire reason in
  Safe_ops.report_persistence_read_drop
    ~on_drop:(fun () ->
      Otel_metric_store.inc_counter
        Otel_metric_store.metric_persistence_read_drops
        ~labels:[ "surface", surface; "reason", reason_wire ]
        ())
    ~surface
    ~reason
    ~path
    ~detail

let report_metrics_summary_read_drop ~reason ~detail =
  report_persistence_read_drop
    ~surface:metrics_summary_persistence_surface
    ~reason
    ~path:"<keeper_metrics_lines>"
    ~detail

let empty_metrics_summary =
  { sample_points = 0
  ; turn_points = 0
  ; heartbeat_points = 0
  ; proactive_points = 0
  }

type tool_audit_read_state =
  | Tool_audit_read
  | Tool_audit_unreadable

let tool_audit_read_field = "tool_audit_read"
let tool_audit_read_error_field = "tool_audit_read_error"

let tool_audit_read_state_to_wire = function
  | Tool_audit_read -> "read"
  | Tool_audit_unreadable -> "unreadable"

let empty_tool_audit_snapshot =
  { latest_tool_names = []
  ; latest_tool_call_count = None
  ; latest_action_source = None
  ; tool_audit_source = None
  ; tool_audit_at = None
  }

let age_seconds_opt ~now_ts timestamp =
  if timestamp <= 0.0 then None else Some (now_ts -. timestamp)

let metrics_summary_to_json (summary : metrics_summary) : Yojson.Safe.t =
  let interaction_points =
    summary.turn_points + summary.proactive_points
  in
  `Assoc
    [ "sample_points", `Int summary.sample_points
    ; "turn_points", `Int summary.turn_points
    ; "heartbeat_points", `Int summary.heartbeat_points
    ; "proactive_points", `Int summary.proactive_points
    ; "window_interactions", `Int interaction_points
    ; ( "intervention_share"
      , Json_util.int_ratio_json summary.proactive_points interaction_points )
    ; ( "intervention_per_turn"
      , Json_util.int_ratio_json summary.proactive_points summary.turn_points )
    ]

let summarize_metrics_lines (lines : string list) : metrics_summary =
  List.fold_left
    (fun acc line ->
      try
        let json =
          match Yojson.Safe.from_string line with
          | `Assoc _ as json -> json
          | _ ->
              report_metrics_summary_read_drop
                ~reason:
                  Read_drop_reason.Invalid_payload
                ~detail:"keeper metrics row is not a JSON object";
              raise Exit
        in
        match Keeper_metrics_record.kind_of_json json with
        | None -> acc
        | Some Keeper_metrics_record.Heartbeat ->
            (match
               Safe_ops.json_float_opt "ts_unix" json,
               Safe_ops.json_string_opt "channel" json
             with
             | Some _, Some "heartbeat" ->
                 { acc with
                   sample_points = acc.sample_points + 1
                 ; heartbeat_points = acc.heartbeat_points + 1
                 }
             | _ -> acc)
        | Some Keeper_metrics_record.Turn ->
            let parsed_channel =
              Option.bind
                (Safe_ops.json_string_opt "channel" json)
                Keeper_world_observation.channel_of_string
            in
            (match
               Safe_ops.json_float_opt "ts_unix" json,
               Safe_ops.json_string_nonempty_opt "trace_id" json,
               parsed_channel
             with
             | Some _, Some _, Some channel ->
                 let is_turn =
                   match channel with
                   | Keeper_world_observation.Reactive -> true
                   | Keeper_world_observation.Scheduled_autonomous -> false
                 in
                 let is_scheduled_autonomous =
                   Keeper_world_observation.is_autonomous channel
                 in
                 { sample_points = acc.sample_points + 1
                 ; turn_points =
                     acc.turn_points + if is_turn then 1 else 0
                 ; heartbeat_points = acc.heartbeat_points
                 ; proactive_points =
                     acc.proactive_points
                     + if is_scheduled_autonomous then 1 else 0
                 }
             | _ -> acc)
      with
      | Exit -> acc
      | Yojson.Json_error detail ->
          report_metrics_summary_read_drop
            ~reason:
              Read_drop_reason.Json_syntax_error
            ~detail;
          acc
      | Yojson.Safe.Util.Type_error (detail, _) ->
          report_metrics_summary_read_drop
            ~reason:
              Read_drop_reason.Invalid_payload
            ~detail;
          acc)
    empty_metrics_summary
    lines

(* The tool audit of a metrics row: a turn row with its tools, their count
   and its time has one. A heartbeat row has none, nor has a row of a kind
   this build does not read. A row that cannot be read at all is reported
   against the Keeper's metrics directory and has none either. *)
let tool_audit_of_metrics_row ~base_dir entry =
  let report_drop ~reason ~detail =
    report_persistence_read_drop
      ~surface:metrics_tool_audit_persistence_surface
      ~reason
      ~path:base_dir
      ~detail
  in
  match entry with
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
      let location =
        match line_number with
        | Some line_number -> Printf.sprintf "%s:%d" path line_number
        | None -> path
      in
      report_drop
        ~reason:Read_drop_reason.Entry_load_error
        ~detail:(Printf.sprintf "%s: %s" location detail);
      None
  | Dated_jsonl.Parsed (`Assoc _ as json) ->
      (match Keeper_metrics_record.kind_of_json json with
       | Some Keeper_metrics_record.Turn ->
           (match
              Json_util.json_string_list_member_strict "tools_used" json,
              Safe_ops.json_int_opt "tool_call_count" json,
              Safe_ops.json_string_nonempty_opt "ts" json
            with
            | Some tools, Some tool_call_count, Some timestamp ->
                Some
                  { latest_tool_names = tools
                  ; latest_tool_call_count = Some tool_call_count
                  ; latest_action_source =
                      Safe_ops.json_string_nonempty_opt "action_source" json
                  ; tool_audit_source = Some "keeper_metrics"
                  ; tool_audit_at = Some timestamp
                  }
            | _ -> None)
       | Some Keeper_metrics_record.Heartbeat | None -> None)
  | Dated_jsonl.Parsed _ ->
      report_drop
        ~reason:Read_drop_reason.Invalid_payload
        ~detail:"keeper metrics row is not a JSON object";
      None

(* The tool audit of the newest turn row of a Keeper's metrics store. The
   store keeps it in memory in the process that writes the store
   ([Dated_jsonl.Store.facts]): the turn row a Keeper's turn appends replaces
   it, and a heartbeat row leaves it as it is. *)
let newest_turn_tool_audit : tool_audit_snapshot option Dated_jsonl.fact =
  Dated_jsonl.newest_selected
    ~name:"keeper_turn_tool_audit"
    ~select:tool_audit_of_metrics_row

let latest_tool_audit_snapshot_from_files config ~keeper_name =
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  match Dated_jsonl.read_fact store newest_turn_tool_audit with
  | Fact_cell.Held snapshot
  | Fact_cell.Read_and_kept snapshot
  | Fact_cell.Read_not_kept snapshot -> Ok snapshot
  | Fact_cell.Read_failed error ->
    report_persistence_read_drop
      ~surface:metrics_tool_audit_persistence_surface
      ~reason:Read_drop_reason.Entry_load_error
      ~path:(Dated_jsonl.base_dir store)
      ~detail:(Dated_jsonl.read_error_to_string error);
    Error error

(* How many of a Keeper's newest metrics rows the Keeper list's recent tools
   and the metrics chart look at. One number, so the two share one fact. *)
let recent_metrics_row_count = 120

type metrics_views =
  { tool_names : string list option Atomic.t
  ; activity : Yojson.Safe.t list Weak.t option Atomic.t
  }

(* Those rows as text, oldest first. The store keeps them in memory in the
   process that writes the store, as it keeps the tool audit: every row
   appended moves the window by one. They are text and not JSON because 120
   parsed rows of 2.8 kB took four times the memory of their text. *)
type newest_metrics_observation = string list * metrics_views

let newest_metrics_lines : newest_metrics_observation Dated_jsonl.fact =
  Dated_jsonl.last_lines_with_view
    ~name:"keeper_metrics_newest_lines"
    ~count:recent_metrics_row_count
    ~make_view:(fun () -> { tool_names = Atomic.make None; activity = Atomic.make None })

let newest_metrics_observation config ~keeper_name =
  let store = Keeper_types_support.keeper_metrics_store config keeper_name in
  match Dated_jsonl.read_fact store newest_metrics_lines with
  | Fact_cell.Held window
  | Fact_cell.Read_and_kept window
  | Fact_cell.Read_not_kept window -> Ok window
  | Fact_cell.Read_failed error -> Error error

let lines_of_observation (lines, _) = lines

let newest_metrics_lines_result config ~keeper_name =
  Result.map lines_of_observation (newest_metrics_observation config ~keeper_name)

module Tool_name_set = Set.Make (String)

let merge_tool_name_lists primary secondary =
  let add (seen, rev_acc) raw_name =
    let name = String.trim raw_name in
    if name = "" || Tool_name_set.mem name seen
    then seen, rev_acc
    else Tool_name_set.add name seen, name :: rev_acc
  in
  let _, rev_acc =
    List.fold_left add (Tool_name_set.empty, []) (List.concat [ primary; secondary ])
  in
  List.rev rev_acc
;;

let tool_names_of_recent_json (json : Yojson.Safe.t) =
  match Keeper_metrics_record.kind_of_json json with
  | Some Keeper_metrics_record.Turn ->
      Json_util.get_string_list json "tools_used"
  | Some Keeper_metrics_record.Heartbeat | None -> []
;;

(* The walk stops as soon as [limit] names are collected, which the newest
   rows usually supply. Rows are parsed one at a time, newest first, and a row
   the walk never reaches is never parsed. Parsing the whole window is costly:
   measured 2026-09-07 on a live server, those trees were 4.40 GB, 5.3% of the
   process's allocation, and the caller hands in 120 rows per Keeper on every
   operator snapshot.

   A malformed row the walk does reach warns with the message and printed row
   number that [Fs_compat.parse_jsonl_line] gives it; the whole-window parse
   uses that parser too. A malformed row past the stopping point does not warn;
   this function reports the recent tool names and is not the ledger's
   validator. *)
let read_recent_tool_names ~limit ~on_malformed (lines : string list) =
  let newest_first = List.rev (Fs_compat.number_jsonl_lines lines) in
  let rec loop acc remaining = function
    | _ when remaining <= 0 -> List.rev acc
    | [] -> List.rev acc
    | (line_no, row) :: rest ->
        let tools =
          match
            Fs_compat.parse_jsonl_line
              ~source:"operator_tool_audit_keeper_metrics"
              ~line_no
              row
          with
          | Some json -> tool_names_of_recent_json json
          | None ->
            on_malformed ();
            []
        in
        let merged = merge_tool_name_lists (List.rev acc) tools in
        let capped =
          if List.length merged <= limit
          then merged
          else List.filteri (fun idx _ -> idx < limit) merged
        in
        loop (List.rev capped) (limit - List.length capped) rest
  in
  loop [] limit newest_first
;;

let recent_tool_name_limit = 8

let collect_recent_tool_names ?(limit = recent_tool_name_limit) lines =
  read_recent_tool_names ~limit ~on_malformed:(fun () -> ()) lines

let recent_tool_names (lines, { tool_names = known; _ }) =
  match Atomic.get known with
  | Some names -> names
  | None ->
      let malformed = ref false in
      let names =
        read_recent_tool_names
          ~limit:recent_tool_name_limit
          ~on_malformed:(fun () -> malformed := true)
          lines
      in
      (* Concurrent readers can compute the same names. They publish only to
         this observation. A read that encountered a malformed row must still
         report it on its next visit. *)
      if not !malformed then Atomic.set known (Some names);
      names

(* How many of those rows the recent activity of a Keeper row shows. *)
let recent_activity_row_count = 5

let last_activity_lines lines =
  List.drop (max 0 (List.length lines - recent_activity_row_count)) lines

(* The rows the recent activity shows, oldest first: the end of the kept
   lines. [newest_lines] is the Keeper's strict read. This reader shows the
   rows it can, so a store the strict read refused is read as it was before the lines
   were kept: its newest [recent_activity_row_count] rows, passing over a
   directory entry that is not the store's.

   That read asks for no more rows than are shown. It opens day files from
   the newest back until it has them, and a day file it cannot read raises.
   Asking for all [recent_metrics_row_count] rows took it back to the very
   file the strict read had refused, and the raise lost the Keeper's whole
   row. *)
let recent_activity_lines config ~keeper_name ~newest_lines =
  match newest_lines with
  | Ok lines -> last_activity_lines lines
  | Error (_ : Dated_jsonl.read_error) ->
    Dated_jsonl.read_recent_lines
      (Keeper_types_support.keeper_metrics_store config keeper_name)
      recent_activity_row_count

let parse_activity lines =
  let parsed, malformed =
    Fs_compat.parse_jsonl_lines ~source:"operator_recent_keeper_metrics" lines
  in
  let rows =
    List.filter (fun json -> Option.is_some (Keeper_metrics_record.kind_of_json json)) parsed
  in
  rows, malformed

let recent_activity_rows config ~keeper_name ~newest_metrics =
  match newest_metrics with
  | Ok (lines, views) ->
    (match Option.bind (Atomic.get views.activity) (fun weak -> Weak.get weak 0) with
     | Some rows -> Ok rows
     | None ->
       let rows, malformed = parse_activity (last_activity_lines lines) in
       if malformed = 0 then begin
         (* Only responses retain the trees. Publish a filled weak cell so
            readers on other domains never race a writer to the same cell. *)
         let weak = Weak.create 1 in
         Weak.set weak 0 (Some rows);
         Atomic.set views.activity (Some weak)
       end;
       Ok rows)
  | Error error ->
    (match recent_activity_lines config ~keeper_name ~newest_lines:(Error error) with
     | lines -> Ok (fst (parse_activity lines))
     | exception ((Sys_error _ | End_of_file | Unix.Unix_error _) as exn) ->
       Error (Printexc.to_string exn))
