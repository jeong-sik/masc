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

let said view says =
  List.map
    (fun words -> { row = None; text = T.line [ T.gap margin; T.text Soft words ] })
    (T.wrap ~width:(view.width - margin - 1) (Say.resolve view.lang says))

(* Its steps are those of an order that is on the screen already. *)
let follows view (job : job) =
  let settings = view.settings in
  let order =
    match settings.default_order with
    | None -> []
    | Some order -> [ T.gap 2; T.text Faint order ]
  in
  let words = say view ~ko:"기본 순서를 따릅니다" ~en:"Follows the default order" in
  selectable view (Follows_default job.name)
    (T.line ([ T.gap indent; T.text Soft words ] @ order))

let job view columns (job : job) =
  let right =
    if job.enabled then []
    else [ T.text Soft (say view ~ko:"꺼 두었습니다" ~en:"Turned off") ]
  in
  let idle =
    Option.fold ~none:[] ~some:(note view)
      (Models_headline.idle ~clock:view.clock view.settings job)
  in
  let models =
    match job with
    | { enabled = false; _ } -> []
    | { steps = No_steps; _ } -> idle
    | { steps = Followed _; _ } -> follows view job @ idle
    | { steps = Own steps; answers_now; _ } ->
        idle
        @ Screen_models_steps.steps view columns (In_job job.name) ~answers_now
            ~is_awaited:false steps
  in
  named view ~row:(Job job.name) ~right (Models_words.job job.name) @ models

let seat view columns ({ seat; step } : media) =
  named view (Models_words.seat seat)
  @
  match step with
  | Some step ->
      let row = Models_rows.Step { owner = In_seat seat; step = 0; was = step.spec } in
      Screen_models_steps.alone view columns row step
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
  let { Models_rows.waiting; shown } = Models_rows.jobs view.settings in
  let waiting =
    match Models_headline.waiting waiting with
    | None -> []
    | Some says -> [ said view says ]
  in
  match
    waiting
    @ List.map (job view columns) shown
    @ List.map (seat view columns) view.settings.media
  with
  | [] -> []
  | _ :: _ as works -> (head :: between view) @ spaced view works
