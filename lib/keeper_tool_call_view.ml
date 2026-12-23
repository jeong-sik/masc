(* See keeper_tool_call_view.mli. *)

let ( let* ) = Result.bind

type line_range = Keeper_file_change_evidence.line_range

type file_target =
  { path : string
  ; lines : line_range option
  }

type outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed
[@@deriving enumerate]

type failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled
[@@deriving enumerate]

type execution_mode =
  | Concurrent
  | Serial
[@@deriving enumerate]

let outcome_of_recorded : Tool_result.recorded_call_outcome -> outcome = function
  | Tool_result.Recorded_succeeded -> Succeeded
  | Tool_result.Recorded_deferred -> Deferred
  | Tool_result.Recorded_failed -> Failed
  | Tool_result.Recorded_unsettled -> Unsettled
  | Tool_result.Recorded_malformed -> Malformed
;;

let failure_class_of_tool_result : Tool_result.tool_failure_class -> failure_class = function
  | Tool_result.Dependency_unavailable -> Dependency_unavailable
  | Tool_result.Policy_rejection -> Policy_rejection
  | Tool_result.Runtime_failure -> Runtime_failure
  | Tool_result.Workflow_rejection -> Workflow_rejection
  | Tool_result.Operator_cancelled -> Operator_cancelled
;;

let execution_mode_of_contract : Agent_core.Tool_contract.execution_mode -> execution_mode = function
  | Agent_core.Tool_contract.Concurrent -> Concurrent
  | Agent_core.Tool_contract.Serial -> Serial
;;

type row =
  { ts : float
  ; tool : string
  ; execution_id : string option
  ; tool_use_id : string option
  ; turn_kind : string option
  ; duration_ms : float option
  ; outcome : outcome
  ; failure_class : failure_class option
  ; execution_mode : execution_mode option
  ; batch_index : int option
  ; batch_size : int option
  ; definition_source : string option
  ; input_json : string
  ; output : string
  ; result_bytes : int option
  ; truncated_to : int option
  ; file_target : file_target option
  ; record_kind : Keeper_tool_call_log.record_kind
  ; turn_ref : Ids.Turn_ref.t option
  ; input_fingerprint : string option
  }

(* A key that is absent and a key that is null say the same thing. *)
let member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | None | Some `Null -> None
     | Some value -> Some value)
  | _ -> None
;;

let wrong_type key expected = Error (Printf.sprintf "%s must be %s" key expected)

let string_opt key json =
  match member key json with
  | None -> Ok None
  | Some (`String s) -> if String.trim s = "" then Ok None else Ok (Some s)
  | Some _ -> wrong_type key "a string"
;;

let float_opt key json =
  match member key json with
  | None -> Ok None
  | Some (`Float f) when Float.is_finite f -> Ok (Some f)
  | Some (`Int i) -> Ok (Some (float_of_int i))
  | Some _ -> wrong_type key "a finite number"
;;

let int_opt key json =
  match member key json with
  | None -> Ok None
  | Some (`Int i) -> Ok (Some i)
  | Some _ -> wrong_type key "an integer"
;;

let required key = function
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s is missing" key)
;;

let line_range_of_json json =
  let* start_line = int_opt "start_line" json in
  let* end_line = int_opt "end_line" json in
  let* start_line = required "start_line" start_line in
  let* end_line = required "end_line" end_line in
  Keeper_file_change_evidence.line_range ~start_line ~end_line
;;

let file_target_of_json json =
  let* path = string_opt "path" json in
  let* path = required "file_target.path" path in
  match member "lines" json with
  | None -> Ok { path; lines = None }
  | Some (`Assoc _ as lines) ->
    let* lines = line_range_of_json lines in
    Ok { path; lines = Some lines }
  | Some _ -> wrong_type "file_target.lines" "an object"
;;

let failure_class_of_json json =
  match member "failure_class" json with
  | None -> Ok None
  | Some (`String name) ->
    (match Tool_result.tool_failure_class_of_string name with
     | Some class_ -> Ok (Some (failure_class_of_tool_result class_))
     | None -> Error (Printf.sprintf "failure_class %S is not a failure class" name))
  | Some _ -> wrong_type "failure_class" "a string"
;;

let execution_mode_of_json json =
  match member "execution_mode" json with
  | None -> Ok None
  | Some value ->
    (match Agent_core.Tool_contract.execution_mode_of_yojson value with
     | Ok mode -> Ok (Some (execution_mode_of_contract mode))
     | Error detail -> Error (Printf.sprintf "execution_mode: %s" detail))
;;

let file_target_field json =
  match member "file_target" json with
  | None -> Ok None
  | Some (`Assoc _ as target) -> Result.map Option.some (file_target_of_json target)
  | Some _ -> wrong_type "file_target" "an object"
;;

let record_kind_field json =
  match member "record_kind" json with
  | None -> Ok Keeper_tool_call_log.Tool_call
  | Some (`String name) ->
    (match Keeper_tool_call_log.record_kind_of_string name with
     | Some kind -> Ok kind
     | None -> Error (Printf.sprintf "record_kind %S is not a record kind" name))
  | Some _ -> wrong_type "record_kind" "a string"
;;

let row_of_json json =
  match json with
  | `Assoc _ ->
    let* ts = float_opt "ts" json in
    let* ts = required "ts" ts in
    let* tool = string_opt "tool" json in
    let* tool = required "tool" tool in
    let* execution_id = string_opt "execution_id" json in
    let* tool_use_id = string_opt "tool_use_id" json in
    let* turn_kind = string_opt "turn_kind" json in
    let* duration_ms = float_opt "duration_ms" json in
    let* failure_class = failure_class_of_json json in
    let* execution_mode = execution_mode_of_json json in
    let* batch_index = int_opt "batch_index" json in
    let* batch_size = int_opt "batch_size" json in
    let* definition_source = string_opt "definition_source" json in
    let* result_bytes = int_opt "result_bytes" json in
    let* truncated_to = int_opt "truncated_to" json in
    let* file_target = file_target_field json in
    let* record_kind = record_kind_field json in
    let* trace_id = string_opt "trace_id" json in
    let* keeper_turn_id = int_opt "keeper_turn_id" json in
    let* input_fingerprint = string_opt "input_fingerprint" json in
    let turn_ref = Keeper_tool_call_log_context.turn_ref_of_ids ~trace_id ~keeper_turn_id in
    let input_json =
      match member "input" json with
      | None -> "null"
      | Some value -> Yojson.Safe.to_string value
    in
    let output =
      match member "output" json with
      | None -> ""
      | Some (`String s) -> s
      | Some value -> Yojson.Safe.to_string value
    in
    Ok
      { ts
      ; tool
      ; execution_id
      ; tool_use_id
      ; turn_kind
      ; duration_ms
      ; outcome = outcome_of_recorded (Tool_result.recorded_call_outcome json)
      ; failure_class
      ; execution_mode
      ; batch_index
      ; batch_size
      ; definition_source
      ; input_json
      ; output
      ; result_bytes
      ; truncated_to
      ; file_target
      ; record_kind
      ; turn_ref
      ; input_fingerprint
      }
  | _ -> Error "a tool call row must be a JSON object"
;;

type source_status =
  { latest_ts : float option
  ; latest_age_s : float option
  ; coverage_gaps : Yojson.Safe.t list
  ; health : string
  ; stale_reason : string
  }

let source_status ?period ~masc_root ~keeper_name ~now entries =
  let latest_ts =
    List.fold_left
      (fun acc json ->
        match Safe_ops.json_float_opt "ts" json with
        | Some ts ->
          (match acc with
           | Some existing when existing >= ts -> acc
           | Some _ | None -> Some ts)
        | None -> acc)
      None
      entries
  in
  let latest_age_s =
    match latest_ts with
    | Some ts -> Some (max 0.0 (now -. ts))
    | None -> None
  in
  let coverage_gaps =
    Telemetry_coverage_gap.read_recent ~masc_root ~n:32
    |> List.filter (fun gap ->
      String.equal "tool_call_io" (Safe_ops.json_string ~default:"" "source" gap)
      &&
      (match Safe_ops.json_string_opt "keeper_name" gap with
       | Some gap_keeper -> String.equal gap_keeper keeper_name
       | None -> true)
      &&
      (* A gap logged outside the period lost no row of it. A gap with no
         timestamp cannot be placed, so it stands as before. *)
      match period, Safe_ops.json_float_opt "ts" gap with
      | Some (from, until), Some ts -> ts >= from && ts < until
      | Some _, None | None, _ -> true)
  in
  let latest_gap = List.rev coverage_gaps |> List.find_opt (fun _ -> true) in
  let health, stale_reason =
    Keeper_status_runtime.keeper_tool_call_source_health
      ~gap:
        (Option.map
           (fun gap ->
             ( Safe_ops.json_float_opt "ts" gap
             , Safe_ops.json_string ~default:"coverage_gap" "stale_reason" gap ))
           latest_gap)
      ~latest_ts
      ~latest_age_s
      ~freshness_slo_s:Dashboard_tool_source_freshness.tool_call_freshness_slo_s
  in
  { latest_ts; latest_age_s; coverage_gaps; health; stale_reason }
;;

type error =
  | Store_unavailable of string
  | Row_unreadable of string
  | Invalid_request of string

let error_message = function
  | Store_unavailable detail -> detail
  | Row_unreadable detail -> detail
  | Invalid_request detail -> detail
;;

type page =
  { keeper : string
  ; count : int
  ; status : source_status
  ; rows : row list
  }

(* Names the row a refusal is about: its execution id, else its timestamp. *)
let row_label json =
  match member "execution_id" json, member "ts" json with
  | Some (`String id), _ -> Printf.sprintf "execution_id %s" id
  | _, Some ((`Float _ | `Int _) as ts) -> Printf.sprintf "ts %s" (Yojson.Safe.to_string ts)
  | _, _ -> "a row with no execution_id or ts"
;;

let row_refusal json detail =
  Row_unreadable (Printf.sprintf "tool call row %s: %s" (row_label json) detail)
;;

let rows_of_entries entries =
  List.fold_left
    (fun acc json ->
      let* rows = acc in
      match row_of_json json with
      | Ok row -> Ok (row :: rows)
      | Error detail -> Error (row_refusal json detail))
    (Ok [])
    entries
  |> Result.map List.rev
;;

let read_page ~config ~keeper_name ~limit =
  match Keeper_tool_call_log.read_recent ~keeper_name ~n:limit () with
  | Error (Keeper_tool_call_log.Index_unavailable detail) -> Error (Store_unavailable detail)
  | Ok raw ->
    let entries = List.map Keeper_tool_definition_source.annotate_row raw in
    let* rows = rows_of_entries entries in
    let status =
      source_status
        ~masc_root:(Workspace.masc_dir config)
        ~keeper_name
        ~now:(Time_compat.now ())
        entries
    in
    Ok { keeper = keeper_name; count = List.length rows; status; rows }
;;

type window =
  { entries : row list
  ; truncated : bool
  ; ledger_from : float option
  }

let read_between ~keeper_name ~from ~until ~limit =
  if until < from then Error (Invalid_request "the window ends before it starts")
  else
    match Keeper_tool_call_log.read_between ~keeper_name ~from ~until ~limit () with
    | Error (Keeper_tool_call_log.Index_unavailable detail) -> Error (Store_unavailable detail)
    | Ok { Keeper_tool_call_index.entries; truncated; ledger_from } ->
      let* entries = rows_of_entries (List.map Keeper_tool_definition_source.annotate_row entries) in
      Ok { entries; truncated; ledger_from }
;;

let ledger_from () =
  (* An empty window reads no row. *)
  match Keeper_tool_call_log.read_between ~from:0. ~until:0. ~limit:1 () with
  | Error (Keeper_tool_call_log.Index_unavailable detail) -> Error (Store_unavailable detail)
  | Ok { Keeper_tool_call_index.ledger_from; entries = _; truncated = _ } -> Ok ledger_from
;;

let fold_spans ~spans ~wants ~init ~f =
  let step acc ~keeper_name json =
    f acc ~keeper_name (Result.map_error (row_refusal json) (row_of_json json))
  in
  Keeper_tool_call_log.fold_spans ~spans ~wants ~init ~f:step
  |> Result.map_error (fun (Keeper_tool_call_log.Index_unavailable detail) ->
    Store_unavailable detail)
;;

let default_limit = 50
let max_limit = 200
let max_execution_ids = 200

let read_by_execution_ids ~config ~keeper_name ~execution_ids =
  let blank = List.exists (fun id -> String.trim id = "") execution_ids in
  let distinct =
    List.length (List.sort_uniq String.compare execution_ids)
    = List.length execution_ids
  in
  if List.length execution_ids > max_execution_ids || blank || not distinct
  then
    Error
      (Invalid_request
         (Printf.sprintf
            "execution ids must be up to %d distinct non-blank strings"
            max_execution_ids))
  else (
    let store =
      Dated_jsonl.open_store
        (Dated_jsonl.Store.at
           (Workspace.dated_store_root config)
           Dated_jsonl.Store.Root.Tool_calls)
    in
    match Keeper_tool_call_index.by_execution_ids ~store ~keeper_name ~execution_ids with
    | Error detail -> Error (Store_unavailable detail)
    | Ok raw -> rows_of_entries (List.map Keeper_tool_definition_source.annotate_row raw))
;;
