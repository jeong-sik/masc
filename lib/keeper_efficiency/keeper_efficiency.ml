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
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  tool_ms : float;
}

type month_view = {
  month : string;
  generated_at : float;
  days_covered : int;
  keepers : keeper_month list;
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
  { month
  ; generated_at = Unix.time ()
  ; days_covered = List.length by_day
  ; keepers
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
