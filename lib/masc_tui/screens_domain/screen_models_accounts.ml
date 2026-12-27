open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

let billing view (service : service) =
  List.fold_left
    (fun said (a : account) ->
      let words = Say.resolve view.lang (Models_words.billing a.billing) in
      if List.mem words said then said else said @ [ words ])
    [] service.accounts
  |> String.concat " · "

let account_state view (account : account) =
  let tone = Models_standing.tone ~enabled:account.enabled account.standing in
  let words =
    Say.resolve view.lang (Models_standing.account ~clock:view.clock view.settings account)
  in
  (tone, String.capitalize_ascii words)

let rec apart : T.piece list -> T.piece list = function
  | ([] | [ _ ]) as pieces -> pieces
  | piece :: rest -> piece :: T.gap 2 :: apart rest

let is_aside (service : service) (account : account) =
  account.enabled && Option.is_none account.place && not service.undecided

(* What an account that does not answer does. A narrow line has it elsewhere. *)
let state_at_the_end view account =
  match account_state view account with
  | Ready, _ -> []
  | ((Resting | Needs_person | Off) as tone), words ->
      if is_wide view then [ T.text (Screen_models_steps.ink_of tone) words ] else []

let at_the_end view (service : service) (account : account) =
  let faint says = T.text Faint (Say.resolve view.lang says) in
  let heard =
    if account.enabled then Models_usage.heard ~clock:view.clock account else []
  in
  let aside =
    if is_aside service account then
      [ Say.make ~ko:"계정 순서에서 제외됨" ~en:"Out of the account order" ]
    else []
  in
  let refused = Option.to_list (Models_standing.refused ~clock:view.clock account) in
  apart (List.map faint (heard @ aside @ refused) @ state_at_the_end view account)

(* {1 Whose it is} *)

let login_of (account : account) =
  match account.login with
  | Some login when not (String.equal login account.label) -> Some login
  | Some _ | None -> None

let has_logins (service : service) =
  List.exists (fun a -> Option.is_some (login_of a)) service.accounts

let least_login = 8
let most_login = 24
let after_login = 2

(* The number, the name and the dot. *)
let name_width ~labels = indent + labels + 4

(* The logins get what the windows and the states leave them, and are cut short
   before any of those is left out. *)
let login_width view ~labels ~bars services =
  let services = List.filter has_logins services in
  let logins (service : service) = List.filter_map login_of service.accounts in
  let taken service (account : account) =
    let windows =
      if account.enabled then Screen_models_bars.width (bars service) account else 0
    in
    match state_at_the_end view account with
    | [] -> windows
    | _ :: _ as state -> windows + after_login + T.width state
  in
  let most =
    List.concat_map (fun (s : service) -> List.map (taken s) s.accounts) services
    |> List.fold_left Int.max 0
  in
  let room = view.width - name_width ~labels - after_login - most in
  column ~least:0
    ~most:(Int.max least_login (Int.min most_login room))
    (List.concat_map logins services)

let account_line view (service : service) ~labels ~logins ~bars (account : account) =
  let row = Models_rows.Account { service = service.name; account = account.name } in
  let placed = List.filter (fun (a : account) -> Option.is_some a.place) service.accounts in
  let number =
    match account.place with
    | Some place when List.length placed > 1 ->
        T.number Faint number_width (string_of_int (place + 1))
    | Some _ | None -> T.gap number_width
  in
  let tone, words = account_state view account in
  let name_ink : T.ink = match tone with Off -> Faint | Ready | Resting | Needs_person -> Plain in
  let whose =
    if has_logins service then
      [
        T.cell Faint logins (Option.value (login_of account) ~default:"");
        T.gap after_login;
      ]
    else []
  in
  let before =
    [ T.gap margin; number; T.gap 2; T.cell name_ink labels account.label; T.gap 1; T.dot tone; T.gap 2 ]
    @ whose
  in
  let right = at_the_end view service account in
  let line ~before windows =
    let usage =
      if account.enabled then Screen_models_bars.from_most bars account windows else [ [] ]
    in
    roomiest view ~right before usage
  in
  let text =
    match tone with
    | Ready when account.usage <> [] -> line ~before Every
    | Ready -> line ~before:(before @ [ T.text Faint words ]) Every
    | (Resting | Needs_person | Off) as tone ->
        if is_wide view then line ~before Every
        else
          let state = T.text (Screen_models_steps.ink_of tone) words in
          (* It stands where the window it used up would. *)
          let short = Int.max 0 (Screen_models_bars.slot bars - T.width [ state ]) in
          line ~before:(before @ [ state; T.gap (short + Screen_models_bars.between) ])
            Not_used_up
  in
  selectable view row text

let described_line view (service : service) (offer : offer) =
  let row = Models_rows.Described { service = service.name; model = offer.model } in
  let window =
    match offer.window with
    | None -> say view ~ko:"컨텍스트 크기 미보고" ~en:"context size unreported"
    | Some window ->
        let window = Models_words.tokens window in
        say view ~ko:("컨텍스트 " ^ window) ~en:("Context " ^ window)
  in
  selectable view row
    (T.line
       ~right:[ T.text Faint window ]
       [
         T.gap indent;
         T.text Plain offer.model;
         T.gap 2;
         T.text Faint (say view ~ko:"수동 등록 모델" ~en:"Manually configured");
       ])

let service_lines view ~labels ~logins ~bars (service : service) =
  let start =
    (* Before the first order nothing calls it, so nobody has to say yet. *)
    if service.undecided && view.settings.orders = [] then []
    else if service.undecided then
      [
        T.text Resting
          (say view ~ko:"우선 호출할 계정이 아직 설정되지 않았습니다."
             ~en:"No primary account order has been set yet.");
      ]
    else
      match service.start with
      | First -> [ T.text Faint (say view ~ko:"1번 계정부터" ~en:"From account 1") ]
      | By_keeper -> [ T.text Faint (say view ~ko:"Keeper별 분산 배정" ~en:"Distribute across Keepers") ]
  in
  let name = [ T.gap margin; T.text Bright service.label; T.gap 2; T.text Faint (billing view service) ] in
  let row = Models_rows.Service service.name in
  let head =
    if List.exists (Models_rows.equal row) (Models_rows.of_service service) then
      selectable view row (T.line ~right:start name)
    else [ { row = None; text = T.line name } ]
  in
  List.concat
    [
      head;
      List.concat_map
        (account_line view service ~labels ~logins ~bars:(bars service))
        service.accounts;
      List.concat_map
        (fun (o : offer) -> if o.described then described_line view service o else [])
        service.offers;
    ]

let lines view =
  let services = view.settings.services in
  let off, on = List.partition Models_rows.is_off services in
  let labels =
    column ~least:6 ~most:18
      (List.concat_map
         (fun (s : service) -> List.map (fun (a : account) -> a.label) s.accounts)
         services)
  in
  let bars = Screen_models_bars.of_service view ~is_short:(List.exists has_logins services) in
  let logins = login_width view ~labels ~bars services in
  let of_service = service_lines view ~labels ~logins ~bars in
  (* The bar alone does not tell what was used from what is left. *)
  let what_bars_say =
    let has_bar (u : usage) = Option.is_some u.used_fraction in
    let speaks (a : account) = List.exists has_bar a.usage in
    if List.exists (fun (s : service) -> List.exists speaks s.accounts) services then
      [ ("막대는 사용량입니다.", "The bars show what is used.") ]
    else []
  in
  let head =
    title view ~ko:"함께 쓰는 모델 계정" ~en:"Shared model accounts"
      ~about:
        (let by_hand = ("< >로 순서를 바꿉니다.", "< > changes their order.") in
         match List.filter Models_rows.takes_turns services with
         | [] -> what_bars_say
         | ranked when List.exists (fun (s : service) -> s.start = By_keeper) ranked ->
             [
               ( "한 계정이 안 되면 다음 계정을 씁니다."
               , "When one cannot answer, the next one is used." );
               by_hand;
             ]
             @ what_bars_say
         | _ :: _ ->
             [
               ( "위 계정부터 쓰고, 안 되면 다음 계정을 씁니다."
               , "The one on top is used first. When it cannot answer, the next one is." );
               by_hand;
             ]
             @ what_bars_say)
  in
  let folded =
    match off with
    | [] -> []
    | _ :: _ ->
        let count = List.length off in
        let is_open = view.folds.off in
        let line =
          fold view Off_services ~is_open
            ~holds:(List.map (fun (s : service) -> s.label) off)
            ~open_:(say view ~ko:"비활성 제공자 접기" ~en:"Hide inactive providers")
            ~closed:
              (say view
                 ~ko:(Printf.sprintf "비활성 제공자 %d개 보기" count)
                 ~en:
                   (if count = 1 then "Show 1 inactive provider"
                    else Printf.sprintf "Show %d inactive providers" count))
        in
        line :: (if is_open then List.map of_service off else [])
  in
  head @ between view @ spaced view (List.map of_service on @ folded)
