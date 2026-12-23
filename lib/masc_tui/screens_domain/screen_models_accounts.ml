open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Screen_models_line
module T = Screen_models_text

let billing view (service : service) =
  let one = function
    | Subscription -> say view ~ko:"구독" ~en:"Subscription"
    | Api_key -> say view ~ko:"API 요금" ~en:"Pay per use"
    | Local -> say view ~ko:"내 컴퓨터" ~en:"Your machine"
  in
  List.fold_left
    (fun said (a : account) ->
      let words = one a.billing in
      if List.mem words said then said else said @ [ words ])
    [] service.accounts
  |> String.concat " · "

let account_state view (account : account) =
  let tone = Models_standing.tone ~enabled:account.enabled account.standing in
  let words =
    if Models_standing.needs_login ~enabled:account.enabled account.standing then
      say view ~ko:"다시 로그인하세요" ~en:"Sign in again"
    else
      Say.resolve view.lang (Models_standing.account ~clock:view.clock view.settings account)
  in
  (tone, String.capitalize_ascii words)

let rec apart : T.piece list -> T.piece list = function
  | ([] | [ _ ]) as pieces -> pieces
  | piece :: rest -> piece :: T.gap 2 :: apart rest

let account_line view (service : service) ~labels ~bars (account : account) =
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
  let before =
    [ T.gap margin; number; T.gap 2; T.cell name_ink labels account.label; T.gap 1; T.dot tone; T.gap 2 ]
  in
  let is_aside = Option.is_none account.place && account.enabled && not service.undecided in
  let aside =
    if is_aside then
      [ T.text Faint (say view ~ko:"이름을 적은 순서에서만 씁니다" ~en:"Used only where it is named") ]
    else []
  in
  let refused =
    match Models_standing.refused ~clock:view.clock account with
    | None -> []
    | Some says -> [ T.text Faint (Say.resolve view.lang says) ]
  in
  let heard =
    if account.enabled then
      List.map
        (fun says -> T.text Faint (Say.resolve view.lang says))
        (Models_usage.heard ~clock:view.clock account)
    else []
  in
  let line ?(state = []) ~before windows =
    let right = apart (heard @ aside @ refused @ state) in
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
        let state = T.text (Screen_models_steps.ink_of tone) words in
        if is_wide view then line ~state:[ state ] ~before Every
        else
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
    | None -> say view ~ko:"컨텍스트 모름" ~en:"context unknown"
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
         T.text Faint (say view ~ko:"직접 적은 모델" ~en:"Written down by hand");
       ])

let service_lines view ~labels (service : service) =
  let bars = Screen_models_bars.of_service view service in
  let start =
    (* Before the first order nothing calls it, so nobody has to say yet. *)
    if service.undecided && view.settings.orders = [] then []
    else if service.undecided then
      [
        T.text Resting
          (say view ~ko:"어느 계정부터 부를지 아직 정하지 않았습니다."
             ~en:"Nobody has said which account comes first.");
      ]
    else
      match service.start with
      | First -> [ T.text Faint (say view ~ko:"1번 계정부터" ~en:"From account 1") ]
      | By_keeper -> [ T.text Faint (say view ~ko:"Keeper마다 나눠서" ~en:"Spread over Keepers") ]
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
      List.concat_map (account_line view service ~labels ~bars) service.accounts;
      List.concat_map
        (fun (o : offer) -> if o.described then described_line view service o else [])
        service.offers;
    ]

let lines view =
  let off, on = List.partition Models_rows.is_off view.settings.services in
  let labels =
    column ~least:6 ~most:18
      (List.concat_map
         (fun (s : service) -> List.map (fun (a : account) -> a.label) s.accounts)
         view.settings.services)
  in
  let head =
    title view ~ko:"계정" ~en:"Accounts"
      ~about:
        (if List.exists Models_rows.takes_turns view.settings.services then
           [ ("위에 있는 계정부터 씁니다.", "The one on top is used first.") ]
         else [])
  in
  let folded =
    match off with
    | [] -> []
    | _ :: _ ->
        let count = List.length off in
        let is_open = view.folds.off in
        let line =
          fold view Off_services ~is_open
            ~open_:(say view ~ko:"꺼 둔 서비스 접기" ~en:"Hide the services that are off")
            ~closed:
              (say view
                 ~ko:(Printf.sprintf "꺼 둔 서비스 %d개 보기" count)
                 ~en:
                   (if count = 1 then "Show 1 service that is off"
                    else Printf.sprintf "Show %d services that are off" count))
        in
        line :: (if is_open then List.map (service_lines view ~labels) off else [])
  in
  (head :: between view) @ spaced view (List.map (service_lines view ~labels) on @ folded)
