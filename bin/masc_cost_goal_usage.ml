(** Settled automatic inferences recorded inside one confirmed Goal's window.
    Task membership is supplied by the caller's current registry observation. *)

module Task_ids = Set.Make (String)
module Inferences = Map.Make (struct
  type t = Cost_ledger.inference_key
  let compare = Cost_ledger.compare_inference_key
end)

type reading = {
  task_id : string;
  tokens : (int * int) option;
  positive_cost_usd : float option;
}

type claim =
  | Outside_tasks
  | Linked of reading
  | Conflict of { touches_linked_task : bool }

let touches_linked_task = function
  | Outside_tasks -> false
  | Linked _ -> true
  | Conflict conflict -> conflict.touches_linked_task

let add_claim key claim =
  Inferences.update key (function
    | None -> Some claim
    | Some previous ->
      Some (Conflict { touches_linked_task =
        touches_linked_task previous || touches_linked_task claim }))

let reading ~task_id ~fields (row : Cost_ledger.t) =
  match row.usage with
  | Usage_missing -> { task_id; tokens = None; positive_cost_usd = None }
  | Usage_reported { input_tokens; output_tokens; cost_usd } ->
    let tokens =
      match List.assoc_opt "usage_trust" fields with
      | (None | Some (`String "trusted")) when input_tokens >= 0 && output_tokens >= 0 ->
        Some (input_tokens, output_tokens)
      | _ -> None
    in
    (* Automatic writers historically put 0.0 in the ledger when no price
       was supplied. Only a positive recorded amount contributes here. *)
    let positive_cost_usd = if cost_usd > 0. then Some cost_usd else None in
    { task_id; tokens; positive_cost_usd }

let cost_fields = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names = List.length (List.sort_uniq String.compare names)
    then Ok fields
    else Error "Duplicate field in a cost row in the queried day files"
  | _ -> Error "Expected a cost row object in the queried day files"

let has_padded_identity fields =
  List.exists (fun name ->
    match List.assoc_opt name fields with
    | Some (`String value) -> not (String.equal value (String.trim value))
    | _ -> false) ["task_id"; "trace_id"; "routing_run_id"]

let outside_window ~since ~until fields =
  (* Only a unique, readable timestamp can put an otherwise malformed row
     outside the window. A duplicate or unknown time must reach the decoder. *)
  match List.filter (fun (name, _) -> String.equal name "timestamp") fields with
  | [_, `String timestamp] ->
    (match Masc_domain.parse_iso8601_opt (String.trim timestamp) with
     | Some time -> time < since || time > until
     | None -> false)
  | _ -> false

let add_entry ~since ~until ~task_ids entries (json : Yojson.Safe.t) =
  let ( let* ) = Result.bind in
  let decoded =
    let* fields = cost_fields json in
    let* row = Result.map_error Cost_ledger.decode_error_to_string (Cost_ledger.of_json json) in
    Ok (fields, row)
  in
  match decoded with
  | Error detail ->
    (match json with
     | `Assoc fields when outside_window ~since ~until fields -> Ok entries
     | _ -> Error detail)
  | Ok (_, row) when row.ts_unix < since || row.ts_unix > until -> Ok entries
  | Ok (fields, row) ->
    match row.usage_projection, Cost_ledger.inference_key row with
    | Raw_observation _, _ | (Resolved_delta | Resolved_attempt_delta _), None -> Ok entries
    | (Resolved_delta | Resolved_attempt_delta _), Some key ->
      if has_padded_identity fields then
        Error "A settled inference in the Goal window has an ambiguous padded identity"
      else
        let claim = match row.task_id with
          | Some id when Task_ids.mem id task_ids -> Linked (reading ~task_id:id ~fields row)
          | Some _ | None -> Outside_tasks
        in
        Ok (add_claim key claim entries)

type totals = {
  with_tokens : Task_ids.t;
  unique_readings : int;
  token_readings : int;
  priced_readings : int;
  input_tokens : int;
  output_tokens : int;
  positive_cost_usd : float;
  conflicting_keys : int;
}

let empty = { with_tokens = Task_ids.empty; unique_readings = 0; token_readings = 0;
  priced_readings = 0; input_tokens = 0; output_tokens = 0; positive_cost_usd = 0.;
  conflicting_keys = 0 }

let add_reading totals reading =
  let ( let* ) = Result.bind in
  let totals = { totals with unique_readings = totals.unique_readings + 1 } in
  let* totals = match reading.tokens with
    | None -> Ok totals
    | Some (input, output) ->
      if input > max_int - totals.input_tokens || output > max_int - totals.output_tokens
      then Error "Goal token subtotal exceeds the supported integer range"
      else Ok { totals with
        input_tokens = totals.input_tokens + input; output_tokens = totals.output_tokens + output;
        token_readings = totals.token_readings + 1;
        with_tokens = Task_ids.add reading.task_id totals.with_tokens }
  in
  match reading.positive_cost_usd with
  | None -> Ok totals
  | Some amount ->
    let sum = totals.positive_cost_usd +. amount in
    if Float.is_finite sum then
      Ok { totals with positive_cost_usd = sum; priced_readings = totals.priced_readings + 1 }
    else Error "Goal cost subtotal exceeds the supported range"

let read ~base_path ~since ~until ~task_ids =
  let ( let* ) = Result.bind in
  let claims = ref (Ok Inferences.empty) in
  let consume entry =
    match !claims, entry with
    | Error _, _ -> ()
    | Ok _, Dated_jsonl.Malformed_json { path; line_number; _ } ->
      let location = match line_number with
        | None -> path | Some line -> Printf.sprintf "%s:%d" path line in
      claims := Error ("Invalid JSON in Goal cost ledger at " ^ location)
    | Ok previous, Dated_jsonl.Parsed json ->
      claims := add_entry ~since ~until ~task_ids previous json
  in
  let* () = Dated_jsonl.iter_range_entries_result
      (Cost_ledger.store_of_base_path ~base_path)
      ~since:(Log.format_utc_date_of since) ~until:(Log.format_utc_date_of until) consume
    |> Result.map_error Dated_jsonl.read_error_to_string in
  let* claims = !claims in
  Inferences.fold (fun _ claim acc ->
    let* totals = acc in
    match claim with
    | Outside_tasks | Conflict { touches_linked_task = false } -> Ok totals
    | Conflict { touches_linked_task = true } ->
      Ok { totals with conflicting_keys = totals.conflicting_keys + 1 }
    | Linked reading -> add_reading totals reading)
    claims (Ok empty)

let to_json totals =
  let token_count value = if totals.token_readings = 0 then `Null else `Int value in
  `Assoc [
    "unique_settled_readings", `Int totals.unique_readings;
    "conflicting_inference_keys", `Int totals.conflicting_keys;
    "task_ids_with_measured_tokens", `Int (Task_ids.cardinal totals.with_tokens);
    "readings_with_tokens", `Int totals.token_readings;
    "input_tokens_subtotal", token_count totals.input_tokens;
    "output_tokens_subtotal", token_count totals.output_tokens;
    "readings_with_positive_cost", `Int totals.priced_readings;
    "positive_ledger_cost_usd_subtotal",
      (if totals.priced_readings = 0 then `Null else `Float totals.positive_cost_usd);
  ]
