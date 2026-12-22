open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text
module Window = Screen_models_window

(* {1 The models} *)

let title view (choice : Models_choice.t) =
  let settings = view.settings in
  let at owner step =
    let { Say.ko; en } = Models_words.step_of owner step in
    Say.make ~ko ~en:(String.capitalize_ascii en)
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

(* How far the question of this account has come. *)
let listing view : Models_items.listing option -> string = function
  | None -> ""
  | Some Asked -> say view ~ko:"묻는 중" ~en:"asking"
  | Some (Answered models) ->
      let count = List.length models in
      say view ~ko:(Printf.sprintf "모델 %d개" count) ~en:(Printf.sprintf "%d models" count)
  | Some (Not_answered _) -> say view ~ko:"받지 못했습니다" ~en:"not answered"

let item view (item : Models_items.item) =
  let name_width = if is_wide view then 44 else 34 in
  let before model words =
    [ T.gap margin; T.cell Plain name_width model; T.gap 2; words ]
  in
  let context window =
    let words =
      match window with
      | Some window -> Models_words.tokens window
      | None -> say view ~ko:"컨텍스트 모름" ~en:"context unknown"
    in
    [ T.text Faint words; T.gap 1 ]
  in
  match item with
  | More { account; listing = now; _ } ->
      let name = Models_words.account_of view.settings account.name in
      T.line
        ~right:[ T.text Faint (listing view now); T.gap 1 ]
        [
          T.gap margin;
          T.text Soft
            (say view ~ko:(name.ko ^ " 계정에서 더 찾기") ~en:("Find more on " ^ name.en));
        ]
  | Line (Listed { service; model }) ->
      T.line ~right:(context model.window) (before model.model (T.text Soft service.label))
  | Line (Offered { service; offer }) ->
      let off words = [ T.then_; T.text Resting words ] in
      let is_off = Models_rows.is_off service in
      roomiest view ~right:(context offer.window)
        (before offer.model (T.text (if is_off then Faint else Soft) service.label))
        (if is_off then
           [
             off (say view ~ko:"켜진 계정이 없습니다" ~en:"no account is on");
             off (say view ~ko:"꺼짐" ~en:"off");
           ]
         else [])
  | Line (Written { service; model }) ->
      roomiest view
        (before model
           (T.text Soft
              (say view ~ko:(service.label ^ " 서비스로") ~en:("Through " ^ service.label))))
        [ [ T.then_; T.text Faint (say view ~ko:"목록에 없는 이름" ~en:"not on the list") ] ]

(* {1 What is chosen with it} *)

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
      [
        Window.choices view ~label ~chosen
          (List.map (fun m -> (m, manner_words view m)) manners);
      ]

let accounts view choice line =
  match Models_choice.callers choice line with
  | [] | [ _ ] -> []
  | _ :: _ :: _ as callers ->
      let service = Models_items.service_of line in
      let words = function
        | None -> say view ~ko:(service.label ^ " 순서대로") ~en:("As " ^ service.label ^ " says")
        | Some names ->
            String.concat ", " (List.map (Models_words.account view.settings) names)
      in
      [
        Window.choices view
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
        Window.choices view
          ~label:(say view ~ko:"보내는 값" ~en:"Sent along")
          ~chosen:choice.drops_values
          [
            (false, Printf.sprintf "%s (%s)" as_it_is (Models_words.values values));
            (true, say view ~ko:"빼기" ~en:"Drop them");
          ];
      ]

(* What the change does, in at most this many lines. *)
let reach_lines = 3

let reach ?(first = []) view choice line =
  let says = first @ Models_reach.choice view.settings choice line in
  List.map (Say.resolve view.lang) says
  |> T.whole_sentences reach_lines ~width:(view.width - margin - 1)
  |> List.map (fun words -> T.line [ T.gap margin; T.text Soft words ])

(* Said where the effort is chosen. *)
let about_efforts line =
  if Models_choice.nobody_says line then
    [
      Say.make
        ~ko:"이 서버는 이 모델의 추론 강도를 알려 주지 않습니다. 고른 값을 그대로 보냅니다."
        ~en:
          "This server does not say which efforts the model takes. The one you choose is sent as \
           it is.";
    ]
  else []

(* {1 What the server of an account has} *)

let further : Models_items.listing option -> Models_sentence.t = function
  | None ->
      Models_sentence.calm ~ko:"이 목록에 없는 모델이 있는지 이 계정의 서버에 물어봅니다."
        ~en:"Asks the server of this account for the models that are not on this list."
  | Some Asked ->
      Models_sentence.calm ~ko:"서버에 모델 목록을 묻는 중입니다." ~en:"Asking the server for its models."
  | Some (Answered []) ->
      Models_sentence.calm ~ko:"이 서버에는 모델이 없습니다." ~en:"This server has no model."
  | Some (Answered (_ :: _)) ->
      Models_sentence.calm ~ko:"서버의 모델을 목록에 넣었습니다. 이름을 적어 찾으세요."
        ~en:"The models of the server are on the list. Type a name to find one."
  | Some (Not_answered why) ->
      let failed =
        Say.make ~ko:"모델 목록을 받지 못했습니다." ~en:"Could not get the list of models."
      in
      { urgent = true; says = Say.concat ~sep:" " [ failed; why ] }

(* {1 A model nobody describes} *)

let question view choice line ({ window; tools } : Models_choice.question) =
  let service = Models_items.service_of line in
  let model = Models_items.model_of line in
  let whose =
    match Models_choice.listed_as choice line with
    | Some { window = Some _; _ } ->
        say view ~ko:"이 서비스의 서버가 알려 준 값입니다." ~en:"This is what its server says."
    | Some { window = None; _ } | None ->
        say view ~ko:"이 서비스가 이 모델의 컨텍스트 크기를 알려 주지 않습니다."
          ~en:"The service does not say it for this model."
  in
  let ask_window =
    [
      T.line [ T.gap margin; T.text Bright model; T.gap 2; T.text Soft service.label ];
      T.line
        [
          T.gap margin;
          T.text Plain (say view ~ko:"컨텍스트 크기를 적어 주세요" ~en:"How large is its context?");
        ];
      Window.written view ~hint:"200k, 1M, 262144" window;
      T.line [ T.gap margin; T.text Faint whose ];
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
          Window.choices view
            ~label:(say view ~ko:"도구" ~en:"Tools")
            ~chosen:tools
            [
              (Some true, say view ~ko:"도구를 씁니다" ~en:"Uses tools");
              (Some false, say view ~ko:"도구를 못 씁니다" ~en:"No tools");
            ];
        ]
  in
  ask_window @ about_tools

let window view (choice : Models_choice.t) : Window.t =
  let head = [ Window.title view (title view choice) ] in
  let line = Models_choice.current view.settings choice in
  match choice.question, line with
  | Some asked, Some line ->
      {
        head = head @ question view choice line asked;
        items = [];
        cursor = 0;
        foot = reach view choice line;
      }
  | (Some _ | None), _ ->
      let search =
        Window.written view
          ~hint:(say view ~ko:"모델이나 서비스 이름" ~en:"Model or service name")
          choice.query
      in
      let unfit =
        List.map
          (fun (service : service) ->
            Models_sentence.calm
              ~ko:(service.label ^ " 서비스의 이 모델은 이 일을 할 수 없습니다.")
              ~en:(Printf.sprintf "The one of %s cannot do this." service.label))
          (Models_choice.unfit view.settings choice)
      in
      let under_the_list =
        match Models_choice.under_cursor view.settings choice with
        | None when unfit <> [] -> []
        | None ->
            [
              T.line
                [
                  T.gap margin;
                  T.text Resting (say view ~ko:"맞는 모델이 없습니다." ~en:"No model matches.");
                ];
            ]
        | Some (More { listing; _ }) ->
            Window.sentences view ~most:reach_lines [ further listing ]
        | Some (Line line) ->
            List.concat
              [
                manners view choice line; accounts view choice line; values view choice line;
                reach ~first:(about_efforts line) view choice line;
              ]
      in
      {
        head = head @ [ search ];
        items = List.map (item view) (Models_choice.items view.settings choice);
        cursor = choice.cursor;
        foot = Window.sentences view ~most:reach_lines unfit @ under_the_list;
      }
