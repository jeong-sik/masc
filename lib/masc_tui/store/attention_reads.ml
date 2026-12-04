open Masc_tui_core

type source =
  | Settled
  | Rereading
  | Stale
  | Unreported
  | Loading
  | Reread_failed
  | Failed

(* A failed read turns the value it leaves stale ([Observed.settle]), so a
   fresh value is settled whatever its [reading] says. *)
let source ~epoch ~now = function
  | Observed.Failed _ -> Failed
  | Observed.Loading read ->
      (* A first read that can no longer answer leaves the slot as it was
         before the read went out. *)
      if Observed.read_is_current ~epoch ~now read then Loading else Unreported
  | Observed.Unreported -> Unreported
  | Observed.Absent -> Settled
  | Observed.Value
      {
        freshness = Observed.Fresh;
        reading = Observed.Idle | Observed.Reading _ | Observed.Read_failed _;
        data = _;
        observed_at = _;
      } ->
      Settled
  | Observed.Value
      { freshness = Observed.Stale; reading = Observed.Reading read; data = _; observed_at = _ }
    ->
      (* A read of an earlier epoch has its reply dropped, and one past its
         deadline has no reply coming: the value is then just out of date. *)
      if Observed.read_is_current ~epoch ~now read then Rereading else Stale
  | Observed.Value
      { freshness = Observed.Stale; reading = Observed.Idle; data = _; observed_at = _ } ->
      Stale
  | Observed.Value
      {
        freshness = Observed.Stale;
        reading = Observed.Read_failed _;
        data = _;
        observed_at = _;
      } ->
      Reread_failed

type t =
  | Whole
  | Some_rereading
  | Some_stale
  | Some_unreported
  | Some_loading
  | Some_reread_failed
  | Some_failed

(* Worse is larger. A read that failed outranks one that has not answered:
   the first is known to have gone wrong, the second may still come out
   right. *)
let rank = function
  | Whole -> 0
  | Some_rereading -> 1
  | Some_stale -> 2
  | Some_unreported -> 3
  | Some_loading -> 4
  | Some_reread_failed -> 5
  | Some_failed -> 6

let worse a b = if rank a >= rank b then a else b

let of_source = function
  | Settled -> Whole
  | Rereading -> Some_rereading
  | Stale -> Some_stale
  | Unreported -> Some_unreported
  | Loading -> Some_loading
  | Reread_failed -> Some_reread_failed
  | Failed -> Some_failed

let of_sources sources =
  List.fold_left (fun acc each -> worse acc (of_source each)) Whole sources

type weight = Quiet | Noted | Alarming

let weight = function
  | Whole | Some_rereading -> Quiet
  | Some_stale | Some_unreported | Some_loading -> Noted
  | Some_reread_failed | Some_failed -> Alarming
