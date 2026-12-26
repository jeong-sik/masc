open Masc_tui_core
open Masc_tui_protocol

let decay (ledger : Wire_candle.candle_ledger) =
  match
    ( ledger.balance_error
    , float_of_string_opt ledger.circulating_milli
    , ledger.half_life_sec )
  with
  | None, Some milli, Some half_life_sec
    when Float.is_finite milli && milli >= 0.0
         && Float.is_finite half_life_sec && half_life_sec > 0.0 ->
      Some (milli /. 1000.0, half_life_sec)
  | _ -> None

type t = {
  chart : Rect.t;
  heading : Rect.t;
  table : Rect.t;
}

let chart_rows height =
  if height >= 10 then 6 else if height >= 6 then 4 else if height >= 3 then 2 else 0

let of_ledger ~bp inner ledger =
  let content = Detail_text.ops_pad_content ~bp inner in
  let chart, below =
    Rect.split_v content
      ~top_h:(if Option.is_some (decay ledger) then chart_rows content.h else 0)
  in
  let heading, rest =
    Rect.split_v below ~top_h:(if chart.h > 0 && below.h >= 3 then 1 else 0)
  in
  (* The table takes the whole width of the card. *)
  { chart; heading; table = { inner with y = rest.y; h = rest.h } }
