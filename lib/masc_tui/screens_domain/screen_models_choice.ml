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
  | New_order { for_everybody; chosen } ->
      let nth = List.length chosen + 1 in
      if for_everybody then
        Say.make
          ~ko:(Printf.sprintf "모든 Keeper가 쓸 순서의 %d번 모델" nth)
          ~en:(Printf.sprintf "Model %d for all Keepers" nth)
      else
        Say.make
          ~ko:(Printf.sprintf "새 순서의 %d번 모델" nth)
          ~en:(Printf.sprintf "Model %d of the new order" nth)
  | Everywhere { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델을 모두 바꾸기" model)
        ~en:(Printf.sprintf "Replace %s everywhere" model)
  | Describe { model; _ } ->
      Say.make
        ~ko:(Printf.sprintf "%s 모델 수정" model)
        ~en:(Printf.sprintf "Edit %s" model)

(* The models a new order has so far. *)
let chosen view (choice : Models_choice.t) =
  match choice.purpose with
  | New_order { chosen = _ :: _ as chosen; _ } ->
      let model index ({ call; _ } : Models_choice.chosen) =
        Say.concat ~sep:" "
          [ Say.literal (string_of_int (index + 1)); Models_words.model call.spec ]
      in
      let says = Say.concat ~sep:" → " (List.mapi model chosen) in
      Window.sentences view ~most:2 [ { urgent = false; says } ]
  | New_order { chosen = []; _ } | Change _ | Add _ | Everywhere _ | Describe _ -> []

(* How far the question of this account has come. *)
let listing view : Models_items.listing option -> string = function
  | None -> ""
  | Some (Asked _) -> say view ~ko:"조회 중" ~en:"loading"
  | Some (Checking_settings _) -> say view ~ko:"설정 확인 필요" ~en:"awaiting settings"
  | Some (Answered models) ->
      let count = List.length models in
      say view ~ko:(Printf.sprintf "모델 %d개" count) ~en:(Printf.sprintf "%d models" count)
  | Some (Not_answered _) -> say view ~ko:"조회 실패" ~en:"failed"

(* Of a service that cannot be called right now. *)
let away view service =
  match Models_standing.away ~clock:view.clock view.settings service with
  | None -> []
  | Some (tone, ways) ->
      let ink = Screen_models_steps.ink_of tone in
      List.map (fun words -> [ T.then_; T.text ink (Say.resolve view.lang words) ]) ways

(* Of one that can. *)
let room view service =
  match Models_standing.roomiest ~clock:view.clock service with
  | None -> []
  | Some (account, limit, used) ->
      let percent = Models_usage.percent used in
      let used_words =
        Say.make
          ~ko:(Printf.sprintf "%s %d%% 사용" limit.ko percent)
          ~en:(Printf.sprintf "%s %d%% used" limit.en percent)
      in
      let words =
        match service.accounts with
        | [] | [ _ ] -> used_words
        | _ :: _ :: _ ->
            Say.concat ~sep:" " [ Models_words.quoted (Say.literal account.label); used_words ]
      in
      let ink : T.ink = if Models_usage.is_nearly_full used then Resting else Faint in
      [ [ T.then_; T.text ink (Say.resolve view.lang words) ] ]

let stands view service =
  match away view service with
  | [] -> room view service
  | _ :: _ as ways -> ways

let item view choice (item : Models_items.item) =
  let name_width = if is_wide view then 44 else 34 in
  let before model words =
    [ T.gap margin; T.cell Plain name_width model; T.gap 2; words ]
  in
  let context window =
    let words =
      match window with
      | Some window -> Models_words.tokens window
      | None -> say view ~ko:"미확인" ~en:"unknown"
    in
    [ T.text Faint words; T.gap 1 ]
  in
  let size line =
    match Models_choice.known_size choice line with
    | Some _ as known -> known
    | None -> Models_choice.typed_size choice line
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
  | Line (Listed { service; model } as line) ->
      roomiest view ~right:(context (size line))
        (before model.model (T.text Soft service.label))
        (stands view service)
  | Line (Offered { service; offer } as line) ->
      let off words = [ T.then_; T.text Resting words ] in
      let is_off = Models_rows.is_off service in
      roomiest view ~right:(context (size line))
        (before offer.model (T.text (if is_off then Faint else Soft) service.label))
        (if is_off then
           [
             off (say view ~ko:"활성화된 계정이 없습니다" ~en:"no enabled account");
             off (say view ~ko:"꺼짐" ~en:"off");
           ]
         else stands view service)
  | Line (Written { service; model } as line) ->
      let through, note =
        if Models_choice.is_present choice line then
          (service.label, say view ~ko:"현재 사용 중" ~en:"currently used")
        else
          ( say view ~ko:(service.label ^ " 제공자") ~en:("Via " ^ service.label),
            say view ~ko:"목록에 없는 이름으로 호출하기" ~en:"call it by this name" )
      in
      let right =
        match size line with None -> [] | Some _ as typed -> context typed
      in
      roomiest view ~right
        (before model (T.text Soft through))
        [ [ T.then_; T.text Faint note ] ]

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
      let unlisted = Models_choice.unlisted_manner choice line in
      let words manner =
        let words = manner_words view manner in
        if unlisted = Some manner then
          Printf.sprintf "%s (%s)" words (say view ~ko:"지금 값" ~en:"as now")
        else words
      in
      [ Window.choices view ~label ~chosen (List.map (fun m -> (m, words m)) manners) ]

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
          ~label:(say view ~ko:"요청 옵션" ~en:"Request options")
          ~chosen:choice.drops_values
          [
            (false, Printf.sprintf "%s (%s)" as_it_is (Models_words.values values));
            (true, say view ~ko:"제거" ~en:"Clear");
          ];
      ]

(* Ordinary explanations leave room for the list of models. *)
let explanation_lines = 4

let reach ~room ~first view choice line =
  let width = view.width - margin - 1 in
  let wrap says = T.wrap ~width (Say.resolve view.lang says) in
  let visible, hidden =
    Models_reach.warnings view.settings choice line ~room
      ~height:(fun says -> Int.max 1 (List.length (wrap says)))
  in
  let words ink text = T.line [ T.gap margin; T.text ink text ] in
  let warns = List.concat_map wrap visible |> List.map (words Resting) in
  let says =
    List.concat
      [
        first;
        Models_found.gone_past view.settings choice line;
        Models_reach.choice view.settings choice line;
      ]
  in
  let left_out count =
    say view
      ~ko:(Printf.sprintf "그 밖에 %d가지가 더 있습니다." count)
      ~en:(Printf.sprintf "And %d more." count)
  in
  let room = Int.min explanation_lines (room - List.length warns) in
  let others =
    if hidden <> [] || room <= 0 then []
    else List.map (Say.resolve view.lang) says |> T.whole_sentences ~left_out room ~width
  in
  warns @ List.map (words Soft) others, List.length hidden

(* Said where the effort is chosen. *)
let about_efforts view choice line =
  match Models_choice.efforts_to_state view.settings choice line with
  | Some levels ->
      let names = String.concat ", " (List.map effort_token levels) in
      [ Say.make
          ~ko:(Printf.sprintf "모델 설정에 허용할 강도는 %s입니다. 실제 지원 여부는 미확인입니다." names)
          ~en:(Printf.sprintf "Allowed efforts to save for this model are %s. Support is unverified." names) ]
  | None when Models_choice.leaves_efforts_open line ->
      (match line with
       | Models_items.Offered { offer = { unverified_efforts = Some stated; _ }; _ } ->
           let names = String.concat ", " (List.map effort_token stated) in
           [ Say.make
               ~ko:(Printf.sprintf "설정에 허용한 강도는 %s입니다. 다른 강도도 미확인 값으로 추가할 수 있습니다." names)
               ~en:(Printf.sprintf "Local allowance includes %s. New levels remain unverified." names) ]
       | Offered _ | Listed _ | Written _ ->
           [ Say.make
               ~ko:"추론 강도 지원 범위를 확인하지 못했습니다."
               ~en:"Supported reasoning levels are unverified." ])
  | None -> []

(* Said where the model has to read images and nobody says whether it does. *)
let about_images view choice line =
  match
    Models_decision.images view.settings choice line, Models_choice.said_of_images line
  with
  | Has_to_have, None ->
      [
        Say.make
          ~ko:
            "이 제공자는 이 모델의 이미지 읽기 지원 여부를 알려 주지 않습니다. 이미지 읽기를 \
             지원하는 모델만 선택하세요."
          ~en:
            "This provider does not report whether this model supports reading images. Choose \
             a model that supports it.";
      ]
  | Has_to_have, Some _ | (Its_own | Not_known), (Some _ | None) -> []

(* {1 What the server of an account has} *)

let further (service : service) : Models_items.listing option -> Models_sentence.t =
  function
  | None ->
      Models_sentence.calm ~ko:"목록에 없는 모델이 있는지 이 계정의 서버에서 조회합니다."
        ~en:"Queries this account's server for additional models not listed here."
  | Some (Asked _) ->
      Models_sentence.calm
        ~ko:(service.label ^ " 제공자에서 모델 목록을 조회하는 중입니다.")
        ~en:(Printf.sprintf "Fetching available models from %s." service.label)
  | Some (Checking_settings _) ->
      Models_sentence.calm ~ko:"모델 목록을 받았습니다. 현재 설정과 대조한 뒤 표시합니다."
        ~en:"Received the model list. Waiting to confirm the current settings."
  | Some (Answered []) ->
      Models_sentence.calm ~ko:"이 서버에 사용 가능한 모델이 없습니다."
        ~en:"No models available on this server."
  | Some (Answered (_ :: _)) ->
      Models_sentence.calm ~ko:"서버의 모델 목록을 불러왔습니다. 이름을 입력해 검색하세요."
        ~en:"Loaded models from the server. Type a name to filter."
  | Some (Not_answered why) ->
      let failed =
        Say.make ~ko:"모델 목록을 불러오지 못했습니다. 모델 이름을 직접 입력하세요."
          ~en:"Could not fetch the model list. Type the model name directly."
      in
      { urgent = true; says = Say.concat ~sep:" " [ failed; why ] }

(* {1 A model nobody describes} *)

let question view choice line ({ window; tools; images } : Models_choice.question) =
  let service = Models_items.service_of line in
  let model = Models_items.model_of line in
  let whose =
    match Models_choice.typed_size choice line, line, Models_choice.listed_as choice line with
    | Some _, (Offered _ | Listed _ | Written _), (Some _ | None) ->
        say view ~ko:"모델 이름과 함께 입력한 값입니다." ~en:"Entered with the model name."
    | None, Offered { offer = { window = Some _; _ }; _ }, (Some _ | None) ->
        say view ~ko:"현재 설정에 저장된 값입니다." ~en:"Saved in current settings."
    | None, (Offered _ | Listed _ | Written _), Some { window = Some _; _ } ->
        say view ~ko:"이 제공자 서버가 알려 준 값입니다." ~en:"Reported by this provider's server."
    | None, (Offered _ | Listed _ | Written _), (Some { window = None; _ } | None) ->
        say view ~ko:"이 제공자가 이 모델의 컨텍스트 크기를 알려 주지 않습니다."
          ~en:"This provider does not report the context size for this model."
  in
  let ask_window =
    [
      T.line [ T.gap margin; T.text Bright model; T.gap 2; T.text Soft service.label ];
      T.line
        [
          T.gap margin;
          T.text Plain (say view ~ko:"컨텍스트 크기를 입력해 주세요" ~en:"Enter context size");
        ];
      Window.written view ~hint:"200k, 1M, 262144" window;
      T.line [ T.gap margin; T.text Faint whose ];
    ]
  in
  let only words = [ T.line [ T.gap margin; T.text Faint words ] ] in
  let tools =
    match Models_decision.tools view.settings choice line with
    | Its_own -> []
    | (Has_to_have | Not_known) as need ->
        (if need = Has_to_have then
           only
             (say view ~ko:"Keeper가 사용합니다. 도구 지원을 확인한 뒤 Tab으로 선택하세요."
                ~en:"Keepers require tools. Confirm support with Tab.")
         else [])
        @ [
          Window.choices view
            ~label:(say view ~ko:"도구" ~en:"Tools")
            ~chosen:tools
            [
              (Some true, say view ~ko:"도구 지원" ~en:"Supports tools");
              (Some false, say view ~ko:"도구 미지원" ~en:"No tools");
            ];
        ]
  in
  let images =
    let words = function
      | None -> say view ~ko:"미확인" ~en:"Unknown"
      | Some true -> say view ~ko:"이미지 읽기 지원" ~en:"Supports images"
      | Some false -> say view ~ko:"이미지 읽기 미지원" ~en:"No images"
    in
    match Models_decision.images view.settings choice line with
    | Its_own -> []
    | (Has_to_have | Not_known) as need ->
        (if need = Has_to_have then
           only
             (say view ~ko:"이미지 읽기가 필요합니다. 지원 여부를 확인한 뒤 ←→로 선택하세요."
                ~en:"Image input is required. Confirm support with the arrow keys.")
         else [])
        @ [
          Window.choices view
            ~label:(say view ~ko:"이미지 읽기" ~en:"Images")
            ~chosen:images
            (List.map (fun said -> (said, words said)) (Models_choice.images line));
        ]
  in
  ask_window @ tools @ images

(* What stands on the two sides of a model in the list. *)
let columns view =
  T.line
    ~right:[ T.text Faint (say view ~ko:"컨텍스트" ~en:"Context"); T.gap 1 ]
    [ T.gap margin; T.text Faint (say view ~ko:"모델" ~en:"Model") ]

let window ~rows view (choice : Models_choice.t) : Window.t =
  let sheet ~above ~items ~cursor ~below selected : Window.t =
    (* The title remains visible even when no foot rows fit. One item stays
       under the cursor whenever there is a list. *)
    let room = rows - 1 - List.length above - Int.min 1 (List.length items) - List.length below in
    let details, hidden =
      match selected with
      | None -> [], 0
      | Some (line, first) -> reach ~room ~first view choice line
    in
    let heading = title view choice in
    let heading =
      if hidden = 0 then Window.title view heading
      else
        let warnings = if hidden = 1 then "warning" else "warnings" in
        let more =
          match details with
          | [] ->
              say view ~ko:(Printf.sprintf "경고 %d건" hidden)
                ~en:(Printf.sprintf "%d %s" hidden warnings)
          | _ :: _ ->
              say view ~ko:(Printf.sprintf "경고 %d건 더 있음" hidden)
                ~en:(Printf.sprintf "%d more %s" hidden warnings)
        in
        T.line [ T.gap margin; T.text Resting more; T.gap 2; T.text Title (Say.resolve view.lang heading) ]
    in
    { head = heading :: above; items; cursor; foot = below @ details }
  in
  let line = Models_choice.current view.settings choice in
  match choice.question, line with
  | Some asked, Some line ->
      sheet
        ~above:(chosen view choice @ question view choice line asked)
        ~items:[] ~cursor:None ~below:[]
        (Some (line, []))
  | (Some _ | None), _ ->
      let search =
        Window.written view
          ~hint:
            (match choice.purpose with
            | New_order _ ->
                say view ~ko:"모델 또는 제공자 이름. 예: sol high 200k"
                  ~en:"Model or provider name, as in: sol high 200k"
            | Change _ | Add _ | Everywhere _ | Describe _ ->
                say view ~ko:"모델 또는 제공자 이름. 예: sol high"
                  ~en:"Model or provider name, as in: sol high")
          choice.query
      in
      let unfit =
        List.map
          (fun ({ service; accounts } : Models_items.unfit) ->
            match accounts with
            | [] ->
                Models_sentence.calm
                  ~ko:(service.label ^ " 제공자의 이 모델은 이 작업에 사용할 수 없습니다.")
                  ~en:(Printf.sprintf "This model from %s cannot be used for this job." service.label)
            | _ :: _ ->
                let on =
                  Models_words.places
                    (List.map
                       (fun (a : account) -> Models_words.account_of view.settings a.name)
                       accounts)
                in
                Models_sentence.calm
                  ~ko:(on.ko ^ " 계정에서는 이 모델을 이 작업에 사용할 수 없습니다.")
                  ~en:(Printf.sprintf "On %s, this model cannot be used for this job." on.en))
          (Models_choice.unfit view.settings choice)
      in
      let nothing says =
        T.line [ T.gap margin; T.text Resting (Say.resolve view.lang says) ]
      in
      let under_the_list, selected =
        match Models_choice.under_cursor view.settings choice with
        | None when unfit <> [] -> [], None
        | None -> (
            match Models_choice.ready choice with
            | Some (first, next) ->
                ( Models_reach.ready view.settings ~first ~next
                    ~for_everybody:(Models_choice.for_everybody choice)
                  |> List.map (fun says : Models_sentence.t -> { urgent = false; says })
                  |> Window.sentences view ~most:explanation_lines
                , None )
            | None -> [ nothing (Models_decision.why_nothing view.settings choice) ], None)
        | Some (More { service; listing; _ }) ->
            let absent =
              if Models_choice.finds_nothing view.settings choice then
                [ nothing (Models_decision.not_found view.settings choice) ]
              else []
            in
            absent @ Window.sentences view ~most:explanation_lines [ further service listing ], None
        | Some (Line line) ->
            let controls = manners view choice line @ accounts view choice line @ values view choice line in
            controls, Some (line, about_images view choice line @ about_efforts view choice line)
      in
      let items = Models_choice.items view.settings choice in
      let has_context = function
        | Models_items.Line (Offered _ | Listed _) -> true
        | Line (Written _) | More _ -> false
      in
      let columns = if List.exists has_context items then [ columns view ] else [] in
      let below = Window.sentences view ~most:explanation_lines unfit @ under_the_list in
      sheet ~above:(chosen view choice @ (search :: columns)) ~items:(List.map (item view choice) items)
        ~cursor:(Models_choice.cursor ~items choice) ~below selected
