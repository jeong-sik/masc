open Masc_tui_core
open Wire_common
open Result.Syntax

let keeper_costs_path ~window_minutes =
  Keeper_costs_graphql_query.get_path ~window_minutes:(max 1 window_minutes)

type keeper_cost_row = {
  keeper_name : string;
  sample_count : int;
  total_tokens : int Observed.t;
  total_cost_usd : float Observed.t;
  tokens_reported_samples : int;
  tokens_missing_samples : int;
  cost_reported_samples : int;
  cost_missing_samples : int;
  rows_unread : bool;
}

type keeper_costs_window = {
  generated_at_unix : float;
  window_minutes : int;
  rows : keeper_cost_row list;
}

module Costs_gql = Keeper_costs_graphql_t

let keeper_cost_row_of_costs_graphql ~observed_at (r : Costs_gql.row) :
    keeper_cost_row =
  (* A sum of a store that could not be read is a failed reading, not a sum
     nothing reported. *)
  let sum value =
    match r.records_read with
    | `Complete | `Partial -> observed_of_nullable ~observed_at value
    | `Failed ->
        Observed.failed ~reason:"the Keeper's turn records could not be read"
          ~retryable:true ~at:observed_at
  in
  {
    keeper_name = r.keeper_name;
    sample_count = r.sample_count;
    total_tokens = sum r.total_tokens;
    total_cost_usd = sum r.total_cost_usd;
    tokens_reported_samples = r.tokens_samples.reported;
    tokens_missing_samples = r.tokens_samples.unreported + r.tokens_samples.unread;
    cost_reported_samples = r.cost_samples.reported;
    cost_missing_samples = r.cost_samples.unreported + r.cost_samples.unread;
    rows_unread =
      (match r.records_read with
       | `Complete -> false
       | `Partial | `Failed -> true);
  }

let valid_samples ~count ~total_present (s : Costs_gql.sample_counts) =
  count >= 0 && s.reported >= 0 && s.reported <= count
  && s.unreported >= 0 && s.unreported <= count - s.reported
  && s.unread = count - s.reported - s.unreported
  && total_present = (s.reported > 0)

let validate_window (w : Costs_gql.window) =
  let names = Hashtbl.create (List.length w.keepers) in
  let rec check = function
    | [] -> Ok ()
    | (r : Costs_gql.row) :: rest ->
        let count = r.sample_count in
        if String.trim r.keeper_name = "" || Hashtbl.mem names r.keeper_name then
          Error "keeper costs require a unique nonempty Keeper name"
        else if not (valid_samples ~count ~total_present:(Option.is_some r.total_cost_usd) r.cost_samples)
             || not (valid_samples ~count ~total_present:(Option.is_some r.total_tokens) r.tokens_samples)
             || (r.records_read = `Failed && count <> 0)
             || Option.exists (fun amount -> amount < 0. || not (Float.is_finite amount)) r.total_cost_usd
             || Option.exists (fun n -> n < 0) r.total_tokens then
          Error "keeper cost samples disagree with their window"
        else begin
          Hashtbl.add names r.keeper_name ();
          check rest
        end
  in
  if w.window_minutes <= 0 then Error "keeper cost window must be positive"
  else check w.keepers

let decode_keeper_costs_window ~observed_at json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Costs_gql.query_root) =
    try Ok (Keeper_costs_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper costs GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper costs GraphQL JSON error: " ^ msg)
  in
  let w = root.keeper_costs in
  let* () = validate_window w in
  Ok
    {
      generated_at_unix = w.generated_at;
      window_minutes = w.window_minutes;
      rows = List.map (keeper_cost_row_of_costs_graphql ~observed_at) w.keepers;
    }
