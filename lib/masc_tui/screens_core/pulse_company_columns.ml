open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol

(* What the company spent today, or else the turns or the Tasks it did. *)
let output ~lang ~done_24h (g : Keeper_companies.company_group) =
  let turns n = Format_val.format_value Format_val.Count (float_of_int n) ^ "t" in
  let total of_keeper = List.fold_left (fun n k -> n + of_keeper k) 0 g.keepers in
  let done_tasks (k : Wire_keepers_roster.keeper_summary) =
    match Lazy.force done_24h with None -> 0 | Some done_by -> done_by k.name
  in
  match Observed.to_option g.cost_24h_usd with
  | Some _ -> Format_val.format_observed Format_val.Usd g.cost_24h_usd ~lang
  | None when g.turns_24h > 0 ->
    let prefix = if g.turns_complete then "" else Say.resolve lang (Say.make ~ko:"부분 " ~en:"part ") in
    prefix ^ turns g.turns_24h
  | None ->
    let tasks = total done_tasks in
    if tasks > 0 then "+" ^ Render_util.int_s tasks ^ "t"
    else if g.turns_complete then turns 0
    else Glyph.to_utf8 Glyph.Missing_absent

(* ---------- Where the columns are ---------- *)

type column = { x : int; w : int }

type columns = {
  name : column;
  active : column;
  counts : column option;
  spark : column option;
  infra : column option;
  output : column;
}

let active_w = 5
let count_w = 3
let counts_w = 4 * count_w
let infra_w = 9
let name_min = 12

let output_label lang = Say.resolve lang (Say.make ~ko:"성과" ~en:"Output")

(* Both presentations of a measured amount share one budget. An amount
   wider than the entire budget is omitted, so it must not squeeze unrelated
   rows. When only the fresh value fits, use that budget for either age. *)
let reading_width ~budget ~lang (g : Keeper_companies.company_group) text =
  let cells = Grapheme.display_width text in
  match Observed.to_option g.cost_24h_usd with
  | None -> if cells <= budget then cells else 0
  | Some usd ->
      let fresh, stale =
        if Observed.is_stale g.cost_24h_usd then
          Grapheme.display_width (Format_val.format_value Format_val.Usd usd), cells
        else
          let held = Observed.invalidate g.cost_24h_usd in
          cells, Grapheme.display_width (Format_val.format_observed Format_val.Usd held ~lang)
      in
      if fresh <= budget then Int.min budget stale else 0

let columns_of ~(inner : Rect.t) ~pad ~compact ~lang rows =
  let gutter = Int.max 2 pad in
  let available = Int.max 0 (inner.w - gutter - pad - active_w - 2) in
  let budget = Int.max 0 (available - name_min) in
  let wanted_name, output_w =
    List.fold_left (fun (name, width) ((group : Keeper_companies.company_group), text) ->
      let width = Int.max width (reading_width ~budget ~lang group text) in
      Int.max name (Grapheme.display_width group.company), width)
      (name_min, Int.min budget (Grapheme.display_width (output_label lang))) rows
  in
  let take left w gap =
    if left >= w + gap then Some w, left - w - gap else None, left
  in
  let spark_w = if compact then 8 else Int.max 8 (Int.min 12 (inner.w / 6)) in
  let counts, spare = take (budget - output_w) counts_w 2 in
  let room = Int.min available name_min + spare in
  let name_w = Int.min wanted_name room in
  let spark, left = take (room - name_w) spark_w 2 in
  let infra, left = take left infra_w 1 in
  let place x gap = function
    | None -> (None, x)
    | Some w -> (Some { x; w }, x + w + gap)
  in
  let name = { x = inner.x + gutter; w = name_w + left } in
  let active = { x = name.x + name.w + 1; w = active_w } in
  let counts, x = place (active.x + active.w + 1) 2 counts in
  let spark, x = place x 2 spark in
  let infra, x = place x 1 infra in
  { name; active; counts; spark; infra; output = { x; w = output_w } }

let plan ~(inner : Rect.t) ~bp ~lang ~done_24h groups =
  let rows = List.map (fun g -> g, output ~lang ~done_24h g) groups in
  let compact =
    match bp with
    | Layout.Compact | Layout.Micro -> true
    | Layout.Standard | Layout.Wide -> false
  in
  let pad = Layout.card_pad_x_for_width bp inner.w in
  columns_of ~inner ~pad ~compact ~lang rows, rows
