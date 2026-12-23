open Masc_tui_core
open Masc_tui_protocol
open Wire_models

(* {1 An order} *)

(* How many names are said before the rest are counted. *)
let names_said = 4

let users (settings : Wire_models.t) name =
  match List.map (fun (k : keeper) -> k.name) (Models_rows.walkers settings name) with
  | [] when Option.equal String.equal settings.spare_order (Some name) ->
      Say.make ~ko:"한 순서의 모델이 모두 안 되면 그 순서의 Keeper가 여기로 넘어옵니다."
        ~en:"Called when every step of another order fails."
  | [] ->
      Say.make ~ko:"이 순서를 쓰는 Keeper가 아직 없습니다." ~en:"No Keeper uses this order yet."
  | names ->
      let count = List.length names in
      let said = String.concat ", " (List.filteri (fun i _ -> i < names_said) names) in
      let rest = count - names_said in
      let who = Models_reach.keepers count in
      if rest <= 0 then
        Say.make
          ~ko:(Printf.sprintf "%s이 씁니다: %s." who.ko said)
          ~en:(Printf.sprintf "Used by %s: %s." who.en said)
      else
        Say.make
          ~ko:(Printf.sprintf "%s이 씁니다: %s 외 %d명." who.ko said rest)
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
               "%d번 %s 모델이 %s 토큰까지만 받아서 순서 전체가 거기에 맞춥니다." (index + 1) model
               tokens)
          ~en:
            (Printf.sprintf
               "Number %d, %s, takes only %s tokens, so the whole order keeps to that."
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

let order settings name =
  match List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders with
  | None -> []
  | Some order ->
      List.concat
        [
          [ users settings name ];
          narrowest settings order;
          followers settings name;
          Models_reach.fusion [ order ];
        ]

(* {1 A step} *)

(* The accounts of the step that do not answer, and when each is back. *)
let away ~clock settings (step : step) =
  let away =
    List.filter_map
      (fun (c : call) ->
        match Models_standing.tone ~enabled:c.enabled c.standing, c.standing with
        | (Resting | Needs_person), Some standing -> Some (c.account, standing)
        | (Resting | Needs_person), None | (Ready | Off), _ -> None)
      step.calls
  in
  match away with
  | [] -> []
  | _ :: _ ->
      let words = Say.concat ~sep:", " (List.map (Models_standing.named ~clock settings) away) in
      [ Say.make ~ko:(words.ko ^ ".") ~en:(words.en ^ ".") ]

(* In the server's own words. They name the value its catalog does not take. *)
let misfit why =
  Say.make
    ~ko:(Printf.sprintf "지금 설정으로는 부르지 못해 건너뜁니다: %s." why)
    ~en:(Printf.sprintf "Skipped, as it cannot be called as it is set: %s." why)

let sent_along (spec : spec) =
  match spec.request with
  | [] -> []
  | _ :: _ as values ->
      let values = Models_words.values values in
      [ Say.make ~ko:("함께 보내는 값: " ^ values ^ ".") ~en:("Sent along: " ^ values ^ ".") ]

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
      (Printf.sprintf "%s 계정과 같은 로그인이라 한도를 나눠 씁니다."
         (Models_words.joined others))
    ~en:
      (Printf.sprintf "Same login as %s, so they share one allowance."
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
               Say.make ~ko:"평소에는 빼 둡니다." ~en:"Kept aside.";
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
        if takes_tools then Say.make ~ko:"도구를 씁니다." ~en:"It uses tools."
        else Say.make ~ko:"도구를 못 씁니다." ~en:"It uses no tools."
      in
      let images =
        match takes_images with
        | None -> []
        | Some true -> [ Say.make ~ko:"그림을 읽습니다." ~en:"It reads images." ]
        | Some false -> [ Say.make ~ko:"그림을 못 읽습니다." ~en:"It reads no images." ]
      in
      tools :: images

let described settings ~service ~model =
  let { Models_reach.owners; _ } = Models_reach.places settings ~service ~model in
  let written = Say.make ~ko:"직접 적은 모델입니다." ~en:"You wrote this model down." in
  let used =
    match owners with
    | [] -> Say.make ~ko:"아직 부르는 곳이 없습니다." ~en:"Nothing calls it yet."
    | _ :: _ ->
        let names = Say.concat ~sep:", " (List.map Models_words.owner owners) in
        Say.make ~ko:(Printf.sprintf "부르는 곳: %s." names.ko)
          ~en:(Printf.sprintf "Called by %s." names.en)
  in
  (written :: abilities settings ~service ~model) @ [ used ]

let service settings name =
  match List.find_opt (fun (s : service) -> String.equal s.name name) settings.services with
  | None -> []
  (* Nothing calls it before the first order. *)
  | Some { undecided = true; _ } when settings.orders = [] ->
      [
        Say.make ~ko:"순서에 넣으려면 어느 계정부터 부를지 정하세요."
          ~en:"To use it in an order, say which account comes first.";
      ]
  | Some { undecided = true; _ } ->
      [
        Say.make ~ko:"어느 계정부터 부를지 아직 정하지 않았습니다."
          ~en:"Nobody has said which account comes first.";
      ]
  | Some { start = First; _ } ->
      [
        Say.make ~ko:"1번 계정이 쉬면 2번으로 넘어갑니다."
          ~en:"When account 1 rests, account 2 is called.";
      ]
  | Some { start = By_keeper; _ } -> [ Models_words.spread_over_accounts ]

(* {1 A job} *)

let job (settings : Wire_models.t) name =
  let about = Option.to_list (Models_words.job name).about in
  match List.find_opt (fun (j : job) -> String.equal j.name name) settings.jobs with
  | None -> about
  | Some job ->
      let longest =
        match job.max_output_tokens with
        | None -> []
        | Some tokens ->
            let tokens = Models_words.tokens tokens in
            [
              Say.make
                ~ko:(Printf.sprintf "답은 %s 토큰까지 받습니다." tokens)
                ~en:(Printf.sprintf "An answer can be up to %s tokens." tokens);
            ]
      in
      about @ longest

let follows_default (settings : Wire_models.t) =
  match settings.default_order with
  | None -> []
  | Some order ->
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "모델을 따로 정하면 「%s」 순서의 모델을 가져옵니다. 그다음 여기서 바꾸세요."
               order)
          ~en:
            (Printf.sprintf
               "Its own models begin as those of “%s”. Change them here after that." order);
      ]

(* {1 The line} *)

let not_set = Say.make ~ko:"정하지 않아 MASC가 고릅니다." ~en:"Not set, so MASC picks one."

let named ~ko ~en names =
  let names = String.concat ", " names in
  [ Say.make ~ko:(Printf.sprintf "%s: %s." ko names) ~en:(Printf.sprintf "%s: %s." en names) ]

(* Why there is no order to see though the Keepers have models. *)
let old_ways (settings : Wire_models.t) =
  let they_go_on =
    match Models_rows.halt settings with
    | None ->
        [
          Say.make ~ko:"Keeper는 지금 쓰는 모델을 그대로 씁니다."
            ~en:"Your Keepers go on with the models they use now.";
        ]
    (* Nobody answers, and the top of the screen says so. *)
    | Some (Not_read_yet | Not_accepted _) -> []
  in
  [
    Say.concat ~sep:" "
      (Say.make
         ~ko:"설정 파일에 모델이 옛 방식으로 적혀 있어 여기에 순서로 나오지 않습니다."
         ~en:
           "The settings file gives the models the old way, so they are not shown here as \
            orders."
      :: they_go_on);
    Say.make
      ~ko:
        "화면에서 고치려면 n 으로 새 순서를 만들고, w 로 Keeper를 그 순서로 옮기세요. 지금 쓰는 모델은 runtime.toml 에 적혀 있습니다."
      ~en:
        "To change a model on the screen, make a new order with n and move the Keepers to \
         it with w. The models they use now are in runtime.toml.";
  ]

let without_order (settings : Wire_models.t) (apart : Models_rows.apart) =
  let names = List.map (fun (k : keeper) -> k.name) (Models_rows.without_order settings apart) in
  let first =
    match settings.orders with
    | [] -> [ Say.make ~ko:"첫 순서를 만드세요." ~en:"Make the first order." ]
    | _ :: _ -> []
  in
  match apart with
  | No_model when Models_edit.answers_everybody settings ->
      first @ [ Say.make ~ko:"모든 Keeper가 그 순서를 씁니다." ~en:"Every Keeper will go by it." ]
  | No_model ->
      first
      @ [
          Say.make ~ko:"순서로 옮기면 답할 수 있습니다."
            ~en:"Move them to an order, and they can answer.";
        ]
      @ named ~ko:"모델이 없는 Keeper" ~en:"Keepers without a model" names
  | Outside_orders ->
      first
      @ [
          Say.make ~ko:"순서로 옮기면 누가 답하는지 보이고, 여기서 바꿀 수 있습니다."
            ~en:"Once they are on an order, you see who answers them and can change it here.";
        ]
      @ named ~ko:"순서를 쓰지 않는 Keeper" ~en:"Keepers on no order" names

let of_row ~clock (settings : Wire_models.t) (row : Models_rows.t) =
  match row with
  | Without_order apart -> without_order settings apart
  | Order name -> order settings name
  | Step { owner; step = index; was = _ } -> step ~clock settings owner index
  | Empty_seat seat -> not_set :: Option.to_list (Models_words.seat seat).about
  | Unused_orders ->
      named ~ko:"쓰는 Keeper가 없는 순서" ~en:"Orders nobody uses"
        (List.map (fun (o : order) -> o.name) (Models_rows.orders settings).unused)
  | Context_cap ->
      [
        Say.make ~ko:"컨텍스트는 모델이 한 번에 읽는 양입니다."
          ~en:"The context is how much a model reads at once.";
        Say.make ~ko:"따로 정하지 않은 순서와 내부 작업에 적용합니다."
          ~en:"It holds for internal jobs and for every order with no limit of its own.";
      ]
  | Service name -> service settings name
  | Account { service; account = name } -> account ~clock settings ~service ~account:name
  | Described { service; model } -> described settings ~service ~model
  | Off_services ->
      named ~ko:"계정이 모두 꺼진 서비스" ~en:"Services with every account off"
        (List.filter_map
           (fun (s : service) -> if Models_rows.is_off s then Some s.label else None)
           settings.services)
  | Job name -> job settings name
  | Follows_default _ -> follows_default settings

let line ~clock settings row =
  match Models_subject.of_row settings row, of_row ~clock settings row with
  | None, says -> says
  | Some _, [] -> []
  | Some name, first :: rest -> Say.concat ~sep:": " [ name; first ] :: rest
