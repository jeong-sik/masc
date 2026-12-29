(** Settled automatic inferences recorded inside one confirmed Goal's window.
    Task membership is supplied by the caller's current registry observation. *)

module Task_ids = Set.Make (String)

type reading = {
  task_id : string;
  tokens : (int * int) option;
  charge : float option;
}

let select task_ids (row : Cost_ledger.t) (usage : Cost_ledger.observed_usage) =
  match row.task_id with
  | Some task_id when Task_ids.mem task_id task_ids ->
      let tokens = match usage.input, usage.output with
        | Some input, Some output -> Some (input, output)
        | None, _ | Some _, None -> None
      in
      Some { task_id; tokens; charge = usage.price }
  | Some _ | None -> None

type totals = {
  with_tokens : Task_ids.t;
  unique_readings : int;
  token_readings : int;
  priced_readings : int;
  free_readings : int;
  input_tokens : int;
  output_tokens : int;
  positive_cost_usd : float;
  conflicting_keys : int;
}

let empty = { with_tokens = Task_ids.empty; unique_readings = 0; token_readings = 0;
  priced_readings = 0; free_readings = 0; input_tokens = 0; output_tokens = 0; positive_cost_usd = 0.;
  conflicting_keys = 0 }

let add_reading totals reading =
  let open Result.Syntax in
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
  match reading.charge with
  | None -> Ok totals
  | Some 0. -> Ok { totals with free_readings = totals.free_readings + 1 }
  | Some amount ->
    let sum = totals.positive_cost_usd +. amount in
    if Float.is_finite sum then
      Ok { totals with positive_cost_usd = sum; priced_readings = totals.priced_readings + 1 }
    else Error "Goal cost subtotal exceeds the supported range"

let read ~base_path ~since ~until ~task_ids =
  let open Result.Syntax in
  let claims = ref (Ok Masc_cost_readings.empty) in
  let consume entry =
    match !claims, entry with
    | Error _, _ -> ()
    | Ok _, Dated_jsonl.Malformed_json { path; line_number; _ } ->
      let location = match line_number with
        | None -> path | Some line -> Printf.sprintf "%s:%d" path line in
      claims := Error ("Invalid JSON in Goal cost ledger at " ^ location)
    | Ok previous, Dated_jsonl.Parsed json ->
      claims := Masc_cost_readings.add ~window:(Some (since, until)) ~include_manual:false
        ~select:(select task_ids) previous json
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  let* () =
    Fun.protect ~finally:(fun () -> Dated_jsonl.close store) (fun () ->
      Dated_jsonl.iter_range_entries_result store
        ~since:(Log.format_utc_date_of since) ~until:(Log.format_utc_date_of until) consume)
    |> Result.map_error Dated_jsonl.read_error_to_string in
  let* claims = !claims in
  let selected, conflicting_keys = Masc_cost_readings.selected claims in
  List.fold_left (fun result entry ->
    let* totals = result in
    add_reading totals entry) (Ok {empty with conflicting_keys}) selected

let to_json totals =
  let token_count value = if totals.token_readings = 0 then `Null else `Int value in
  `Assoc [
    "unique_settled_readings", `Int totals.unique_readings;
    "conflicting_inference_keys", `Int totals.conflicting_keys;
    "task_ids_with_measured_tokens", `Int (Task_ids.cardinal totals.with_tokens);
    "readings_with_tokens", `Int totals.token_readings;
    "input_tokens_subtotal", token_count totals.input_tokens;
    "output_tokens_subtotal", token_count totals.output_tokens;
    "readings_with_reported_cost", `Int (totals.priced_readings + totals.free_readings);
    "cost_usd_subtotal",
      (if totals.priced_readings + totals.free_readings = 0 then `Null
       else `Float totals.positive_cost_usd);
    "readings_with_positive_cost", `Int totals.priced_readings;
    "positive_ledger_cost_usd_subtotal",
      (if totals.priced_readings = 0 then `Null else `Float totals.positive_cost_usd);
  ]
