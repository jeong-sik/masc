open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

type columns = {
  model : int;
  service : int option;  (** Where there is room, the service has a place of its own. *)
  dots : int;
}

let most_dots = 8

(* The accounts a step calls: none while its settings do not fit. *)
let calls (step : step) = if Option.is_none step.refusal then step.calls else []

let columns view =
  let steps = List.map (fun (_, _, step) -> step) (Models_edit.every_step view.settings) in
  let model (s : step) = Say.resolve view.lang (Models_words.model s.spec) in
  let service (s : step) = Models_words.service view.settings s.spec.service in
  let is_wide = is_wide view in
  {
    model = column ~least:16 ~most:(if is_wide then 42 else 32) (List.map model steps);
    service =
      (if is_wide then Some (column ~least:8 ~most:18 (List.map service steps)) else None);
    dots =
      List.fold_left (fun w s -> Int.max w (List.length (calls s))) 1 steps
      |> Int.min most_dots;
  }

let tone_of (call : call) = Models_standing.tone ~enabled:call.enabled call.standing

(* One dot for each account, or how many there are of each kind. *)
let dots step =
  let tones = List.map tone_of (calls step) in
  if List.length tones <= most_dots then List.map T.dot tones
  else
    List.concat_map
      (fun tone ->
        match List.length (List.filter (( = ) tone) tones) with
        | 0 -> []
        | count -> [ T.dot tone; T.text Soft (string_of_int count) ])
      [ Models_standing.Ready; Resting; Needs_person; Off ]

let ink_of : Models_standing.tone -> T.ink = function
  | Ready -> Soft
  | Resting -> Resting
  | Needs_person -> Bad
  | Off -> Faint

let own_accounts view (step : step) =
  match step.spec.accounts with
  | None -> None
  | Some names ->
      Some (String.concat ", " (List.map (Models_words.account view.settings) names))

(* What the next turn has to do with a step. *)
type turn = Waits | Answers | Tries_again

(* The first way to say it that fits, or else the shortest. *)
let rec fitting ~room = function
  | [] -> []
  | [ _ ] as shortest -> shortest
  | way :: shorter -> if T.width [ way ] <= room then [ way ] else fitting ~room shorter

(* What the step does now, and what is said of it after that where there is
   room: its service, and the accounts it names. *)
let state view columns turn ~room (step : step) =
  let service =
    match columns.service with
    | Some _ -> None
    | None -> Some (Models_words.service view.settings step.spec.service)
  in
  let ink, ways =
    match turn with
    | Answers -> (T.Accent, [ Say.make ~ko:"지금 답합니다" ~en:"Answering now" ])
    | Tries_again ->
        ( T.Resting
        , [
            Say.make ~ko:"지난번에 답하지 못했지만 다시 불러 봅니다"
              ~en:"No answer last time, tried again";
            Say.make ~ko:"다시 불러 봅니다" ~en:"Tried again";
          ] )
    | Waits ->
        let tone, ways = Models_standing.step ~clock:view.clock view.settings step in
        (ink_of tone, ways)
  in
  let now =
    fitting ~room (List.map (fun way -> T.text ink (Say.resolve view.lang way)) ways)
  in
  (now, List.filter_map Fun.id [ service; own_accounts view step ])

let step_line view columns row ~number ~turn (step : step) =
  let { model; service; dots = dot_width } = columns in
  let manner = Models_words.manner ~effort:step.spec.effort ~thinking:step.spec.thinking in
  let tone, _ = Models_standing.step ~clock:view.clock view.settings step in
  let name_ink : T.ink =
    match turn, tone with
    | Answers, _ -> Bright
    | Tries_again, _ | Waits, Ready -> Plain
    | Waits, (Resting | Needs_person | Off) -> Soft
  in
  (* A long name is cut, not how hard the model reasons: two steps can differ in
     nothing else. *)
  let manner =
    match manner with
    | None -> []
    | Some manner -> [ T.gap 1; T.text Faint (Say.resolve view.lang manner) ]
  in
  let name =
    let whole = T.text name_ink step.spec.model :: manner in
    let short = model - T.width whole in
    if short >= 0 then whole @ [ T.gap short ]
    else T.cell name_ink (model - T.width manner) step.spec.model :: manner
  in
  let service =
    match service with
    | None -> []
    | Some width ->
        [ T.cell Soft width (Models_words.service view.settings step.spec.service); T.gap 2 ]
  in
  let dots = dots step in
  let dots = dots @ [ T.gap (dot_width - T.width dots) ] in
  let before =
    List.concat
      [
        [ T.gap margin; number; T.gap 2 ]; name; [ T.gap 2 ]; service; dots; [ T.gap 2 ];
      ]
  in
  let now, said = state view columns turn ~room:(view.width - T.width before) step in
  let after said =
    let said = T.text Faint (String.concat Masc_tui_ui.Typography.sep_dot said) in
    if now = [] then [ said ] else [ T.then_; said ]
  in
  selectable view row (roomiest view (before @ now) (List.map after (shorter said)))

let numbered turn index =
  let ink : T.ink =
    match turn with Answers -> Accent | Tries_again -> Resting | Waits -> Faint
  in
  T.number ink number_width (string_of_int (index + 1))

let steps view columns owner ~(answers_now : position option) ~is_awaited steps =
  let turn index step =
    match answers_now with
    | Some at when Int.equal at.step index && (is_awaited || index > 0) ->
        if Models_standing.is_unsure (Some step) ~runtime_id:at.runtime_id then Tries_again
        else Answers
    | Some _ | None -> Waits
  in
  List.concat
    (List.mapi
       (fun index step ->
         let turn = turn index step in
         let number = numbered turn index in
         let row = Models_rows.Step { owner; step = index; was = step.spec } in
         step_line view columns row ~number ~turn step)
       steps)

let alone view columns row step =
  step_line view columns row ~number:(T.gap number_width) ~turn:Waits step
