open Masc_tui_core
open Masc_tui_protocol
open Wire_models

(* {1 An order} *)

(* How many names are said before the rest are counted. *)
let names_said = 4

let users (settings : Wire_models.t) name =
  match List.map (fun (k : keeper) -> k.name) (Models_rows.walkers settings name) with
  | [] when Option.equal String.equal settings.spare_order (Some name) ->
      Say.make ~ko:"다른 순서의 모델이 모두 실패하면 해당 순서의 Keeper가 여기로 넘어옵니다."
        ~en:"Used as fallback when every model in another order fails."
  | [] ->
      Say.make ~ko:"이 순서를 사용하는 Keeper가 아직 없습니다." ~en:"No Keeper uses this order yet."
  | names ->
      let count = List.length names in
      let said = String.concat ", " (List.filteri (fun i _ -> i < names_said) names) in
      let rest = count - names_said in
      let who = Models_reach.keepers count in
      if rest <= 0 then
        Say.make
          ~ko:(Printf.sprintf "%s이 사용 중입니다: %s." who.ko said)
          ~en:(Printf.sprintf "Used by %s: %s." who.en said)
      else
        Say.make
          ~ko:(Printf.sprintf "%s이 사용 중입니다: %s 외 %d명." who.ko said rest)
          ~en:(Printf.sprintf "Used by %s: %s and %d more." who.en said rest)

(* The step that keeps the context of an order smaller than its limit. *)
let narrowest (settings : Wire_models.t) (order : order) =
  let limit =
    match order.context_limit with
    | Some _ as own -> own
    | None -> settings.context_cap
  in
  let is_short window = Option.fold ~none:true ~some:(fun limit -> window < limit) limit in
  let is_wider window (step : step) =
    Option.fold ~none:false ~some:(fun other -> other > window) step.window
  in
  let holds_back window = is_short window && List.exists (is_wider window) order.steps in
  let holding window =
    let holds (step : step) = Option.equal Int.equal step.window (Some window) in
    Option.map (fun index -> (index, window)) (List.find_index holds order.steps)
  in
  match
    Option.bind order.window (fun window -> if holds_back window then holding window else None)
  with
  | None -> []
  | Some (index, window) ->
      let model = (List.nth order.steps index).spec.model in
      let tokens = Models_words.tokens window in
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "%d번 %s 모델의 컨텍스트가 %s 토큰까지라 순서 전체 상한이 여기에 맞춰집니다."
               (index + 1) model tokens)
          ~en:
            (Printf.sprintf
               "Step %d (%s) supports up to %s tokens, limiting the whole order."
               (index + 1) model tokens);
      ]

let followers settings name =
  match List.length (Models_rows.followers settings name) with
  | 0 -> []
  | count ->
      let what = Models_reach.jobs count in
      let also_ko, also_en =
        if Models_rows.walkers settings name = [] then ("가", "") else ("도", " too")
      in
      [
        Say.make
          ~ko:(Printf.sprintf "%s%s 이 순서를 따릅니다." what.ko also_ko)
          ~en:(Printf.sprintf "%s %s it%s." what.en (if count = 1 then "follows" else "follow") also_en);
      ]

let patches settings name =
  match List.map (fun (p : patch) -> p.name) (Models_rows.patches settings name) with
  | [] -> []
  | first :: rest ->
      let said = Models_words.some_patches first rest in
      [
        Say.make
          ~ko:(Printf.sprintf "%s에서 이 순서를 호출합니다." said.ko)
          ~en:(Printf.sprintf "Called from %s." said.en);
      ]

let order settings name =
  match List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders with
  | None -> []
  | Some order ->
      (users settings name :: patches settings name)
      @ narrowest settings order @ followers settings name

(* {1 A step} *)

(* The accounts of the step that do not answer, when each is back, and which one is
   called instead of them. *)
let away ~clock settings (step : step) =
  let tone (c : call) = Models_standing.tone ~enabled:c.enabled c.standing in
  let away =
    List.filter_map
      (fun (c : call) ->
        match tone c, c.standing with
        | (Resting | Needs_person), Some standing -> Some (c.account, standing)
        | (Resting | Needs_person), None | (Ready | Off), _ -> None)
      step.calls
  in
  match away with
  | [] -> []
  | _ :: _ ->
      let words = Say.concat ~sep:", " (List.map (Models_standing.named ~clock settings) away) in
      let called =
        match List.find_opt (fun c -> tone c = Models_standing.Ready) step.calls with
        | None -> []
        | Some { account; _ } ->
            let name = Models_words.quoted (Say.literal (Models_words.account settings account)) in
            [ Say.make ~ko:(name.ko ^ " 계정을 호출합니다.") ~en:("Calls " ^ name.en ^ ".") ]
      in
      called
      @ [
          Say.make
            ~ko:("지금 응답하지 못하는 계정: " ^ words.ko ^ ".")
            ~en:("Cannot respond now: " ^ words.en ^ ".");
        ]

(* In the server's own words. They name the value its catalog does not take. *)
let misfit why =
  Say.make
    ~ko:(Printf.sprintf "현재 설정으로는 호출할 수 없어 건너뜁니다: %s." why)
    ~en:(Printf.sprintf "Skipped because it cannot be called with the current settings: %s." why)

let sent_along (spec : spec) =
  match spec.request with
  | [] -> []
  | _ :: _ as values ->
      let values = Models_words.values values in
      [ Say.make ~ko:("추가 요청 옵션: " ^ values ^ ".") ~en:("Request options: " ^ values ^ ".") ]

let step ~clock settings owner index =
  match Models_edit.step_at settings owner index with
  | None -> []
  | Some step ->
      let called =
        match step.refusal with
        | Some why -> [ misfit why ]
        | None ->
            away ~clock settings step
            @ Option.to_list (Models_reach.step settings ~elsewhere:false owner index)
      in
      called @ sent_along step.spec

(* {1 An account} *)

let shares_a_login others =
  Say.make
    ~ko:
      (Printf.sprintf "%s 계정과 같은 로그인을 공유해 한도를 함께 사용합니다."
         (Models_words.joined others))
    ~en:
      (Printf.sprintf "Shares the same login as %s, so they share usage limits."
         (String.concat ", " others))

let shared settings (account : account) =
  match List.map (Models_words.account settings) account.same_login_as with
  | [] -> []
  | _ :: _ as others -> [ shares_a_login others ]

let account ~clock settings ~service ~account:name =
  let of_service (s : service) =
    let is_it (a : account) = String.equal a.name name in
    if String.equal s.name service then
      Option.map (fun a -> (s, a)) (List.find_opt is_it s.accounts)
    else None
  in
  match List.find_map of_service settings.services with
  | None -> []
  | Some (service, account) ->
      let state = Models_standing.account ~clock settings account in
      let is_aside = account.enabled && Option.is_none account.place && not service.undecided in
      List.concat
        [
          [ Say.make ~ko:(state.ko ^ ".") ~en:(state.en ^ ".") ];
          List.map (Models_usage.sentence ~clock)
            (Models_usage.of_account ~now:clock.now account);
          List.map (Say.map (fun words -> words ^ ".")) (Models_usage.heard ~clock account);
          (if is_aside then
             [
               Say.make ~ko:"계정 순서에서 제외된 계정입니다." ~en:"Out of the account order.";
               Models_words.only_where_chosen;
             ]
           else []);
          shared settings account;
          (match account.login with
           | None -> []
           | Some login ->
               [
                 Say.make ~ko:(Printf.sprintf "로그인: %s." login)
                   ~en:(Printf.sprintf "Login: %s." login);
               ]);
        ]

(* An official client sees to both by itself. *)
let abilities (settings : Wire_models.t) ~service ~model =
  let offers =
    List.concat_map
      (fun (s : service) ->
        match s.kind with
        | Api when String.equal s.name service -> s.offers
        | Api | Client -> [])
      settings.services
  in
  match List.find_opt (fun (o : offer) -> String.equal o.model model) offers with
  | None -> []
  | Some { takes_tools; takes_images; _ } ->
      let tools =
        if takes_tools then Say.make ~ko:"도구 사용을 지원합니다." ~en:"Supports tools."
        else Say.make ~ko:"도구 사용을 지원하지 않습니다." ~en:"Does not support tools."
      in
      let images =
        match takes_images with
        | None -> []
        | Some true -> [ Say.make ~ko:"이미지 읽기를 지원합니다." ~en:"Supports reading images." ]
        | Some false -> [ Say.make ~ko:"이미지 읽기를 지원하지 않습니다." ~en:"Does not support reading images." ]
      in
      tools :: images

let described settings ~service ~model =
  let { Models_reach.owners; _ } = Models_reach.places settings ~service ~model in
  let written = Say.make ~ko:"직접 등록한 모델입니다." ~en:"Manually configured model." in
  let used =
    match owners with
    | [] -> Say.make ~ko:"아직 사용하는 곳이 없습니다." ~en:"Not used anywhere yet."
    | _ :: _ ->
        let names = Say.concat ~sep:", " (List.map Models_words.owner owners) in
        Say.make ~ko:(Printf.sprintf "사용처: %s." names.ko)
          ~en:(Printf.sprintf "Used by: %s." names.en)
  in
  (written :: abilities settings ~service ~model) @ [ used ]

let service settings name =
  match List.find_opt (fun (s : service) -> String.equal s.name name) settings.services with
  | None -> []
  (* Nothing calls it before the first order. *)
  | Some { undecided = true; _ } when settings.orders = [] ->
      [
        Say.make ~ko:"순서에 넣으려면 먼저 호출할 계정 순서를 정하세요."
          ~en:"Set the account order before adding it to a model order.";
      ]
  | Some { undecided = true; _ } ->
      [
        Say.make ~ko:"먼저 호출할 계정 순서가 아직 정해지지 않았습니다."
          ~en:"Account order has not been set yet.";
      ]
  | Some { start = First; _ } ->
      [
        Say.make ~ko:"1번 계정이 휴식 중이면 2번 계정으로 넘어갑니다."
          ~en:"When account 1 is resting, requests fall back to account 2.";
      ]
  | Some { start = By_keeper; _ } -> [ Models_words.spread_over_accounts ]

(* {1 A job} *)

let job (settings : Wire_models.t) name =
  match List.find_opt (fun (j : job) -> String.equal j.name name) settings.jobs with
  | None -> Option.to_list (Models_words.job name).about
  | Some job ->
      let longest =
        match job.max_output_tokens with
        | None -> []
        | Some tokens ->
            let tokens = Models_words.tokens tokens in
            [
              Say.make
                ~ko:(Printf.sprintf "최대 출력 길이는 %s 토큰입니다." tokens)
                ~en:(Printf.sprintf "Maximum output length is %s tokens." tokens);
            ]
      in
      Models_words.about_job job @ longest

let follows_default (settings : Wire_models.t) =
  match settings.default_order with
  | None -> []
  | Some order ->
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "모델을 따로 지정하면 「%s」 순서의 모델을 가져옵니다. 그다음 여기서 수정하세요."
               order)
          ~en:
            (Printf.sprintf
               "Custom models start as a copy of “%s”. Edit them here afterward." order);
      ]

(* {1 The line} *)

let not_set =
  Say.make ~ko:"지정하지 않으면 MASC가 자동으로 선택합니다."
    ~en:"Not set; MASC selects a model automatically."

let named ~ko ~en names =
  let names = String.concat ", " names in
  [ Say.make ~ko:(Printf.sprintf "%s: %s." ko names) ~en:(Printf.sprintf "%s: %s." en names) ]

let without_order (settings : Wire_models.t) =
  let names =
    named ~ko:"모델이 없는 Keeper" ~en:"Keepers without a model"
      (List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings))
  in
  match settings.orders with
  | [] -> names
  | _ :: _ ->
      Say.make ~ko:"모델 순서에 배정하면 응답할 수 있습니다."
        ~en:"Assign them to a model order so they can respond."
      :: names

let picked settings ({ seat; step; picked; answers_now = _ } as media : media) =
  let named ~ko ~en ({ model; effort; account } : pick) =
    let model =
      Say.concat ~sep:" "
        (Say.literal model :: Option.to_list (Models_words.manner ~effort ~thinking:None))
    in
    let account = Models_words.account_of settings account in
    Say.make
      ~ko:(Printf.sprintf "%s: %s, %s." ko model.ko account.ko)
      ~en:(Printf.sprintf "%s: %s, %s." en model.en account.en)
  in
  let runs = Option.is_none (Models_rows.halt settings) in
  match seat, step, picked with
  | (Reads_images | Makes_images), None, Some pick ->
      Some (named ~ko:"현재 모델" ~en:"Current model" pick)
  | (Reads_images | Makes_images), None, None when runs ->
      Some
        (Say.make ~ko:"현재 호출할 수 있는 모델이 없습니다."
           ~en:"No model can be called right now.")
  | Makes_images, Some _, Some pick when Models_rows.is_away media ->
      Some (named ~ko:"대신 호출하는 모델" ~en:"Called instead" pick)
  | Makes_images, Some _, None when runs && Models_rows.is_away media ->
      Some
        (Say.make ~ko:"대신 호출하는 모델이 없습니다." ~en:"No other model is called instead.")
  | (Reads_images | Makes_images), (None | Some _), (None | Some _) -> None

let empty_seat settings seat =
  let picked =
    List.find_opt (fun (m : media) -> m.seat = seat) settings.media
    |> Fun.flip Option.bind (picked settings)
  in
  (not_set :: Option.to_list picked) @ Option.to_list (Models_words.seat seat).about

let quiet_jobs settings =
  let name (work : Models_rows.work) =
    match work with
    | Internal job -> (Models_words.job job.name).name
    | Image_seat { seat; _ } -> (Models_words.seat seat).name
  in
  List.map name (Models_rows.jobs settings).quiet

let of_row ~clock (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Without_order -> without_order settings
  | Order name -> order settings name
  | Step { owner; step = index; was = _ } -> step ~clock settings owner index
  | Empty_seat seat -> empty_seat settings seat
  | Unused_orders ->
      named ~ko:"사용하는 Keeper가 없는 순서" ~en:"Unused orders"
        (List.map (fun (o : order) -> o.name) (Models_rows.orders settings).unused)
  | Context_cap ->
      [
        Say.make ~ko:"컨텍스트는 모델이 한 번에 읽을 수 있는 토큰 양입니다."
          ~en:"Context is how many tokens a model can read at once.";
        Say.make ~ko:"별도 상한이 없는 순서와 내부 작업에 적용됩니다."
          ~en:"Applies to internal jobs and orders without their own limit.";
      ]
  | Service name -> service settings name
  | Account { service; account = name } -> account ~clock settings ~service ~account:name
  | Described { service; model } -> described settings ~service ~model
  | Off_services ->
      named ~ko:"활성화된 계정이 없는 제공자" ~en:"Providers with no enabled account"
        (List.filter_map
           (fun (s : service) -> if Models_rows.is_off s then Some s.label else None)
           settings.services)
  | Job name -> job settings name
  | Follows_default _ -> follows_default settings
  | Quiet_jobs ->
      let names = Say.concat ~sep:", " (quiet_jobs settings) in
      [
        Say.make
          ~ko:(Printf.sprintf "접힌 작업: %s." names.ko)
          ~en:(Printf.sprintf "Folded jobs: %s." names.en);
      ]

let line ~clock settings row =
  match Models_subject.of_row settings row, of_row ~clock settings row with
  | None, says -> says
  | Some _, [] -> []
  | Some name, first :: rest -> Say.concat ~sep:": " [ name; first ] :: rest
