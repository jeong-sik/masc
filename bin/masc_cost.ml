(** Report only costs that the ledger can attribute to selected readings. *)

open Printf
open Cost_ledger
open Result.Syntax

type period = Hourly | Daily | Weekly | Monthly | All

let period_of_string = function
  | "hourly" -> Ok Hourly
  | "daily" -> Ok Daily
  | "weekly" -> Ok Weekly
  | "monthly" -> Ok Monthly
  | "all" -> Ok All
  | value -> Error (sprintf "invalid --period %S (expected hourly|daily|weekly|monthly|all)" value)

let period_label = function
  | Hourly -> "hourly"
  | Daily -> "daily"
  | Weekly -> "weekly"
  | Monthly -> "monthly"
  | All -> "all"

let report_window period =
  let now = Time_compat.now () in
  let hours count = Some (now -. 3600. *. float_of_int count, now) in
  match period with
  | Hourly -> hours 1
  | Daily -> hours 24
  | Weekly -> hours (24 * 7)
  | Monthly -> hours (24 * 30)
  | All -> None

let cost_store () =
  Config_dir_resolver.base_path_or_cwd ()
  |> fun base_path -> Cost_ledger.store_of_base_path ~base_path

let show_cost = function
  | None -> "unreported"
  | Some cost -> sprintf "$%.12g" cost

let number = function None -> `Null | Some v -> `Int v
let price_json = function None -> `Null | Some v -> `Float v

let log_cost ~agent ~task_id ~model ~json usage =
  let* row = Cost_ledger.manual_json ~agent ~task_id ~model ~ts_unix:(Time_compat.now ()) usage in
  let store = cost_store () in
  let* () =
    Fun.protect ~finally:(fun () -> Dated_jsonl.close store) (fun () ->
      match Dated_jsonl.append store row with
      | () -> Ok ()
      | exception (Eio.Cancel.Cancelled _ as error) -> raise error
      | exception exn ->
        Error (sprintf "failed to append cost row under %s: %s"
          (Dated_jsonl.base_dir store) (Printexc.to_string exn)))
  in
  if json then
    `Assoc [ "logged", `Bool true; "agent", `String agent
           ; "input_tokens", number usage.input
           ; "output_tokens", number usage.output
           ; "cost_usd", price_json usage.price ]
    |> Yojson.Safe.to_string |> print_endline
  else printf "Cost logged: %s → %s\n" agent (show_cost usage.price);
  Ok ()

type reading = {
  owner : string;
  amounts : observed_usage;
  missing_usage : bool;
}

let read_costs ~agent ~task_id window =
  let store = cost_store () in
  let readings = ref Masc_cost_readings.empty in
  let invalid_rows = ref 0 in
  let note_invalid location reason =
    incr invalid_rows;
    eprintf "Warning: skipped invalid cost row at %s: %s\n" location reason
  in
  let select (row : Cost_ledger.t) amounts =
    if (agent = "" || String.equal row.agent agent)
       && (task_id = "" || row.task_id = Some task_id)
    then
      let missing_usage = match row.usage with
        | Usage_missing | Usage_partial _ -> true
        | Usage_reported _ -> false
      in
      Some { owner = row.agent; amounts; missing_usage }
    else None
  in
  let consume = function
    | Dated_jsonl.Malformed_json { path; line_number; detail } ->
      let location = match line_number with None -> path | Some n -> sprintf "%s:%d" path n in
      note_invalid location detail
    | Dated_jsonl.Parsed json ->
      match Masc_cost_readings.add ~window ~include_manual:true ~select !readings json with
      | Ok result -> readings := result
      | Error detail -> note_invalid (Dated_jsonl.base_dir store) detail
  in
  let result =
    Fun.protect ~finally:(fun () -> Dated_jsonl.close store) (fun () ->
      match window with
      | None -> Dated_jsonl.iter_all_entries_result store consume
      | Some (since, until) ->
        Dated_jsonl.iter_range_entries_result store
          ~since:(Log.format_utc_date_of since) ~until:(Log.format_utc_date_of until) consume)
  in
  let* () = Result.map_error Dated_jsonl.read_error_to_string result in
  let rows, conflicts = Masc_cost_readings.selected !readings in
  Ok (rows, conflicts, !invalid_rows)

type total = {
  entries : int;
  tokens : int option;
  cost : float option;
  missing_usage_entries : int;
  incomplete_token_entries : int;
  missing_cost_entries : int;
}

let empty = {
  entries = 0; tokens = None; cost = None; missing_usage_entries = 0;
  incomplete_token_entries = 0; missing_cost_entries = 0;
}

let add_tokens previous = function
  | None -> Ok previous
  | Some n ->
    let sum = Option.value previous ~default:0 in
    if n > max_int - sum then Error "Token subtotal exceeds the supported integer range"
    else Ok (Some (sum + n))

let add_cost previous = function
  | None -> Ok previous
  | Some v ->
    let next = Option.value previous ~default:0. +. v in
    if Float.is_finite next then Ok (Some next)
    else Error "Cost subtotal exceeds the supported range"

let add total reading =
  let { input; output; price } = reading.amounts in
  let* tokens = add_tokens total.tokens input in
  let* tokens = add_tokens tokens output in
  let* cost = add_cost total.cost price in
  Ok {
    entries = total.entries + 1; tokens; cost;
    missing_usage_entries = total.missing_usage_entries + Bool.to_int reading.missing_usage;
    incomplete_token_entries = total.incomplete_token_entries
      + Bool.to_int (Option.is_none input || Option.is_none output);
    missing_cost_entries = total.missing_cost_entries + Bool.to_int (Option.is_none price);
  }

module Agent_map = Map.Make (String)

let summarize rows =
  let accumulate acc row =
    let* combined, agents = acc in
    let previous = Option.value ~default:empty (Agent_map.find_opt row.owner agents) in
    let* combined = add combined row in
    let* owner = add previous row in
    Ok (combined, Agent_map.add row.owner owner agents)
  in
  let* combined, agents = List.fold_left accumulate (Ok (empty, Agent_map.empty)) rows in
  let order (a, left) (b, right) =
    let by_cost = Option.compare Float.compare right.cost left.cost in
    if by_cost <> 0 then by_cost else String.compare a b
  in
  Ok (combined, List.sort order (Agent_map.bindings agents))

let counts t =
  [ "usage_missing_entries", `Int t.missing_usage_entries
  ; "incomplete_token_entries", `Int t.incomplete_token_entries
  ; "missing_cost_entries", `Int t.missing_cost_entries ]

let agent_json (agent, total) =
  `Assoc (["agent", `String agent; "entries", `Int total.entries;
           "tokens_known", number total.tokens; "cost_usd_known", price_json total.cost]
          @ counts total)

let report ~json ~agent ~task_id ~period =
  let window = report_window period in
  let* readings, conflicts, invalid_rows = read_costs ~agent ~task_id window in
  let* total, agents = summarize readings in
  let period = period_label period in
  let intact = total.entries > 0 && conflicts = 0 && invalid_rows = 0 in
  let complete_cost = intact && total.missing_cost_entries = 0 in
  let complete_tokens = intact && total.incomplete_token_entries = 0 in
  if json then begin
    let time f = match window with None -> `Null | Some bounds -> `Float (f bounds) in
    `Assoc
      ([ "period", `String period; "since_unix", time fst; "until_unix", time snd
       ; "total_entries", `Int total.entries
       ; "total_tokens_known", number total.tokens
       ; "total_cost_usd_known", price_json total.cost
       ; "cost_complete", `Bool complete_cost
       ; "tokens_complete", `Bool complete_tokens
       ; "invalid_rows_skipped", `Int invalid_rows
       ; "conflicting_inference_keys", `Int conflicts
       ; "by_agent", `List (List.map agent_json agents) ] @ counts total)
    |> Yojson.Safe.to_string |> print_endline
  end else begin
    let tokens = function None -> "unreported" | Some n -> Int.to_string n in
    let share amount =
      match total.cost, amount with
      | Some all, Some part when complete_cost && all > 0. -> sprintf " (%.1f%%)" (part /. all *. 100.)
      | (None | Some _), (None | Some _) -> ""
    in
    printf "MASC cost report · %s · %d entries\n" period total.entries;
    printf "Invalid rows skipped: %d · Conflicting inferences: %d\n" invalid_rows conflicts;
    List.iter (fun (name, row) ->
      printf "  %s  %s tokens  %s%s  incomplete tokens=%d  missing prices=%d\n"
        name (tokens row.tokens) (show_cost row.cost) (share row.cost)
        row.incomplete_token_entries row.missing_cost_entries) agents;
    printf "Known subtotals: %s tokens, %s\n" (tokens total.tokens) (show_cost total.cost);
    printf "Complete tokens: %b · Complete cost: %b · Missing usage: %d\n"
      complete_tokens complete_cost total.missing_usage_entries
  end;
  Ok ()
;;

type action =
  | Log
  | Report

let fatal message =
  eprintf "Error: %s\n" message;
  exit 1
;;

let run () =
  let action = ref None in
  let choose next () =
    match !action, next with
    | Some Log, Report | Some Report, Log ->
      raise (Arg.Bad "--log and --report cannot be combined")
    | None, _ | Some Log, Log | Some Report, Report -> action := Some next
  in
  let agent = ref "" in
  let task_id = ref "" in
  let goal_id = ref None in
  let model = ref "" in
  let input_tokens = ref None in
  let output_tokens = ref None in
  let cost_usd = ref None in
  let period = ref None in
  let json_output = ref false in
  let base_path = ref None in
  let specs =
    [ "--log", Arg.Unit (choose Log), "Log a cost entry"
    ; "--report", Arg.Unit (choose Report), "Show cost report"
    ; "--agent", Arg.Set_string agent, "Agent name"
    ; "--task", Arg.Set_string task_id, "Task ID"
    ; "--goal", Arg.String (fun id -> goal_id := Some id),
        "Show confirmation time and settled usage for a Goal's currently exclusive Task IDs"
    ; "--model", Arg.Set_string model, "Model name"
    ; "--input-tokens", Arg.Int (fun value -> input_tokens := Some value), "Input tokens"
    ; "--output-tokens", Arg.Int (fun value -> output_tokens := Some value), "Output tokens"
    ; "--tokens", Arg.Int (fun value -> input_tokens := Some value), "Input tokens (shorthand)"
    ; "--cost", Arg.Float (fun value -> cost_usd := Some value), "Cost in USD"
    ; "--period", Arg.String (fun value -> period := Some value),
        "Rolling period: hourly|daily|weekly|monthly (30 days)|all (default: daily)"
    ; "--json", Arg.Set json_output, "Output as JSON"
    ; "--base-path", Arg.String (fun value -> base_path := Some value),
        "Workspace root (default: cwd with .masc/config, then recorded workspace, then cwd)"
    ]
  in
  Arg.parse specs (fun arg -> raise (Arg.Bad (sprintf "unexpected argument %S" arg))) "masc-cost: Track multi-agent costs\n";
  (* Keep the standalone cwd fallback when neither source names a workspace. *)
  (match Workspace_root.resolve_current ~flag:!base_path with
   | Ok workspace -> Workspace_root.adopt workspace
   | Error (Workspace_root.No_workspace _) -> ()
   | Error (Workspace_root.Unanchored _ | Workspace_root.Not_created _ as error) ->
     fatal (Workspace_root.error_message error));
  match Option.value !action ~default:Report, !goal_id with
  | Log, Some _ -> fatal "--goal is a report option"
  | Report, Some id ->
    if !period <> None || !task_id <> "" || !agent <> "" then
      fatal "--goal uses its own confirmation window and Task membership. Omit --period, --task and --agent.";
    (match Masc_cost_goal.print ~goal_id:id ~json:!json_output with
     | Ok () -> ()
     | Error message -> fatal message)
  | Log, None ->
    if !period <> None then fatal "--period is a report option";
    let usage = { input = !input_tokens; output = !output_tokens; price = !cost_usd } in
    (match log_cost ~agent:(String.trim !agent) ~task_id:(String_util.trim_nonempty !task_id)
             ~model:!model ~json:!json_output usage with
     | Ok () -> ()
     | Error message -> fatal message)
  | Report, None ->
    (match period_of_string (Option.value !period ~default:"daily") with
     | Error message -> fatal message
     | Ok period ->
       let result = report ~json:!json_output ~agent:!agent ~task_id:!task_id ~period in
       (match result with
        | Ok () -> ()
        | Error message -> fatal message))
;;

let () =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    run ())
;;
