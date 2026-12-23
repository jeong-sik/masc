open Masc_tui_core
open Masc_tui_store
open Screen_models_line
open Screen_models_window
module T = Screen_models_text
module Words = Models_check_words

let most_above = 4

(* Room for what a server answered in its own words. *)
let most_below = 6

(* Room for every answer, so that the columns stay where they are while the
   answers come. *)
let answer_width = 22

let window view (check : Models_check.t) =
  let resolve says = Say.resolve view.lang says in
  let settings = view.settings in
  let models =
    List.map
      (fun (line : Models_check.line) -> resolve (Models_words.model line.spec))
      check.lines
  in
  let who = List.map (fun line -> resolve (Words.who settings line)) check.lines in
  let model_width = column ~least:12 ~most:(if is_wide view then 44 else 30) models in
  let around = margin + 1 + 2 + 2 + 2 in
  let who_width =
    column ~least:8 ~most:(view.width - around - model_width - answer_width) who
  in
  let verdicts = List.map (Words.line settings check) check.lines in
  let line model (who, (verdict : Words.verdict)) =
    T.line
      [
        T.gap margin;
        T.dot verdict.tone;
        T.gap 2;
        T.cell Plain model_width model;
        T.gap 2;
        T.cell Faint who_width who;
        T.gap 2;
        T.text Soft (resolve verdict.short);
      ]
  in
  let below =
    match List.nth_opt verdicts check.cursor with
    | None -> []
    | Some { tone; more; _ } ->
        List.map
          (fun says : Models_sentence.t ->
            { urgent = tone = Models_standing.Needs_person; says })
          more
  in
  {
    head =
      title view (Words.title settings check)
      :: sentences view ~most:most_above (Words.about settings check);
    items = List.map2 line models (List.combine who verdicts);
    cursor = Some check.cursor;
    foot = sentences view ~most:most_below below;
  }
