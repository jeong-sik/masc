open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_binding

let look aim : act =
 fun t -> (Models_store.show (Connect (Reading aim)) t, [ Models_request.Connections ])

let again (service : service) account =
  let ko, en =
    match service.kind with
    | Client -> ("다시 로그인", "Sign in again")
    | Api -> ("키 바꾸기", "Replace its key")
  in
  on "l" ~ko ~en (look (Into account))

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
    ~ko:"로그인은 하나만 둘 수 있습니다. 바꾸려면 이 계정에서 l을 눌러 다시 로그인하세요."
    ~en:
      "It keeps only one login. To change who is signed in, press l on this account and sign \
       in again."

let to_its_account settings service : act =
 fun t ->
  let t = Models_store.close t in
  let t =
    Option.fold ~none:t
      ~some:(fun row -> Models_store.stand_on row t)
      (its_account settings service)
  in
  tell one_login t

let install page : act =
 fun t ->
  let says =
    Say.make ~ko:"설치 안내를 열었습니다. 설치한 뒤 Tab을 눌러 다시 찾으세요."
      ~en:"The guide is open in your browser. Install it, then press Tab to look again."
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
      enter ~ko:"주소 적기" ~en:"Enter its address" (show (Connect (window page)))
  | Joins joining ->
      enter ~ko:"연결" ~en:"Connect"
        (Models_store.ask_from (Some (Connect behind)) (Connect joining))
  | Enters ({ way = Key _ | Login _; _ } as entry) ->
      enter ~ko:"키 넣기" ~en:"Enter a key" (get_in entry)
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
      enter ~ko:"그 계정으로 가기" ~en:"Go to its account" (to_its_account settings service)
  | Already_here ->
      enter ~ko:"연결" ~en:"Connect"
        (tell (Say.make ~ko:"이미 연결했습니다." ~en:"This is connected already."))

let look_again =
  on ~key:Tab "Tab" ~ko:"다시 찾기" ~en:"Look again" (look New_account)

let removes connections choosing kept =
  let behind = Models_connect.Open { connections; page = Choosing choosing } in
  on ~key:Delete "Ctrl+D" ~ko:"지우기" ~en:"Remove"
    (show (Remove_login { kept; behind; is_sent = false }))

let choosing settings connections choosing =
  let line item =
    go settings connections (Models_connect.Choosing choosing)
      (Models_connect.next settings connections choosing item)
    :: Option.to_list
         (Option.map (removes connections choosing) (Models_connect.kept item))
  in
  Option.fold ~none:[] ~some:line (Models_connect.current connections choosing)
  @ [ look_again; close ~ko:"닫기" ~en:"Close" ]

let back connections (from : Models_connect.choosing) =
  on ~key:Escape "Esc" ~ko:"다른 것 고르기" ~en:"Choose something else"
    (show (Connect (Open { connections; page = Choosing from })))

let placing settings connections (placing : Models_connect.placing) =
  let window = Models_connect.Open { connections; page = Placing placing } in
  let turn by = show (Connect (Models_connect.turn_model by window)) in
  let models =
    match Models_connect.models connections placing with
    | [] | [ _ ] -> []
    | _ :: _ :: _ ->
        [ pair "←→" ~ko:"모델" ~en:"Model" [ (Left, turn (-1)); (Right, turn 1) ] ]
  in
  (go settings connections (Models_connect.Placing placing)
     (Models_connect.placed settings connections placing)
  :: models)
  @ [ back connections placing.from ]

let own connections (own : Models_connect.own) =
  let window = Models_connect.Open { connections; page = Own own } in
  let turn by = show (Connect (Models_connect.turn_field by window)) in
  let on_field field = show (Connect (Models_connect.on_field field window)) in
  let next =
    match Models_connect.own_joining own with
    | Ok joining ->
        enter ~ko:"연결" ~en:"Connect"
          (Models_store.ask_from (Some (Connect window)) (Connect joining))
    | Error No_address -> enter ~ko:"다음" ~en:"Next" (on_field Address)
    | Error No_label -> enter ~ko:"다음" ~en:"Next" (on_field Label)
  in
  [
    next;
    pair "Tab" ~ko:"다음 칸" ~en:"Next field"
      [ (Tab, turn 1); (Down, turn 1); (Back_tab, turn (-1)); (Up, turn (-1)) ];
    back connections own.from;
  ]

let connect settings : Models_connect.t -> Models_binding.t list = function
  | Reading _ -> [ close ~ko:"닫기" ~en:"Close" ]
  | Unread { aim; _ } ->
      [ enter ~ko:"다시 읽기" ~en:"Read again" (look aim); close ~ko:"닫기" ~en:"Close" ]
  | Open { connections; page = Choosing page } -> choosing settings connections page
  | Open { connections; page = Placing page } -> placing settings connections page
  | Open { connections; page = Own page } -> own connections page

(* {1 Removing a login} *)

let remove_login (kept : Models_connect.kept) ~behind ~is_sent =
  if is_sent then [ close ~ko:"닫기" ~en:"Close" ]
  else
    let remove : act =
     fun t ->
      ( Models_store.show (Remove_login { kept; behind; is_sent = true }) t
      , [ Models_request.Remove_login { service = kept.found.service; login = kept.id } ] )
    in
    [
      enter ~ko:"지우기" ~en:"Remove" remove;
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
  | None -> on ~key:Escape "Esc" ~ko:"그만두기" ~en:"Cancel" act
  | Some _ -> on ~key:Escape "Esc" ~ko:"다른 것 고르기" ~en:"Choose something else" act

let key (settings : Wire_models.t) (entry : Models_entry.t) ~behind ~text =
  let window = Models_panel.Get_in { entry; behind } in
  match String.trim text, entry.into with
  | "", _ -> tell (Say.make ~ko:"키를 붙여 넣으세요." ~en:"Paste the key.")
  | key, New fresh ->
      Models_store.ask_from (Some window)
        (Connect (Models_entry.joining fresh (Pasted_key key)))
  | key, Again account ->
      fun t ->
        ( Models_store.show (Get_in { entry = Models_entry.sent true entry; behind }) t
        , [ Models_request.Replace_key { account; key; revision = settings.revision } ] )

(* Somebody signed in with the client, in another terminal. *)
let signed_in (entry : Models_entry.t) ~behind : act =
  match entry.into with
  | New fresh ->
      Models_store.ask_from
        (Some (Get_in { entry; behind }))
        (Connect (Models_entry.joining fresh Own_login))
  | Again account -> Models_store.try_out Got_into (Account account)

(* What was written goes to the client, and an empty line is its Enter key. *)
let answer (entry : Models_entry.t) ~behind ~attempt ~login ~text =
  let input : Wire_runtime.setup_login_input =
    if String.equal text "" then Setup_login_key Login_key_enter else Setup_login_text text
  in
  fun t ->
    ( Models_store.show (Get_in { entry = Models_entry.without_text entry; behind }) t
    , [ Models_request.Write_to_login { attempt; login; input } ] )

let login (entry : Models_entry.t) ~behind : Models_entry.login -> Models_binding.t list =
  function
  | { failed = Some _; _ } ->
      [
        enter ~ko:"다시 시도" ~en:"Try again" (Models_store.sign_in entry.into ~behind);
        give_up behind;
      ]
  | { failed = None; id = None; _ } -> [ give_up ~asks_too:[ Hang_up ] behind ]
  | { failed = None; id = Some login; attempt; text; address; _ } ->
      let press key =
        asks (Write_to_login { attempt; login; input = Setup_login_key key })
      in
      let page =
        match address with
        | None -> []
        | Some page ->
            [
              on ~key:Tab "Tab" ~ko:"페이지 다시 열기" ~en:"Open the page again"
                (asks (Open_page page));
              on ~key:Back_tab "Shift+Tab" ~ko:"주소 복사" ~en:"Copy its address"
                (asks (Copy page));
            ]
      in
      (pair "↑↓ Enter" ~ko:"보내기" ~en:"Send"
         [
           (Enter, answer entry ~behind ~attempt ~login ~text);
           (Up, press Login_key_up);
           (Down, press Login_key_down);
         ]
      :: page)
      @ [ give_up ~asks_too:[ Stop_login { attempt; login }; Hang_up ] behind ]

let get_in settings (entry : Models_entry.t) ~behind =
  match entry.way with
  | Key { is_sent = true; _ } -> [ close ~ko:"닫기" ~en:"Close" ]
  | Key { text; page; is_sent = false } ->
      let page =
        Option.map
          (fun page ->
            on ~key:Tab "Tab" ~ko:"키 만드는 곳 열기" ~en:"Open where keys are made"
              (asks (Open_page page)))
          page
      in
      let ko, en =
        match entry.into with
        | New _ -> ("연결", "Connect")
        | Again _ -> ("키 바꾸기", "Replace the key")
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
