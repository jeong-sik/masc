(** See [.mli]. *)

module Day = Keeper_efficiency_day
module Ledgers = Keeper_efficiency_ledgers

let cache_dirname = Ledgers.saved_dirname

type keeper_month = Day.keeper_totals = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_observation : Keeper_efficiency_day.cost_observation;
  cost_complete : bool;
  usage_coverage : Keeper_efficiency_day.usage_coverage;
  calls : int;
  failed : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  tool_timing : Keeper_efficiency_day.tool_timing;
  tool_rows_complete : bool;
}

type fleet = {
  turns_total : int;
  calls_per_turn : float option;
  tool_s_per_turn : float option;
  output_tokens_per_turn : float option;
  input_tokens_per_turn : float option;
  cost_usd_per_turn : float option;
  cost_complete : bool;
  cache_hit_pct : float option;
}

type month_view = {
  month : string;
  generated_at : float;
  days_covered : int;
  cost_coverage : Keeper_efficiency_day.cost_coverage;
  cost_fields_complete : bool;
  tool_rows_rejected : int;
  keepers : keeper_month list;
  fleet : fleet;
}

let month_of_unix_time time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%04d-%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1)
;;

type window_kind =
  | Month_mtd
  | Month_complete
[@@deriving enumerate]

let window_kind_of_view (view : month_view) =
  if String.equal view.month (month_of_unix_time view.generated_at)
  then Month_mtd
  else Month_complete
;;

let milliseconds_per_second = 1000.0

let cost_subtotal_usd (row : keeper_month) =
  match row.cost_observation with
  | Day.Priced -> Some row.cost_usd
  | Day.No_amount | Day.Amount_overflow -> None
;;

let tool_ms = Day.tool_ms

let has_usage (row : keeper_month) = row.turns > 0 || row.usage_coverage.manual_rows > 0

let fleet_of ~cost_rows_complete ~tool_rows_complete keepers =
  let totals : keeper_month = Day.total keepers in
  let per_turn amount =
    if totals.turns = 0 || not cost_rows_complete then None
    else Some (amount /. float_of_int totals.turns)
  in
  let tools_linked =
    tool_rows_complete && List.for_all (fun (k : keeper_month) -> k.calls = 0 || k.turns > 0) keepers
  in
  let tool_s_per_turn =
    if not tools_linked then None
    else Option.bind (tool_ms totals) (fun ms -> per_turn (ms /. milliseconds_per_second))
  in
  let spend_linked =
    totals.usage_coverage.raw_only_turns = 0 && totals.usage_coverage.manual_rows = 0
    && List.for_all has_usage keepers
  in
  let token_rate measured count =
    if measured && spend_linked then per_turn (float_of_int count) else None
  in
  { turns_total = totals.turns
  ; calls_per_turn = if tools_linked then per_turn (float_of_int totals.calls) else None
  ; tool_s_per_turn
  ; output_tokens_per_turn = token_rate totals.usage_coverage.output_complete totals.output_tokens
  ; input_tokens_per_turn = token_rate totals.usage_coverage.input_complete totals.input_tokens
  ; cost_usd_per_turn = if spend_linked && totals.cost_complete then per_turn totals.cost_usd else None
  ; cost_complete = totals.cost_complete
  ; cache_hit_pct = totals.cache_hit_pct
  }
;;

(* What each day holds, for the days that hold something. *)
let filled_days rows_of days =
  List.filter_map
    (fun (_date, day) ->
       match rows_of day with
       | [] -> None
       | rows -> Some rows)
    days
;;

let read_month_for_reader ~reads_keeper ~masc_root ~month =
  let open Result.Syntax in
  let+ days = Ledgers.read ~masc_root ~month in
  let visible_keepers day =
    List.filter (fun (k : keeper_month) -> reads_keeper k.keeper) (Day.keepers day)
  in
  let by_day = filled_days visible_keepers days in
  let keepers = Day.sum_keepers (List.concat by_day) in
  let counts = List.map snd days in
  let cost_coverage = Day.coverage ~reads_keeper counts in
  let tool_rows_rejected = Day.tool_rows_rejected ~reads_keeper counts in
  let fleet = fleet_of ~cost_rows_complete:(cost_coverage.rejected = 0)
      ~tool_rows_complete:(tool_rows_rejected = 0) keepers in
  let keepers =
    List.map (fun (row : keeper_month) ->
      let cost_gap = List.exists (fun day -> Day.cost_gap_for day row.keeper) counts in
      let tool_gap = List.exists (fun day -> Day.tool_gap_for day row.keeper) counts in
      let observed = has_usage row && not cost_gap && row.usage_coverage.raw_only_turns = 0 in
      { row with cost_complete = row.cost_complete && observed
      ; usage_coverage =
          { row.usage_coverage with input_complete = observed && row.usage_coverage.input_complete
                                  ; output_complete = observed && row.usage_coverage.output_complete }
      ; tool_rows_complete = not tool_gap }) keepers in
  { month
  ; generated_at = Unix.time ()
  ; days_covered = List.length by_day
  ; keepers
  ; cost_coverage
  ; tool_rows_rejected
  ; cost_fields_complete = fleet.cost_complete
  ; fleet = {fleet with cost_complete = fleet.cost_complete && cost_coverage.rejected = 0
                           && List.for_all (fun (row : keeper_month) -> row.cost_complete) keepers}
  }
;;

let read_month ~masc_root ~month =
  read_month_for_reader ~reads_keeper:(Fun.const true) ~masc_root ~month
;;

(* ------------------------------------------------------------------ *)
(* Gateway spend over the last [days] UTC days *)

module Gateway_spend = struct
  type row = Day.gateway_row = {
    keeper : string;
    billing_source : string option;
    requests : int;
    requests_with_allowance : int;
    allowance_usd : float;
  }

  type window =
    { first_day : string
    ; last_day : string
    ; days_with_rows : int
    ; rows : row list
    }
end

let seconds_per_day = 86_400.0

let utc_date time =
  let tm = Unix.gmtime time in
  Printf.sprintf "%s-%02d" (month_of_unix_time time) tm.Unix.tm_mday
;;

let read_gateway_spend_window_for_reader ~reads_keeper ~masc_root ~now ~days =
  if days < 1 then Error (Printf.sprintf "invalid days: %d" days)
  else if not (Float.is_finite now) then Error "invalid now: not a finite time"
  else begin
    let time ~back = now -. (float_of_int back *. seconds_per_day) in
    (* A time far outside the calendar makes [Unix.gmtime] raise. *)
    match
      ( utc_date (time ~back:(days - 1))
      , utc_date now
      , List.init days (fun back -> month_of_unix_time (time ~back)) )
    with
    | exception Unix.Unix_error (err, _, _) ->
      Error ("invalid now: " ^ Unix.error_message err)
    | first_day, last_day, months ->
      let open Result.Syntax in
      let in_window (date, _day) =
        String.compare first_day date <= 0 && String.compare date last_day <= 0
      in
      (* Months and days are oldest first, so the amounts are always added in
         the same order. *)
      let+ months =
        Masc_result_list.map
          (fun month -> Ledgers.read ~masc_root ~month)
          (List.sort_uniq String.compare months)
      in
      let visible_gateway day =
        List.filter
          (fun (row : Gateway_spend.row) -> reads_keeper row.keeper)
          (Day.gateway day)
      in
      let by_day =
        filled_days visible_gateway (List.filter in_window (List.concat months))
      in
      { Gateway_spend.first_day
      ; last_day
      ; days_with_rows = List.length by_day
      ; rows = Day.sum_gateway (List.concat by_day)
      }
  end
;;

let read_gateway_spend_window ~masc_root ~now ~days =
  read_gateway_spend_window_for_reader ~reads_keeper:(Fun.const true) ~masc_root ~now ~days
;;
