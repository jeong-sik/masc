open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

type sheet = { head : T.t list; items : T.t list; cursor : int option; foot : T.t list }

let written view ~hint text =
  let start = [ T.gap margin; T.text Accent (Glyph.to_utf8 Prompt_caret); T.gap 1 ] in
  if String.equal text "" then T.line (start @ [ T.caret; T.text Faint hint ])
  else
    (* The end is what is being written, so a long text loses its beginning. *)
    let room = view.width - T.width start - 2 in
    T.line (start @ [ T.text Bright (Grapheme.suffix_within_width ~limit:room text); T.caret ])

(* {1 The models} *)

let title view (choice : Models_choice.t) =
  let settings = view.settings in
  let at owner step =
    let name = Models_words.owner owner in
    Say.make
      ~ko:(Printf.sprintf "%s %d번" name.ko (step + 1))
      ~en:(Printf.sprintf "Number %d of %s" (step + 1) name.en)
  in
  match choice.purpose with
  | Change { owner = In_seat _ as owner; _ } -> Models_words.owner owner
  | Change { owner = (In_order _ | In_job _) as owner; step; _ } -> at owner step
  | Add (In_seat _ as owner) -> Models_words.owner owner
  | Add ((In_order _ | In_job _) as owner) ->
      let count =
        match Models_edit.steps settings owner with
        | Ok steps -> List.length steps
        | Error _ -> 0
      in
      at owner count
  | First_of None -> Say.make ~ko:"새 순서의 첫 모델" ~en:"First model of the new order"
  | First_of (Some name) ->
      Say.make
        ~ko:(Printf.sprintf "「%s」 순서의 첫 모델" name)
        ~en:(Printf.sprintf "First model of “%s”" name)
  | Everywhere { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 모두 바꾸기" model)
        ~en:(Printf.sprintf "Replace %s everywhere" model)
  | Describe { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델의 컨텍스트" model)
        ~en:(Printf.sprintf "Context of %s" model)

let item view choice (line : Models_choice.line) =
  let name_width = if is_wide view then 44 else 34 in
  let before model words =
    [ T.gap margin; T.cell Plain name_width model; T.gap 2; words ]
  in
  match line with
  | Offered { service; offer } ->
      let window =
        match offer.window with
        | Some window -> Models_words.tokens window
        | None -> say view ~ko:"컨텍스트 모름" ~en:"context unknown"
      in
      let off words = [ T.then_; T.text Resting words ] in
      let is_off = Models_rows.is_off service in
      roomiest view
        ~right:[ T.text Faint window; T.gap 1 ]
        (before offer.model (T.text (if is_off then Faint else Soft) service.label))
        (if is_off then
           [
             off (say view ~ko:"켜진 계정이 없습니다" ~en:"no account is on");
             off (say view ~ko:"꺼짐" ~en:"off");
           ]
         else [])
  | Written { service; model } ->
      let through, note =
        if Models_choice.is_present choice line then
          (service.label, say view ~ko:"지금 쓰는 모델" ~en:"called now")
        else
          ( say view ~ko:(service.label ^ " 서비스로") ~en:("Through " ^ service.label),
            say view ~ko:"목록에 없는 이름" ~en:"not on the list" )
      in
      roomiest view
        (before model (T.text Soft through))
        [ [ T.then_; T.text Faint note ] ]

(* {1 What is chosen with it} *)

let label_width = 10

(* All of them when they fit, and else the chosen one with its place. *)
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

let manner_words view : Models_choice.manner -> string = function
  | As_each_step_says -> say view ~ko:"지금 그대로" ~en:"As it is"
  | Up_to_service -> Say.resolve view.lang (Models_words.effort None)
  | Reasons effort -> effort_token effort
  | Thinks true -> say view ~ko:"켜기" ~en:"On"
  | Thinks false -> say view ~ko:"끄기" ~en:"Off"

let manners view choice line =
  match Models_choice.manners choice line, Models_choice.manner choice line with
  | ([] | [ _ ]), _ | _, None -> []
  | (_ :: _ :: _ as manners), Some chosen ->
      let label = Say.resolve view.lang (Models_choice.names_manner manners) in
      let unlisted = Models_choice.unlisted_manner choice line in
      let words manner =
        let words = manner_words view manner in
        if unlisted = Some manner then
          Printf.sprintf "%s (%s)" words (say view ~ko:"지금 값" ~en:"as now")
        else words
      in
      [ choices view ~label ~chosen (List.map (fun m -> (m, words m)) manners) ]

let accounts view choice line =
  match Models_choice.callers choice line with
  | [] | [ _ ] -> []
  | _ :: _ :: _ as callers ->
      let service = Models_choice.service_of line in
      let words = function
        | None -> say view ~ko:(service.label ^ " 순서대로") ~en:("As " ^ service.label ^ " says")
        | Some names ->
            String.concat ", " (List.map (Models_words.account view.settings) names)
      in
      [
        choices view
          ~label:(say view ~ko:"계정" ~en:"Accounts")
          ~chosen:(Models_choice.caller choice line)
          (List.map (fun caller -> (caller, words caller)) callers);
      ]

let values view (choice : Models_choice.t) line =
  match Models_choice.values view.settings choice line with
  | [] -> []
  | _ :: _ as values ->
      let as_it_is = say view ~ko:"지금 그대로" ~en:"As it is" in
      [
        choices view
          ~label:(say view ~ko:"보내는 값" ~en:"Sent along")
          ~chosen:choice.drops_values
          [
            (false, Printf.sprintf "%s (%s)" as_it_is (Models_words.values values));
            (true, say view ~ko:"빼기" ~en:"Drop them");
          ];
      ]

(* What the change does, in at most this many lines. *)
let reach_lines = 4

let reach view choice line =
  let says = List.map (Say.resolve view.lang) (Models_reach.choice view.settings choice line) in
  let left_out count =
    say view
      ~ko:(Printf.sprintf "그 밖에 %d가지가 더 있습니다." count)
      ~en:(Printf.sprintf "And %d more." count)
  in
  T.whole_sentences ~left_out reach_lines ~width:(view.width - margin - 1) says
  |> List.map (fun words -> T.line [ T.gap margin; T.text Soft words ])

(* {1 A model nobody describes} *)

let question view choice line ({ window; tools } : Models_choice.question) =
  let service = Models_choice.service_of line in
  let model = Models_choice.model_of line in
  let ask_window =
    [
      T.line [ T.gap margin; T.text Bright model; T.gap 2; T.text Soft service.label ];
      T.line
        [
          T.gap margin;
          T.text Plain (say view ~ko:"컨텍스트 크기를 적어 주세요" ~en:"How large is its context?");
        ];
      written view ~hint:"200k, 1M, 262144" window;
      T.line
        [
          T.gap margin;
          T.text Faint
            (say view ~ko:"이 서비스가 이 모델의 컨텍스트 크기를 알려 주지 않습니다."
               ~en:"The service does not say it for this model.");
        ];
    ]
  in
  let about_tools =
    match Models_decision.tools view.settings choice line with
    | Its_own -> []
    | Has_to_have ->
        [
          T.line
            [
              T.gap margin;
              T.text Faint
                (say view ~ko:"Keeper는 도구를 씁니다. 도구를 쓰는 모델만 넣으세요."
                   ~en:"Keepers use tools, so choose a model that takes them.");
            ];
        ]
    | Not_known ->
        [
          choices view
            ~label:(say view ~ko:"도구" ~en:"Tools")
            ~chosen:tools
            [
              (Some true, say view ~ko:"도구를 씁니다" ~en:"Uses tools");
              (Some false, say view ~ko:"도구를 못 씁니다" ~en:"No tools");
            ];
        ]
  in
  ask_window @ about_tools

let sheet view (choice : Models_choice.t) =
  let head = [ T.line [ T.gap margin; T.text Title (Say.resolve view.lang (title view choice)) ] ] in
  let line = Models_choice.current view.settings choice in
  match choice.question, line with
  | Some asked, Some line ->
      {
        head = head @ question view choice line asked;
        items = [];
        cursor = None;
        foot = reach view choice line;
      }
  | (Some _ | None), _ ->
      let search =
        written view ~hint:(say view ~ko:"모델이나 서비스 이름" ~en:"Model or service name")
          choice.query
      in
      let foot =
        match line with
        | None ->
            [
              T.line
                [
                  T.gap margin;
                  T.text Resting
                    (Say.resolve view.lang (Models_decision.why_nothing view.settings choice));
                ];
            ]
        | Some line ->
            List.concat
              [
                manners view choice line; accounts view choice line; values view choice line;
                reach view choice line;
              ]
      in
      {
        head = head @ [ search ];
        items = List.map (item view choice) (Models_choice.lines view.settings choice);
        cursor = choice.cursor;
        foot;
      }
