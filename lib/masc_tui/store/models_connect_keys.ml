open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_binding

(* No notice comes of a program that was installed. Its accounts are judged again
   when the settings are read. *)
let look_at service : act =
 fun t ->
  ( Models_store.show (Connect (Reading service)) t
  , [ Models_request.Settings Read; Connections ] )

let look = look_at None

let at_the_first_read ~(before : Models_store.t) (settings : Wire_models.t) : act =
 fun t ->
  if
    Option.is_none (Observed.to_option before.settings)
    && Models_rows.halt settings = Some Models_rows.No_model
    && settings.services = []
    && Option.is_none t.panel
  then (Models_store.show (Connect (Reading None)) t, [ Models_request.Connections ])
  else (t, [])

(* The field is open at once. Only the page where its keys are made has to be
   looked up. *)
let replace_key account : act =
 fun t ->
  let entry = Models_entry.key ~page:None (Again account) in
  (Models_store.show (Get_in { entry; behind = None }) t, [ Models_request.Connections ])

let key_is_elsewhere =
  Say.make
    ~ko:
      "이 계정은 로그인 대신 환경 변수나 API 키를 사용합니다. MASC 서버의 환경 변수나 설정 파일에서 \
       변경하세요."
    ~en:
      "This account uses an environment variable or API key instead of a login. Change it in \
       the MASC server environment or settings file."

(* Nobody signs in to a program that is not there. The window that connects an
   account opens its install guide. *)
let again (service : service) (account : account) =
  let sign_in act = on "l" ~ko:"다시 로그인" ~en:"Sign in again" act in
  match service.kind, account.login_command, account.billing with
  | Client, _, _ when Models_standing.has_no_program account ->
      on "l" ~ko:"설치 방법 보기" ~en:"How to install"
        (look_at (Some service.name))
  | Api, _, _ -> on "l" ~ko:"키 교체" ~en:"Replace key" (replace_key account.name)
  | Client, Some command, _ ->
      let entry = Models_entry.command command (Again account.name) in
      sign_in (show (Get_in { entry; behind = None }))
  | Client, None, Subscription ->
      sign_in (Models_store.sign_in (Again account.name) ~behind:None)
  | Client, None, (Api_key | Local) -> refuses "l" key_is_elsewhere

let enter ~ko ~en act = on ~key:Enter "Enter" ~ko ~en act

(* {1 Choosing what to connect} *)

let its_account (settings : Wire_models.t) name =
  List.find_map
    (fun (service : service) ->
      match service.accounts with
      | account :: _ when String.equal service.name name ->
          Some (Models_rows.Account { service = name; account = account.name })
      | _ :: _ | [] -> None)
    settings.services

let one_login =
  Say.make
    ~ko:"로그인은 하나만 유지할 수 있습니다. 변경하려면 이 계정에서 l을 눌러 다시 로그인하세요."
    ~en:
      "Only one login is kept at a time. To switch accounts, press l on this account and sign \
       in again."

let to_account row says : act =
 fun t ->
  let t = Models_store.close t in
  tell says
    (Option.fold ~none:t ~some:(fun row -> Models_store.go_to (Line row) t) row)

let install page : act =
 fun t ->
  let says =
    Say.make ~ko:"설치 안내를 열었습니다." ~en:"Its install guide is open in your browser."
  in
  (Models_store.tell says t, [ Models_request.Open_page page ])

(* What the line under the cursor, or the order that was chosen, leads to. *)
let go settings connections page (next : Models_connect.next) =
  let window page = Models_connect.Open { connections; page } in
  let behind = window page in
  let get_in entry = show (Get_in { entry; behind = Some behind }) in
  match next with
  | Page ((Placing _ | Choosing _) as page) ->
      enter ~ko:"순서 고르기" ~en:"Choose an order" (show (Connect (window page)))
  | Page (Own _ as page) ->
      enter ~ko:"주소 적기" ~en:"Type its address" (show (Connect (window page)))
  | Joins joining ->
      enter ~ko:"연결" ~en:"Connect"
        (Models_store.ask_from (Some (Connect behind)) (Connect joining))
  | Enters ({ way = Key _ | Login _; _ } as entry) ->
      enter ~ko:"키 넣기" ~en:"Paste its key" (get_in entry)
  | Enters ({ way = Command _; _ } as entry) ->
      enter ~ko:"로그인 방법 보기" ~en:"How to sign in" (get_in entry)
  | Signs_in fresh ->
      enter ~ko:"로그인" ~en:"Sign in"
        (Models_store.sign_in (New fresh) ~behind:(Some behind))
  | Not_here { page = Some page; label = _ } ->
      enter ~ko:"설치 안내 열기" ~en:"Open its install guide" (install page)
  | Not_here { page = None; label } ->
      enter ~ko:"연결" ~en:"Connect"
        (tell
           (Say.make
              ~ko:(Printf.sprintf "이 컴퓨터에 %s 프로그램이 없습니다. 먼저 설치하세요." label)
              ~en:(Printf.sprintf "%s is not on this computer. Install it first." label)))
  | Only_one service ->
      enter ~ko:"그 계정으로 가기" ~en:"Go to its account"
        (to_account (its_account settings service) one_login)
  | Misdirected { service; account } ->
      enter ~ko:"그 계정으로 가기" ~en:"Go to its account"
        (to_account
           (Some (Models_rows.Account { service = service.name; account }))
           (Models_connect_words.not_at_its_command settings service))
  | Already_here ->
      enter ~ko:"연결" ~en:"Connect"
        (tell (Say.make ~ko:"이미 연결했습니다." ~en:"This is connected already."))

let look_again connections choosing =
  let service =
    match Models_connect.current connections choosing with
    | Some (Known (Listed { name; _ })) -> Some name
    | Some (Known (Here _) | Own_server _) | None -> None
  in
  on ~key:Tab "Tab" ~ko:"다시 찾기" ~en:"Look again" (look_at service)

let removes connections choosing kept =
  let behind = Models_connect.Open { connections; page = Choosing choosing } in
  on ~key:Delete "Ctrl+D" ~ko:"삭제" ~en:"Delete"
    (show (Remove_login { kept; behind; attempt = None }))

let choosing settings connections choosing =
  let line item =
    go settings connections (Models_connect.Choosing choosing)
      (Models_connect.next settings connections choosing item)
    :: Option.to_list
         (Option.map (removes connections choosing) (Models_connect.kept item))
  in
  Option.fold ~none:[] ~some:line (Models_connect.current connections choosing)
  @ [ look_again connections choosing; close ~ko:"닫기" ~en:"Close" ]

let back connections (from : Models_connect.choosing) =
  on ~key:Escape "Esc" ~ko:"다른 것 고르기" ~en:"Choose something else"
    (show (Connect (Open { connections; page = Choosing from })))

let placing settings connections (placing : Models_connect.placing) =
  let window = Models_connect.Open { connections; page = Placing placing } in
  let turn by = change (Connect (Models_connect.turn_model by window)) in
  let models =
    match Models_connect.models connections placing with
    | [] | [ _ ] -> []
    | _ :: _ :: _ ->
        [ pair "←→" ~ko:"모델" ~en:"Model" [ (Left, turn (-1)); (Right, turn 1) ] ]
  in
  let goes =
    Option.map
      (go settings connections (Models_connect.Placing placing))
      (Models_connect.placed settings connections placing)
  in
  Option.to_list goes @ models @ [ back connections placing.from ]

let own connections (own : Models_connect.own) =
  let window = Models_connect.Open { connections; page = Own own } in
  let turn by = change (Connect (Models_connect.turn_field by window)) in
  let next =
    match Models_connect.own_joining own with
    | Some joining ->
        enter ~ko:"연결" ~en:"Connect"
          (Models_store.ask_from (Some (Connect window)) (Connect joining))
    | None ->
        enter ~ko:"주소 적기" ~en:"Type the address"
          (change (Connect (Models_connect.on_field Address window)))
  in
  [
    next;
    pair "Tab" ~ko:"다음 칸" ~en:"Next field"
      [ (Tab, turn 1); (Down, turn 1); (Back_tab, turn (-1)); (Up, turn (-1)) ];
    back connections own.from;
  ]

let connect settings : Models_connect.t -> Models_binding.t list = function
  | Reading _ -> [ close ~ko:"닫기" ~en:"Close" ]
  | Unread _ ->
      [ enter ~ko:"다시 불러오기" ~en:"Reload" look; close ~ko:"닫기" ~en:"Close" ]
  | Open { connections; page = Choosing page } -> choosing settings connections page
  | Open { connections; page = Placing page } -> placing settings connections page
  | Open { connections; page = Own page } -> own connections page

(* {1 Removing a login} *)

let remove_login (kept : Models_connect.kept) ~behind ~attempt =
  let remove : act =
   fun t ->
    let attempt, t = Models_store.number t in
    let service = kept.found.service in
    ( Models_store.show (Remove_login { kept; behind; attempt = Some attempt }) t
    , [ Models_request.Remove_login { attempt; service; login = kept.id } ] )
  in
  match attempt with
  | Some _ -> [ close ~ko:"닫기" ~en:"Close" ]
  | None ->
      [
        enter ~ko:"삭제" ~en:"Delete" remove;
        on ~key:Escape "Esc" ~ko:"그대로 두기" ~en:"Keep it" (show (Connect behind));
      ]

(* {1 Getting in} *)

let leave behind : act =
  match behind with
  | None -> quiet Models_store.close
  | Some connect -> show (Connect connect)

let give_up ?(asks_too = []) behind =
  let act : act =
   fun t ->
    let t, requests = leave behind t in
    (t, asks_too @ requests)
  in
  match behind with
  | None -> on ~key:Escape "Esc" ~ko:"취소" ~en:"Cancel" act
  | Some _ -> on ~key:Escape "Esc" ~ko:"다른 항목 선택" ~en:"Choose another" act

let key (settings : Wire_models.t) (entry : Models_entry.t) ~behind ~text =
  let window = Models_panel.Get_in { entry; behind } in
  match String.trim text, entry.into with
  | "", _ -> tell (Say.make ~ko:"키를 붙여 넣으세요." ~en:"Paste the key.")
  | key, New fresh ->
      Models_store.ask_from (Some window)
        (Connect (Models_entry.joining fresh (Pasted_key key)))
  | key, Again account -> (
      match settings.file with
      (* The account can have another address there, and the key would go to it. *)
      | Unread { is_running; _ } -> tell (Models_notice.file_unread ~is_running)
      | Running | Rejected _ | No_model_yet ->
          fun t ->
            let attempt, t = Models_store.number t in
            let entry = Models_entry.sent (Some attempt) entry in
            let revision = settings.revision in
            ( Models_store.show (Get_in { entry; behind }) t
            , [ Models_request.Replace_key { attempt; account; key; revision } ] ))

(* The person says so. Whether it is true shows when the account answers. *)
let signed_in (entry : Models_entry.t) ~behind : act =
  match entry.into with
  | New fresh ->
      Models_store.ask_from
        (Some (Get_in { entry; behind }))
        (Connect (Models_entry.joining fresh Own_login))
  | Again account -> Models_store.try_out Asked_for (Account account)

(* The server accepts one line or key until [input_ready]. Editing the
   next line is independent of submitting it. *)
let submit (entry : Models_entry.t) ~behind ~login (active : Models_entry.login) input t =
  let active = Models_entry.sent_input input active in
  let entry = { entry with way = Login active } in
  ( Models_store.change (Get_in { entry; behind }) t
  , [ Models_request.Write_to_login
        { attempt = active.attempt; sequence = active.sequence; login; input } ] )

let login (entry : Models_entry.t) ~behind : Models_entry.login -> Models_binding.t list =
  function
  | { failed = Some _; _ } ->
      [
        enter ~ko:"다시 시도" ~en:"Try again" (Models_store.sign_in entry.into ~behind);
        give_up behind;
      ]
  (* It is stopped as soon as the server says its name. *)
  | { failed = None; started = None; _ } -> [ give_up behind ]
  | ({ failed = None; started = Some receipt; attempt; text; address; code; delivery; _ } as active) ->
      let login = receipt.login_id in
      let send = submit entry ~behind ~login active in
      let press key = send (Setup_login_key key) in
      let page =
        match address with
        | None -> []
        | Some page ->
            [
              on ~key:Tab "Tab" ~ko:"페이지 다시 열기" ~en:"Open the page again"
                (asks (Open_page page));
              on ~key:Back_tab "Shift+Tab" ~ko:"주소 복사" ~en:"Copy its address"
                (asks (Copy (page :> string)));
            ]
      in
      let actions =
        match delivery with
        | Awaiting_admission _ | Awaiting_delivery | Admission_unknown -> []
        | Ready_for_input ->
            let enter =
              if String.equal text "" then press Login_key_enter
              else send (Setup_login_text text)
            in
            let sends = [ Enter, enter; Up, press Login_key_up; Down, press Login_key_down ] in
            [ (match code with
               | None -> pair "↑↓ Enter" ~ko:"보내기" ~en:"Send" sends
               | Some _ -> { hint = None; keys = sends }) ]
      in
      actions @ page
      @ [ give_up ~asks_too:[ Stop_login { attempt; login }; Hang_up ] behind ]

let get_in settings (entry : Models_entry.t) ~behind =
  match entry.way with
  | Key { attempt = Some _; _ } -> [ close ~ko:"닫기" ~en:"Close" ]
  | Key { text; page; attempt = None } ->
      let page =
        Option.map
          (fun page ->
            on ~key:Tab "Tab" ~ko:"키 발급 페이지 열기" ~en:"Open API key page"
              (asks (Open_page page)))
          page
      in
      let ko, en =
        match entry.into with
        | New _ -> ("연결", "Connect")
        | Again _ -> ("키 교체", "Replace key")
      in
      (enter ~ko ~en (key settings entry ~behind ~text) :: Option.to_list page)
      @ [ give_up behind ]
  | Command command ->
      [
        enter ~ko:"로그인했습니다" ~en:"I have signed in" (signed_in entry ~behind);
        on "c" ~ko:"명령 복사" ~en:"Copy the command" (asks (Copy command));
        give_up behind;
      ]
  | Login status -> login entry ~behind status
