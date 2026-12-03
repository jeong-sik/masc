(** Evidence rows and report assembly for the coding-outcome eval.

    [scripts/harness_coding_eval.sh] appends one JSON row per run to
    [runs.jsonl]; this module decodes those rows, maps them onto
    {!Masc.Eval_harness.eval_run}, and assembles the suite result through
    [summarize_runs] / [compute_pass_at_k]. The pass verdict is carried in
    from the runner's verify execution — nothing here re-judges
    an outcome, and a row whose [passed] disagrees with its own
    [status]/[verify_exit] is a decode error, not a repair. *)

open Masc

type run_status =
  | Run_ok
  | Run_timeout
  | Run_provider_error
  | Run_transport_error

let run_status_to_string = function
  | Run_ok -> "ok"
  | Run_timeout -> "timeout"
  | Run_provider_error -> "provider_error"
  | Run_transport_error -> "transport_error"
;;

let run_status_of_string_opt = function
  | "ok" -> Some Run_ok
  | "timeout" -> Some Run_timeout
  | "provider_error" -> Some Run_provider_error
  | "transport_error" -> Some Run_transport_error
  | _ -> None
;;

type memory_mode = Seeded | Verified | Filtered | Source_bound | Off

let memory_mode_to_string = function
  | Seeded -> "seeded"
  | Verified -> "verified"
  | Filtered -> "filtered"
  | Source_bound -> "source-bound"
  | Off -> "off"
;;

let memory_mode_of_string = function
  | "seeded" -> Ok Seeded
  | "verified" -> Ok Verified
  | "filtered" -> Ok Filtered
  | "source-bound" -> Ok Source_bound
  | "off" -> Ok Off
  | value -> Error (Printf.sprintf "unknown memory_mode: %S" value)
;;

type token_counts = { input : int; output : int }

type receipt_usage =
  | Unscoped_keeper_snapshot of float option
  | No_settled_measurement
  | Partial_responses of { responses : int; tokens : token_counts }
  | Accounted of { tokens : token_counts; cost_usd : float option }

(** The external grader and the worker's check have different producers. An
    older row can prove an artifact passed while leaving the check unknown. *)
type worker_check =
  | No_check_receipt
  | Not_required
  | Not_run
  | Check_unreported
  | Ran of { exit_code : int; tool_use_id : string; workspace_version : string }

let sha256_hex value =
  String.length value = 64
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) value
;;

let worker_check_of_json = function
  | None | Some `Null -> Ok No_check_receipt
  | Some (`Assoc fields) ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "state", `String "not_required" ] -> Ok Not_required
     | [ "state", `String "not_run" ] -> Ok Not_run
     | [ "state", `String "unreported" ]
     | [ "reason", `String _; "state", `String "unreported" ] -> Ok Check_unreported
     | [ "exit_code", `Int exit_code; "state", `String "ran";
         "tool_use_id", `String tool_use_id; "workspace_version", `String workspace_version ]
       when exit_code >= 0 && exit_code <= 255 && String.trim tool_use_id <> ""
            && sha256_hex workspace_version ->
       Ok (Ran { exit_code; tool_use_id; workspace_version })
     | _ -> Error "worker_check has an unknown state or invalid evidence")
  | Some _ -> Error "worker_check must be a receipt object or null"
;;

type episode_duration = Elapsed_ms of int | Legacy_reversed_clock of int

type row = {
  case_id : string;
  run_index : int;
  run_id : string;
  operation_id : Keeper_operation_id.t option;
  (* The accepted chat operation, observed from the admission response. None
     means no accepted identity was observed; never reconstructed from run_id. *)
  provider : string;
  model : string;
  experiment_digest : string;
  memory_mode : memory_mode;
  status : run_status;
  verify_exit : int option;
  regression_exit : int option;
  (* Deterministic trajectory signals the harness records by comparing the
     graded workspace against the case's pristine copy (content diff, never
     output parsing): how many pristine source files the candidate changed, and
     how many of the reference-solution target files it changed. They split a
     verify-red run into gave-up / off-target / wrong-solution without guessing.
     [build_exit] is the optional build-probe exit code that further separates a
     non-compiling edit from a wrong one. Absent on rows the harness did not
     instrument, which degrade to the coarse [Verify_red] bucket. *)
  edited_source_files : int option;
  edited_target_files : int option;
  build_exit : int option;
  passed : bool;
  worker_check : worker_check;
  duration : episode_duration;
  started_at : float;
  recorded_at : float;
  tool_calls : string list;
  usage : receipt_usage;
  error : string option;
}

let row_keys =
  [ "case_id"
  ; "run_index"
  ; "run_id"
  ; "operation_id"
  ; "provider"
  ; "model"
  ; "experiment_digest"
  ; "memory_mode"
  ; "status"
  ; "verify_exit"
  ; "regression_exit"
  ; "edited_source_files"
  ; "edited_target_files"
  ; "build_exit"
  ; "worker_check"
  ; "passed"
  ; "duration_ms"
  ; "started_at"
  ; "recorded_at"
  ; "tool_calls"
  ; "input_tokens"
  ; "output_tokens"
  ; "usage_scope"
  ; "observed_response_usage"
  ; "cost_usd"
  ; "error"
  ]
;;

let partial_response_usage operation_id fields =
  match operation_id, List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
  | Some operation,
    [ "input_tokens", `Int input; "operation_id", `String owner;
      "output_tokens", `Int output; "responses", `Int responses ]
    when String.equal owner (Keeper_operation_id.to_string operation)
         && responses > 0 && input >= 0 && output >= 0 ->
    Ok (Partial_responses {responses; tokens = {input; output}})
  | _ -> Error "response subtotal needs its admitted operation, response count and token counts"
;;

let row_of_json json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let names = List.map fst fields in
    let* () =
      if List.length names = List.length (List.sort_uniq String.compare names)
      then Ok ()
      else Error "run row has duplicate object keys"
    in
    let unknown =
      fields |> List.filter (fun (key, _) -> not (List.mem key row_keys)) |> List.map fst
    in
    let* () =
      if unknown = []
      then Ok ()
      else
        Error
          (Printf.sprintf
             "run row has undeclared key(s): %s"
             (String.concat ", " unknown))
    in
    let str name =
      match List.assoc_opt name fields with
      | Some (`String value) when String.trim value <> "" -> Ok value
      | Some _ -> Error (Printf.sprintf "%s must be a non-empty string" name)
      | None -> Error (Printf.sprintf "%s is missing" name)
    in
    let int name =
      match List.assoc_opt name fields with
      | Some (`Int value) -> Ok value
      | Some _ -> Error (Printf.sprintf "%s must be an integer" name)
      | None -> Error (Printf.sprintf "%s is missing" name)
    in
    let opt_int name =
      match List.assoc_opt name fields with
      | None | Some `Null -> Ok None
      | Some (`Int value) -> Ok (Some value)
      | Some _ -> Error (Printf.sprintf "%s must be an integer or null" name)
    in
    let opt_float name =
      match List.assoc_opt name fields with
      | None | Some `Null -> Ok None
      | Some (`Float value) -> Ok (Some value)
      | Some (`Int value) -> Ok (Some (float_of_int value))
      | Some _ -> Error (Printf.sprintf "%s must be a number or null" name)
    in
    let opt_str name =
      match List.assoc_opt name fields with
      | None | Some `Null -> Ok None
      | Some (`String value) -> Ok (Some value)
      | Some _ -> Error (Printf.sprintf "%s must be a string or null" name)
    in
    let* case_id = str "case_id" in
    let* run_index = int "run_index" in
    let* run_id = str "run_id" in
    let* operation_id =
      match List.assoc_opt "operation_id" fields with
      | None | Some `Null -> Ok None
      | Some (`String value) ->
        Keeper_operation_id.of_string value |> Result.map Option.some
      | Some _ -> Error "operation_id must be a string or null"
    in
    let* provider = str "provider" in
    let* model = str "model" in
    let* experiment_digest = str "experiment_digest" in
    let* () =
      if sha256_hex experiment_digest
      then Ok ()
      else Error "experiment_digest must be a lowercase SHA256 hex digest"
    in
    let* memory_mode_raw = str "memory_mode" in
    let* memory_mode = memory_mode_of_string memory_mode_raw in
    let* status_raw = str "status" in
    let* status =
      match run_status_of_string_opt status_raw with
      | Some status -> Ok status
      | None ->
        Error
          (Printf.sprintf
             "status must be one of [ok, timeout, provider_error, transport_error], \
              got %S"
             status_raw)
    in
    let* verify_exit = opt_int "verify_exit" in
    let* regression_exit = opt_int "regression_exit" in
    let* edited_source_files = opt_int "edited_source_files" in
    let* edited_target_files = opt_int "edited_target_files" in
    let* build_exit = opt_int "build_exit" in
    let* worker_check = worker_check_of_json (List.assoc_opt "worker_check" fields) in
    let* passed =
      match List.assoc_opt "passed" fields with
      | Some (`Bool value) -> Ok value
      | Some _ -> Error "passed must be a boolean"
      | None -> Error "passed is missing"
    in
    let* duration_ms = int "duration_ms" in
    let* duration =
      if duration_ms >= 0 then Ok (Elapsed_ms duration_ms)
      else if not (List.mem_assoc "started_at" fields) then Ok (Legacy_reversed_clock duration_ms)
      else Error "monotonic duration_ms must be nonnegative" in
    let* recorded_at =
      match List.assoc_opt "recorded_at" fields with
      | Some (`Float value) when Float.is_finite value -> Ok value
      | Some (`Int value) -> Ok (float_of_int value)
      | Some _ -> Error "recorded_at must be a finite number (unix epoch seconds)"
      | None -> Error "recorded_at is missing"
    in
    let* start = opt_float "started_at" in
    let* started_at =
      match start with
      | Some value when Float.is_finite value -> Ok value
      | Some _ -> Error "started_at must be finite"
      (* The earlier producer subtracted its whole-second start from this same end. *)
      | None -> Ok (recorded_at -. (float_of_int duration_ms /. 1000.))
    in
    let* tool_calls =
      match List.assoc_opt "tool_calls" fields with
      | Some (`List items) ->
        let names =
          List.filter_map (function `String name -> Some name | _ -> None) items
        in
        if List.length names = List.length items
        then Ok names
        else Error "tool_calls must be a list of strings"
      | Some _ -> Error "tool_calls must be a list"
      | None -> Error "tool_calls is missing"
    in
    let* input_tokens = opt_int "input_tokens" in
    let* output_tokens = opt_int "output_tokens" in
    let* cost_usd = opt_float "cost_usd" in
    let* () =
      match cost_usd with
      | None -> Ok ()
      | Some cost when Float.is_finite cost && cost >= 0.0 -> Ok ()
      | Some _ -> Error "cost_usd must be finite and nonnegative, or null"
    in
    let* usage =
      match List.assoc_opt "usage_scope" fields, List.assoc_opt "observed_response_usage" fields with
      | None, (None | Some `Null) -> Ok (Unscoped_keeper_snapshot cost_usd)
      | Some `Null, partial when input_tokens = None && output_tokens = None && cost_usd = None ->
        (match partial with
         | None | Some `Null -> Ok No_settled_measurement
         | Some (`Assoc observed) -> partial_response_usage operation_id observed
         | Some _ -> Error "observed_response_usage must be an object or null")
      | Some (`String "settled_keeper_turn"), (None | Some `Null) ->
        let can_have_settled =
          match status with Run_timeout -> false | Run_ok | Run_provider_error | Run_transport_error -> true
        in
        (match operation_id, input_tokens, output_tokens with
         | Some _, Some input, Some output when can_have_settled && input >= 0 && output >= 0 ->
           Ok (Accounted {tokens = {input; output}; cost_usd})
         | _ -> Error "settled_keeper_turn needs an admitted, settled episode and both token counts")
      | _ -> Error "invalid usage_scope or overlapping or unscoped measurements"
    in
    let* error = opt_str "error" in
    (* A run passes only when verify is green AND, if the case declares a
       PASS_TO_PASS regression guard, that guard stayed green too. A case with
       no regression declared leaves [regression_exit] absent, which cannot
       fail the run. *)
    let regression_ok =
      match regression_exit with
      | None -> true
      | Some code -> code = 0
    in
    let derived_passed = status = Run_ok && verify_exit = Some 0 && regression_ok in
    let* () =
      if Bool.equal derived_passed passed
      then Ok ()
      else
        Error
          (Printf.sprintf
             "row %s r%d: passed=%b disagrees with status=%s verify_exit=%s \
              regression_exit=%s — the runner and the row must tell one story"
             case_id
             run_index
             passed
             (run_status_to_string status)
             (match verify_exit with
              | Some code -> string_of_int code
              | None -> "null")
             (match regression_exit with
              | Some code -> string_of_int code
              | None -> "null"))
    in
    Ok
      { case_id
      ; run_index
      ; run_id
      ; operation_id
      ; provider
      ; model
      ; experiment_digest
      ; memory_mode
      ; status
      ; verify_exit
      ; regression_exit
      ; edited_source_files
      ; edited_target_files
      ; build_exit
      ; passed
      ; worker_check
      ; duration
      ; started_at
      ; recorded_at
      ; tool_calls
      ; usage
      ; error
      }
  | _ -> Error "run row must be a JSON object"
;;

let rows_of_jsonl_file path =
  match open_in_bin path with
  | exception Sys_error message -> Error message
  | channel ->
    Fun.protect
      ~finally:(fun () -> close_in_noerr channel)
      (fun () ->
         let rec loop line_number acc =
           match input_line channel with
           | exception End_of_file -> Ok (List.rev acc)
           | line when String.trim line = "" -> loop (line_number + 1) acc
           | line ->
             (match Yojson.Safe.from_string line with
              | exception Yojson.Json_error message ->
                Error (Printf.sprintf "%s:%d: %s" path line_number message)
              | json ->
                (match row_of_json json with
                 | Error message ->
                   Error (Printf.sprintf "%s:%d: %s" path line_number message)
                 | Ok row -> loop (line_number + 1) (row :: acc)))
         in
         loop 1 [])
;;

let scenario_of_case (case : Coding_eval_case.t) : Eval_harness.scenario =
  { id = case.id
  ; name = case.id
  ; description = case.description
  ; category = "coding"
  ; goal = case.prompt
  ; setup_messages = []
  ; expected_outcome = "verify exits 0 on the run workspace"
  ; tool_expectations = []
  ; graders = []
  ; tags = [ Coding_eval_case.level_to_string case.level; case.lang ]
  }
;;

let eval_run_of_row (row : row) : Eval_harness.eval_run =
  let outcome : Trajectory.trajectory_outcome =
    match row.status with
    | Run_ok -> Trajectory.Completed
    | Run_timeout -> Trajectory.Timeout
    | Run_provider_error ->
      Trajectory.Failed (Option.value row.error ~default:"provider_error")
    | Run_transport_error ->
      Trajectory.Failed (Option.value row.error ~default:"transport_error")
  in
  { scenario_id = row.case_id
  ; run_index = row.run_index
  ; trace_id = row.run_id
  ; scores = []
  ; weighted_score = (if row.passed then 1.0 else 0.0)
  ; passed = row.passed
  ; tool_calls_made = row.tool_calls
  ; total_turns = 1 (* one keeper_msg episode is one turn; tool rounds live inside it *)
  ; total_cost_usd = (match row.usage with
      | Accounted {cost_usd; _} -> cost_usd
      | No_settled_measurement | Partial_responses _ | Unscoped_keeper_snapshot _ -> None)
  (* The generic run retains the source delta. Its score and cost calculations
     do not use that field. The elapsed-time report below uses [row.duration]. *)
  ; duration_ms = (match row.duration with Elapsed_ms ms | Legacy_reversed_clock ms -> ms)
  ; outcome
  ; error = row.error
  }
;;

(* Failure taxonomy for the report. Each bucket is decided by a
   typed run signal, never by parsing model output or tool-name strings:

   - [Budget_exceeded] / [Provider_error] / [Transport_error] come from the run
     status (a wall-clock timeout, a provider refusal, a transport fault).
   - [Regressed] uses the PASS_TO_PASS signal: verify went green but a declared
     regression broke.
   - [Gave_up] / [Off_target_edit] / [Wrong_solution] / [Build_failed] split a
     verify-red run by the harness's deterministic file-delta signals -- how
     many pristine source files the candidate changed, how many of them were the
     reference-solution targets, and whether the optional build probe stayed
     green. Nothing is guessed: a run that changed no source is [Gave_up]; one
     that changed source but never the target file is [Off_target_edit]; one
     that changed the target but fails the build probe is [Build_failed], else
     [Wrong_solution].
   - [Verify_red] is the honest fallback for a verify-red run the harness did
     not instrument with those signals (older rows, or a run with no workspace);
     the report degrades to the coarse bucket rather than inventing a finer one. *)
type bucket =
  | Verify_green
  | Regressed
  | Gave_up
  | Off_target_edit
  | Build_failed
  | Wrong_solution
  | Verify_red
  | Budget_exceeded
  | Provider_error
  | Transport_error

let bucket_to_string = function
  | Verify_green -> "verify_green"
  | Regressed -> "regressed"
  | Gave_up -> "gave_up"
  | Off_target_edit -> "off_target_edit"
  | Build_failed -> "build_failed"
  | Wrong_solution -> "wrong_solution"
  | Verify_red -> "verify_red"
  | Budget_exceeded -> "budget_exceeded"
  | Provider_error -> "provider_error"
  | Transport_error -> "transport_error"
;;

let all_buckets =
  [ Verify_green; Regressed; Gave_up; Off_target_edit; Build_failed
  ; Wrong_solution; Verify_red; Budget_exceeded; Provider_error; Transport_error
  ]
;;

let bucket_of_row (row : row) =
  match row.status with
  | Run_ok ->
    if row.passed
    then Verify_green
    else (
      match row.verify_exit, row.regression_exit with
      (* verify went green but the PASS_TO_PASS regression broke: a distinct,
         typed failure the taxonomy names on its own rather than lumping with a
         plain wrong-output run. *)
      | Some 0, Some code when code <> 0 -> Regressed
      | _ ->
        (* verify itself is red: attribute by the deterministic trajectory
           signals when the harness recorded them, else fall back to the coarse
           bucket. [edited_target_files] > 0 means the candidate did edit a file
           the reference fix also edits, so the failure is in its logic (or its
           build); = 0 with some source edited means it edited the wrong place;
           = 0 with nothing edited means it did not attempt the fix. *)
        (match row.edited_target_files, row.edited_source_files with
         | Some target, _ when target > 0 ->
           (match row.build_exit with
            | Some code when code <> 0 -> Build_failed
            | _ -> Wrong_solution)
         | Some 0, Some source when source > 0 -> Off_target_edit
         | Some 0, Some 0 -> Gave_up
         | _ -> Verify_red))
  | Run_timeout -> Budget_exceeded
  | Run_provider_error -> Provider_error
  | Run_transport_error -> Transport_error
;;

(** These are configured model labels from the producer, not an attestation of
    the actual provider model selected after runtime failover. Every statistical
    result belongs to exactly one such cohort and one immutable experiment. *)
type cohort = {
  provider : string;
  model : string;
  memory_mode : memory_mode;
  experiment_digest : string;
}

type usage_basis = Keeper_snapshot | Settled_episode

let usage_basis_of_row row = match row.usage with
  | Unscoped_keeper_snapshot _ -> Keeper_snapshot
  | No_settled_measurement | Partial_responses _ | Accounted _ -> Settled_episode

type cohort_prices =
  | Settled_episode_prices
  | Earlier_snapshot_prices of { reported_episodes : int; reported_usd_subtotal : float }

let usage_basis_name = function
  | Earlier_snapshot_prices _ -> "unscoped_keeper_snapshot"
  | Settled_episode_prices -> "settled_keeper_turn"

module Cohorts = Map.Make (struct
  type t = cohort * usage_basis
  let compare = Stdlib.compare
end)

module Runs = Set.Make (struct
  type t = cohort * string
  let compare = Stdlib.compare
end)
module Repeats = Set.Make (struct
  type t = cohort * string * int
  let compare = Stdlib.compare
end)

type token_summary = {
  observed_episodes : int;
  partial_episodes : int;
  partial_responses : int;
  partial_tokens : token_counts;
  unreported_episodes : int;
  solved_episodes : int;
  known_tokens : token_counts;
}

type acceptance = Accepted | Incomplete | Unreported

let acceptance (case : Coding_eval_case.t) (row : row) =
  match case.worker_check, row.worker_check with
  | Some _, Not_required -> Error ("required worker check marked not_required in " ^ row.run_id)
  | None, (Not_run | Check_unreported | Ran _) ->
    Error ("worker check receipt for an undeclared check in " ^ row.run_id)
  | None, (No_check_receipt | Not_required) ->
    Ok (if row.passed then Accepted else Incomplete)
  | Some _, (No_check_receipt | Check_unreported) ->
    Ok (if row.passed then Unreported else Incomplete)
  | Some _, Not_run -> Ok Incomplete
  | Some _, Ran {exit_code; _} ->
    Ok (if row.passed && exit_code = 0 then Accepted else Incomplete)
;;

type acceptance_counts = { accepted : int; incomplete : int; unreported : int }

let zero_acceptance = { accepted = 0; incomplete = 0; unreported = 0 }

let add_acceptance a b =
  { accepted = a.accepted + b.accepted; incomplete = a.incomplete + b.incomplete;
    unreported = a.unreported + b.unreported }
;;

let count_acceptance counts = function
  | Accepted -> { counts with accepted = counts.accepted + 1 }
  | Incomplete -> { counts with incomplete = counts.incomplete + 1 }
  | Unreported -> { counts with unreported = counts.unreported + 1 }
;;

type duration_summary = { known_ms : int; unmeasured_episodes : int }

let complete_duration timing =
  if timing.unmeasured_episodes = 0 then Some timing.known_ms else None

type cohort_report = {
  cohort : cohort;
  prices : cohort_prices;
  suite : Eval_harness.eval_suite_result;
  bucket_counts : (bucket * int) list;
  unrun_case_ids : string list;
  tokens : token_summary;
  acceptance : acceptance_counts;
  timing : duration_summary;
}

type suite_report = {
  cohorts : cohort_report list;
  case_ids : string list;
}

type cost_summary = {
  observed_runs : int;
  unreported_runs : int;
  known_cost_usd : float;
  total_cost_usd : float option;
  cost_per_solved_task_usd : float option;
}

let cohort_of_row (row : row) : cohort =
  { provider = row.provider; model = row.model; memory_mode = row.memory_mode;
    experiment_digest = row.experiment_digest }
;;

(* The numerator includes failed episodes and their reported retry costs. It is
   complete only when every episode has an observed full cost; no solved episode
   or missing costs leave cost-per-solved unknown, never zero. *)
let summarize_costs (runs : Eval_harness.eval_run list) =
  let observed_runs, known_cost_usd, solved =
    List.fold_left
      (fun (observed, known, solved) (run : Eval_harness.eval_run) ->
         let solved = solved + if run.passed then 1 else 0 in
         match run.total_cost_usd with
         | Some cost -> observed + 1, known +. cost, solved
         | None -> observed, known, solved)
      (0, 0.0, 0)
      runs
  in
  let unreported_runs = List.length runs - observed_runs in
  let total_cost_usd =
    if runs <> [] && unreported_runs = 0 then Some known_cost_usd else None
  in
  let cost_per_solved_task_usd =
    match total_cost_usd with
    | Some cost when solved > 0 -> Some (cost /. float_of_int solved)
    | Some _ | None -> None
  in
  { observed_runs; unreported_runs; known_cost_usd; total_cost_usd;
    cost_per_solved_task_usd }
;;

let summarize_tokens rows ~solved_episodes =
  let add summary tokens =
    let known = summary.known_tokens in
    if tokens.input > max_int - known.input || tokens.output > max_int - known.output then
      Error "cohort token sum exceeds the supported integer range"
    else
      Ok { summary with known_tokens = {input = known.input + tokens.input; output = known.output + tokens.output} }
  in
  let rec sum summary = function
    | [] -> Ok summary
    | row :: rest ->
      let open Result.Syntax in
      let* next =
        match row.usage with
        | Unscoped_keeper_snapshot _ | No_settled_measurement -> Ok summary
        | Partial_responses {responses; tokens} ->
          let* next = add summary tokens in
          if responses > max_int - next.partial_responses then Error "cohort response count exceeds the supported integer range"
          else Ok { next with partial_episodes = next.partial_episodes + 1;
                              partial_responses = next.partial_responses + responses;
                              partial_tokens = {input = next.partial_tokens.input + tokens.input;
                                                output = next.partial_tokens.output + tokens.output} }
        | Accounted {tokens; _} ->
          add { summary with observed_episodes = summary.observed_episodes + 1;
                             unreported_episodes = summary.unreported_episodes - 1 } tokens
      in
      sum next rest
  in
  sum { observed_episodes = 0; unreported_episodes = List.length rows; partial_episodes = 0;
        partial_responses = 0; partial_tokens = {input = 0; output = 0}; solved_episodes; known_tokens = {input = 0; output = 0} } rows
;;

let tokens_per_solved tokens count =
  if tokens.unreported_episodes = 0 && tokens.solved_episodes > 0 then
    Some (float_of_int count /. float_of_int tokens.solved_episodes)
  else None
;;

type resources_per_accepted = {
  episode_ms : float option;
  input_tokens : float option;
  output_tokens : float option;
  usd : float option;
}

let resources_per_accepted (report : cohort_report) (costs : cost_summary) =
  let per_accepted total =
    if report.acceptance.accepted = 0 || report.acceptance.unreported > 0 then None
    else Option.map (fun n -> n /. float_of_int report.acceptance.accepted) total
  in
  let tokens count =
    if report.tokens.unreported_episodes = 0
    then per_accepted (Some (float_of_int count))
    else None
  in
  { episode_ms = per_accepted (Option.map float_of_int (complete_duration report.timing));
    input_tokens = tokens report.tokens.known_tokens.input;
    output_tokens = tokens report.tokens.known_tokens.output;
    usd = per_accepted costs.total_cost_usd }
;;

let build_cohort ~cases ~rows ~k (cohort, usage_basis) =
  let open Result.Syntax in
  let* acceptance =
    List.fold_left (fun counts (row : row) ->
      let* counts = counts in
      match List.find_opt (fun (case : Coding_eval_case.t) -> case.id = row.case_id) cases with
      | None -> Error ("unknown case " ^ row.case_id)
      | Some case -> Result.map (count_acceptance counts) (acceptance case row))
      (Ok zero_acceptance) rows
  in
  let results =
    cases
    |> List.filter_map (fun (case : Coding_eval_case.t) ->
      match List.filter (fun (row : row) -> String.equal row.case_id case.id) rows with
      | [] -> None
      | case_rows ->
        let runs =
          case_rows
          |> List.sort (fun (a : row) b -> compare a.run_index b.run_index)
          |> List.map eval_run_of_row
        in
        Some (Eval_harness.summarize_runs ~scenario:(scenario_of_case case) ~k runs))
  in
  let unrun_case_ids =
    cases
    |> List.filter_map (fun (case : Coding_eval_case.t) ->
      if List.exists (fun (row : row) -> String.equal row.case_id case.id) rows
      then None else Some case.id)
  in
  let total_runs = List.length rows in
  let passed_runs = List.length (List.filter (fun (row : row) -> row.passed) rows) in
  let costs = summarize_costs (List.map eval_run_of_row rows) in
  let* timing, started_at, ended_at =
    List.fold_left (fun timing (row : row) ->
      let* sum, first, last = timing in
      let* sum = match row.duration with
        | Legacy_reversed_clock _ -> Ok { sum with unmeasured_episodes = sum.unmeasured_episodes + 1 }
        | Elapsed_ms ms when ms > max_int - sum.known_ms -> Error "cohort duration exceeds the supported integer range"
        | Elapsed_ms ms -> Ok { sum with known_ms = sum.known_ms + ms } in
      Ok (sum, Float.min first row.started_at, Float.max last row.recorded_at))
      (Ok ({ known_ms = 0; unmeasured_episodes = 0 }, infinity, neg_infinity)) rows
  in
  let suite : Eval_harness.eval_suite_result =
    { suite_name = "coding-eval"
    ; started_at = (if total_runs = 0 then 0.0 else started_at)
    ; ended_at = (if total_runs = 0 then 0.0 else ended_at)
    ; results
    ; overall_pass_rate =
        (if total_runs = 0 then 0.0 else float_of_int passed_runs /. float_of_int total_runs)
    ; total_cost_usd = costs.total_cost_usd
    ; total_runs
    }
  in
  let bucket_counts =
    List.map
      (fun bucket ->
         bucket, List.length (List.filter (fun row -> bucket_of_row row = bucket) rows))
      all_buckets
  in
  let* tokens = summarize_tokens rows ~solved_episodes:passed_runs in
  let* prices = match usage_basis with
    | Settled_episode -> Ok Settled_episode_prices
    | Keeper_snapshot ->
      let reported_episodes, reported_usd_subtotal =
        List.fold_left (fun (count, subtotal) row -> match row.usage with
        | Unscoped_keeper_snapshot (Some value) -> count + 1, subtotal +. value
        | Unscoped_keeper_snapshot None | No_settled_measurement | Partial_responses _ | Accounted _ -> count, subtotal)
        (0, 0.) rows in
      if Float.is_finite reported_usd_subtotal then
        Ok (Earlier_snapshot_prices {reported_episodes; reported_usd_subtotal})
      else Error "earlier Keeper snapshot price subtotal is not finite"
  in
  Ok { cohort; prices; suite; bucket_counts; unrun_case_ids; tokens; acceptance; timing }
;;

let build_suite ~(cases : Coding_eval_case.t list) ~(rows : row list) ~k =
  let open Result.Syntax in
  let case_ids = List.map (fun (case : Coding_eval_case.t) -> case.id) cases in
  let* groups, _, _ =
    List.fold_left
      (fun acc (row : row) ->
         let* groups, run_ids, repeats = acc in
         let cohort = cohort_of_row row in
         let run_id = cohort, row.run_id in
         let repeat = cohort, row.case_id, row.run_index in
         let* () =
           match List.find_opt (fun (case : Coding_eval_case.t) -> case.id = row.case_id) cases with
           | None -> Error (Printf.sprintf "run references unknown case id: %s" row.case_id)
           | Some case when row.passed && Option.is_some case.regression && row.regression_exit = None ->
             Error (Printf.sprintf "passing run %s is missing its required regression result" row.run_id)
           | Some _ -> Ok ()
         in
         if Runs.mem run_id run_ids then
           Error (Printf.sprintf "duplicate cohort run_id: %s" row.run_id)
         else if Repeats.mem repeat repeats then
           Error (Printf.sprintf "duplicate cohort repeat: %s r%d" row.case_id row.run_index)
         else
           let group = cohort, usage_basis_of_row row in
           let prior = match Cohorts.find_opt group groups with Some prior -> prior | None -> [] in
           Ok (Cohorts.add group (row :: prior) groups,
               Runs.add run_id run_ids, Repeats.add repeat repeats))
      (Ok (Cohorts.empty, Runs.empty, Repeats.empty)) rows
  in
  let* cohorts = Cohorts.fold (fun cohort rows acc ->
    let* reports = acc in
    let* report = build_cohort ~cases ~rows:(List.rev rows) ~k cohort in
    Ok (report :: reports)) groups (Ok []) in
  Ok { cohorts = List.rev cohorts; case_ids }
;;

let runs_of_cohort (report : cohort_report) =
  List.concat_map (fun (result : Eval_harness.eval_result) -> result.runs) report.suite.results
;;

let runs_of_report (report : suite_report) = List.concat_map runs_of_cohort report.cohorts

let cost_to_string = function Some cost -> Printf.sprintf "%.6f" cost | None -> "unknown"

let render_report (report : suite_report) =
  let buffer = Buffer.create 2048 in
  let runs = runs_of_report report in
  Buffer.add_string buffer "# Coding outcome evaluation\n\n";
  Buffer.add_string buffer
    (Printf.sprintf "Recorded episodes: %d. Separate cohorts: %d.\n\n"
       (List.length runs) (List.length report.cohorts));
  Buffer.add_string buffer
    "Provider/model are configured labels; they do not attest the selected model after failover.\n\n";
  List.iteri
    (fun index (report : cohort_report) ->
       Buffer.add_string buffer (Printf.sprintf "## Cohort %d\n\n" (index + 1));
       Buffer.add_string buffer
         (Printf.sprintf "Provider: `%s`; model: `%s`; memory: `%s`; experiment: `%s`.\n\n"
            report.cohort.provider report.cohort.model
            (memory_mode_to_string report.cohort.memory_mode) report.cohort.experiment_digest);
       Buffer.add_string buffer (Printf.sprintf "Source for whole-episode usage is `%s`.\n\n" (usage_basis_name report.prices));
       (match report.prices with
        | Settled_episode_prices -> ()
        | Earlier_snapshot_prices {reported_episodes; reported_usd_subtotal} ->
         Buffer.add_string buffer (Printf.sprintf
           "%d earlier Keeper snapshots reported USD %.6f. Their episode costs are unknown.\n\n"
           reported_episodes reported_usd_subtotal));
       Buffer.add_string buffer (Eval_harness.report_to_string report.suite);
       let costs = summarize_costs (runs_of_cohort report) in
       Buffer.add_string buffer
         (Printf.sprintf
            "\n%d episodes reported cost, with %d unreported. The known subtotal is USD %.6f. Full cost in USD is %s. USD per passing artifact is %s.\n"
            costs.observed_runs costs.unreported_runs costs.known_cost_usd
            (cost_to_string costs.total_cost_usd) (cost_to_string costs.cost_per_solved_task_usd));
       let accepted = report.acceptance in
       Buffer.add_string buffer (Printf.sprintf
         "\nArtifact and requested post-edit check together yielded %d accepted, %d incomplete and %d unreported episodes.\n"
         accepted.accepted accepted.incomplete accepted.unreported);
       let per = resources_per_accepted report costs in
       let amount = Option.fold ~none:"unknown" ~some:(Printf.sprintf "%.2f") in
       Buffer.add_string buffer (Printf.sprintf
         "Measured episode durations sum to %d ms. Episodes with unknown elapsed time: %d.\n\n\
          | Resource per accepted episode | Amount |\n| --- | ---: |\n\
          | Episode time (ms) | %s |\n| Keeper input tokens | %s |\n\
          | Keeper output tokens | %s |\n| Cost (USD) | %s |\n"
         report.timing.known_ms report.timing.unmeasured_episodes (amount per.episode_ms) (amount per.input_tokens)
         (amount per.output_tokens) (cost_to_string per.usd));
       let tokens = report.tokens in
       let per_solved count =
         match tokens_per_solved tokens count with
         | Some value -> Printf.sprintf "%.2f" value
         | None -> "unknown"
       in
       Buffer.add_string buffer
         (Printf.sprintf
            "\nKeeper usage is complete for %d episodes. Of %d episodes without complete usage, %d have a subtotal from %d reported responses (%d input and %d output tokens). Across all observations, known usage is %d input and %d output tokens. Across %d passing artifacts, input per passing artifact is %s and output per passing artifact is %s.\n"
            tokens.observed_episodes tokens.unreported_episodes tokens.partial_episodes tokens.partial_responses
            tokens.partial_tokens.input tokens.partial_tokens.output
            tokens.known_tokens.input tokens.known_tokens.output tokens.solved_episodes
            (per_solved tokens.known_tokens.input) (per_solved tokens.known_tokens.output));
       Buffer.add_string buffer "\n### Failure taxonomy (RFC-0396 D5)\n\n";
       List.iter (fun (bucket, count) -> Buffer.add_string buffer
         (Printf.sprintf "- %s: %d\n" (bucket_to_string bucket) count)) report.bucket_counts;
       match report.unrun_case_ids with
       | [] -> ()
       | unrun -> Buffer.add_string buffer
           (Printf.sprintf "\nCases with no recorded runs: %s\n\n" (String.concat ", " unrun)))
    report.cohorts;
  if report.cohorts = [] then
    Buffer.add_string buffer ("No cohort has recorded runs. Corpus cases: "
                              ^ String.concat ", " report.case_ids ^ "\n");
  Buffer.contents buffer
;;

let cost_accounting_fields summary =
  let number = function Some cost -> `Float cost | None -> `Null in
  [ "observed_runs", `Int summary.observed_runs
  ; "unreported_runs", `Int summary.unreported_runs
  ; "known_cost_usd", `Float summary.known_cost_usd
  ; "total_cost_usd", number summary.total_cost_usd ]
;;

let cost_summary_json summary =
  `Assoc (cost_accounting_fields summary
          @ [ "cost_per_solved_task_usd",
              (match summary.cost_per_solved_task_usd with
               | Some cost -> `Float cost
               | None -> `Null) ])
;;

let acceptance_fields counts =
  [ "accepted", `Int counts.accepted; "incomplete", `Int counts.incomplete;
    "unreported", `Int counts.unreported ]
;;

let report_json (report : suite_report) : Yojson.Safe.t =
  let result_json (result : Eval_harness.eval_result) =
    `Assoc
      [ "case_id", `String result.scenario.id
      ; "runs", `Int (List.length result.runs)
      ; "passed_runs", `Int (List.length (List.filter (fun (run : Eval_harness.eval_run) -> run.passed) result.runs))
      ; "pass_at_k", `Float result.pass_at_k
      ; "mean_score", `Float result.mean_score
      ; "consistency", `Float result.consistency
      ; "ci95_low", `Float result.ci95_low
      ; "ci95_high", `Float result.ci95_high
      ; "min_runs_met", `Bool result.min_runs_met
      ; "cost", cost_summary_json (summarize_costs result.runs)
      ]
  in
  let cohort_json (report : cohort_report) =
    let tokens = report.tokens in
    let costs = summarize_costs (runs_of_cohort report) in
    let per = resources_per_accepted report costs in
    let number = function Some value -> `Float value | None -> `Null in
    let per_solved count =
      match tokens_per_solved tokens count with Some value -> `Float value | None -> `Null
    in
    `Assoc
      [ "provider", `String report.cohort.provider
      ; "model", `String report.cohort.model
      ; "memory_mode", `String (memory_mode_to_string report.cohort.memory_mode)
      ; "experiment_digest", `String report.cohort.experiment_digest
      ; "usage_basis", `String (usage_basis_name report.prices)
      ; "unscoped_snapshot_prices", (match report.prices with
          | Settled_episode_prices -> `Null
          | Earlier_snapshot_prices {reported_episodes; reported_usd_subtotal} ->
            `Assoc ["reported_episodes", `Int reported_episodes;
                    "reported_usd_subtotal", `Float reported_usd_subtotal])
      ; "total_runs", `Int report.suite.total_runs
      ; "acceptance_with_worker_check",
        `Assoc (acceptance_fields report.acceptance @
          [ "total_episode_ms", Option.fold ~none:`Null ~some:(fun ms -> `Int ms) (complete_duration report.timing);
            "known_episode_ms", `Int report.timing.known_ms;
            "unmeasured_duration_episodes", `Int report.timing.unmeasured_episodes;
            "episode_ms_per_accepted_episode", number per.episode_ms;
            "input_tokens_per_accepted_episode", number per.input_tokens;
            "output_tokens_per_accepted_episode", number per.output_tokens;
            "cost_usd_per_accepted_episode", number per.usd ])
      ; "overall_pass_rate", `Float report.suite.overall_pass_rate
      ; "cost", cost_summary_json costs
      ; "keeper_tokens", `Assoc
          [ "observed_episodes", `Int tokens.observed_episodes
          ; "unreported_episodes", `Int tokens.unreported_episodes
          ; "partial_episodes", `Int tokens.partial_episodes
          ; "partial_responses", `Int tokens.partial_responses
          ; "partial_input_tokens", `Int tokens.partial_tokens.input
          ; "partial_output_tokens", `Int tokens.partial_tokens.output
          ; "solved_episodes", `Int tokens.solved_episodes
          ; "known_input_tokens", `Int tokens.known_tokens.input
          ; "known_output_tokens", `Int tokens.known_tokens.output
          ; "input_tokens_per_solved_episode", per_solved tokens.known_tokens.input
          ; "output_tokens_per_solved_episode", per_solved tokens.known_tokens.output ]
      ; "results", `List (List.map result_json report.suite.results)
      ; "bucket_counts", `Assoc (List.map
          (fun (bucket, count) -> bucket_to_string bucket, `Int count) report.bucket_counts)
      ; "unrun_case_ids", `List (List.map (fun id -> `String id) report.unrun_case_ids)
      ]
  in
  let runs = runs_of_report report in
  `Assoc
    [ "suite_name", `String "coding-eval"
    ; "model_identity_scope", `String "configured_model"
    ; "cost_basis", `String "settled_keeper_turn"
    ; "total_runs", `Int (List.length runs)
    ; "passed_runs", `Int (List.length (List.filter (fun (run : Eval_harness.eval_run) -> run.passed) runs))
    ; "cost", `Assoc (cost_accounting_fields (summarize_costs runs))
    ; "acceptance_with_worker_check", `Assoc (acceptance_fields
        (List.fold_left (fun acc (cohort : cohort_report) -> add_acceptance acc cohort.acceptance)
           zero_acceptance report.cohorts))
    ; "corpus_case_ids", `List (List.map (fun id -> `String id) report.case_ids)
    ; "cohorts", `List (List.map cohort_json report.cohorts)
    ]
;;
