open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

type t = { head : T.t list; items : T.t list; cursor : int option; foot : T.t list }

let title view says = T.line [ T.gap margin; T.text Title (Say.resolve view.lang says) ]
let label_width = 10

let written ?label ?(is_here = true) view ~hint text =
  let label =
    match label with
    | None -> []
    | Some label -> [ T.cell (if is_here then Plain else Faint) label_width label; T.gap 1 ]
  in
  let mark = if is_here then T.text Accent (Glyph.to_utf8 Prompt_caret) else T.gap 1 in
  let caret = if is_here then [ T.caret ] else [] in
  let start = (T.gap margin :: label) @ [ mark; T.gap 1 ] in
  if String.equal text "" then T.line (start @ caret @ [ T.text Faint hint ])
  else
    (* The end is what is being written, so a long text loses its beginning. *)
    let room = view.width - T.width start - 2 in
    let shown = Grapheme.suffix_within_width ~limit:room text in
    T.line (start @ (T.spaced Bright shown :: caret))

let choices view ~label ~chosen options =
  let label = [ T.gap margin; T.cell Faint label_width label; T.gap 1 ] in
  let every =
    List.concat_map
      (fun (value, words) ->
        if value = chosen then [ T.text Accent ("[" ^ words ^ "]"); T.gap 1 ]
        else [ T.gap 1; T.text Soft words; T.gap 2 ])
      options
  in
  let place = List.find_index (fun (value, _) -> value = chosen) options in
  match place, List.assoc_opt chosen options with
  | Some place, Some words when T.width (label @ every) > view.width ->
      T.line
        (label
        @ [
            T.text Accent ("[" ^ words ^ "]");
            T.gap 2;
            T.text Faint (Printf.sprintf "%d/%d" (place + 1) (List.length options));
          ])
  | (Some _ | None), (Some _ | None) -> T.line (label @ every)

let sentences view ~most says =
  let width = view.width - margin - 1 in
  let rec shown room = function
    | [] -> []
    | ({ urgent; says } : Models_sentence.t) :: later ->
        let ink : T.ink = if urgent then Resting else Soft in
        let lines =
          T.wrap ~width (Say.resolve view.lang says)
          |> T.cut_off room (T.with_ellipsis ~width)
          |> List.map (fun words -> T.line [ T.gap margin; T.text ink words ])
        in
        let left = room - List.length lines in
        if left <= 0 then lines else lines @ shown left later
  in
  shown most says

let orders view orders =
  let names = column ~least:12 ~most:28 (List.map (fun (o : order) -> o.name) orders) in
  List.map
    (fun (order : order) ->
      let models = List.map (fun (s : step) -> s.spec.model) order.steps in
      let walkers = List.length (Models_rows.walkers view.settings order.name) in
      let who =
        if walkers = 0 then []
        else [ T.text Faint (Say.resolve view.lang (Models_reach.keepers walkers)); T.gap 1 ]
      in
      T.line ~right:who
        [
          T.gap margin;
          T.cell Plain names order.name;
          T.gap 2;
          T.text Faint (String.concat " → " models);
        ])
    orders
