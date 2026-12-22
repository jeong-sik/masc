open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

let named view ?row ?right ({ name; about } : Models_words.named) =
  let about =
    match about with
    | None -> []
    | Some about -> [ [ T.gap 2; T.text Faint (Say.resolve view.lang about) ] ]
  in
  let text =
    roomiest view ?right [ T.gap margin; T.text Bright (Say.resolve view.lang name) ] about
  in
  match row with None -> [ { row = None; text } ] | Some row -> selectable view row text

let job view columns (job : job) =
  let right =
    if job.enabled then []
    else [ T.text Soft (say view ~ko:"꺼 두었습니다" ~en:"Turned off") ]
  in
  let models =
    match job with
    | { enabled = false; _ } -> []
    | { steps = []; _ } ->
        note view
          (Say.make ~ko:"아직 모델을 정하지 않아 돌지 않습니다."
             ~en:"It does not run until it has a model.")
    | { steps = _ :: _ as steps; answers_now; _ } ->
        Screen_models_steps.steps view columns (In_job job.name) ~answers_now ~is_awaited:false
          steps
  in
  named view ~row:(Job job.name) ~right (Models_words.job job.name) @ models

let seat view columns ({ seat; step } : media) =
  named view (Models_words.seat seat)
  @
  match step with
  | Some step ->
      Screen_models_steps.alone view columns (Step { owner = In_seat seat; step = 0 }) step
  | None ->
      selectable view (Empty_seat seat)
        (T.line
           [
             T.gap indent;
             T.text Soft (say view ~ko:"정하지 않아 MASC가 고릅니다" ~en:"Not set, so MASC picks one");
           ])

let lines view =
  let columns = Screen_models_steps.columns view in
  let head =
    title view ~ko:"내부 작업" ~en:"Internal jobs"
      ~about:
        [
          ("MASC가 뒤에서 부르는 모델입니다.", "What MASC calls behind the scenes.");
          ("Keeper의 답과는 따로입니다.", "It is apart from the answers of your Keepers.");
        ]
  in
  let ({ jobs; media; _ } : Wire_models.t) = view.settings in
  match List.map (job view columns) jobs @ List.map (seat view columns) media with
  | [] -> []
  | _ :: _ as works -> (head :: between view) @ spaced view works
