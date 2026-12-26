open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Models_connect

(* {1 What there is to connect} *)

type part = Here_already | Paid of billing

let part = function
  | Known (Here _) -> Here_already
  | Known (Listed { billing; _ }) -> Paid billing
  | Own_server _ -> Paid Local

let part_title = function
  | Here_already -> Say.make ~ko:"이 컴퓨터에서 찾았습니다" ~en:"Found on this computer"
  | Paid billing -> Models_words.billing billing

let label = function Here { label; _ } -> label | Listed { label; _ } -> label
let name = function Known known -> Say.literal (label known) | Own_server _ -> own_server

let signed_in ~ko ~en = function
  | None -> Say.make ~ko ~en
  | Some login ->
      Say.make ~ko:(Printf.sprintf "%s: %s" ko login) ~en:(Printf.sprintf "%s: %s" en login)

let how = function
  | Known (Here { source; login; _ }) -> (
      match source with
      | Own_login { variable = None } ->
          signed_in ~ko:"로그인됨" ~en:"Signed in" login
      | Own_login { variable = Some variable } ->
          Say.make
            ~ko:("로그인 대신 환경 변수 사용: " ^ variable)
            ~en:(Printf.sprintf "Uses %s instead of a login" variable)
      | Kept_login _ -> signed_in ~ko:"저장된 로그인 있음" ~en:"Saved login available" login
      | Environment variable ->
          Say.make ~ko:("환경 변수에 키 있음: " ^ variable) ~en:("Key set in " ^ variable)
      | Local_server -> Say.make ~ko:"로컬 모델 서버 실행 중" ~en:"Local model server running")
  | Known (Listed { installed = Some false; _ }) ->
      Say.make ~ko:"이 컴퓨터에 설치되지 않음" ~en:"Not installed on this machine"
  | Known (Listed { takes_another = false; _ }) ->
      Say.make ~ko:"이미 연결됨" ~en:"Already connected"
  | Known (Listed { way; _ }) -> (
      match way with
      | Login -> Say.make ~ko:"브라우저로 로그인" ~en:"Sign in with browser"
      | Terminal _ -> Say.make ~ko:"터미널에서 로그인" ~en:"Sign in from terminal"
      | Key -> Say.make ~ko:"API 키 입력" ~en:"Enter API key"
      | Open -> Say.make ~ko:"키 없이 연결" ~en:"Connect without key")
  | Own_server _ -> Say.make ~ko:"서버 주소 입력" ~en:"Enter server URL"

let may_be_connected = function
  | Known (Listed { takes_another; installed; _ }) -> takes_another && installed <> Some false
  | Known (Here _) | Own_server _ -> true

let connected = function
  | Known (Listed { connected; _ }) | Own_server { connected } -> connected
  | Known (Here _) -> 0

(* The server saves no file without an order, and there is no model to begin one. *)
let needs_an_order =
  Say.make
    ~ko:"설정 파일에 모델 순서가 없어 계정만 연결할 수 없습니다. 「새 순서」부터 만드세요."
    ~en:
      "The settings file has no model order, so an account alone cannot be connected. Create a \
       new order first."

let will_be_called (settings : Wire_models.t) suggested service =
  let callers = List.map (fun (order : order) -> order.name) (callers settings service) in
  match callers, settings.orders, suggested with
  | (_ :: _ as orders), _, _ ->
      Say.make
        ~ko:(Models_words.joined orders ^ " 순서가 이 계정도 호출하게 됩니다.")
        ~en:
          (Printf.sprintf "After this, %s will also use this account."
             (String.concat ", " (List.map (Printf.sprintf "“%s”") orders)))
  | [], [], Some model ->
      let model = Models_words.model (Models_edit.plain ~service model) in
      Say.make
        ~ko:
          (Printf.sprintf "첫 순서를 %s 모델로 만듭니다. 모든 Keeper가 이 순서를 사용합니다." model.ko)
        ~en:
          (Printf.sprintf "%s starts the first order, and every Keeper uses it." model.en)
  | [], [], None -> needs_an_order
  | [], _ :: _, _ ->
      Say.make ~ko:"새 계정을 호출하는 순서가 아직 없습니다. 연결한 뒤 순서에 추가하세요."
        ~en:"No order uses the new account yet. Add it to an order after connecting."

let same_login settings = function
  | Known (Here { same_login_as = _ :: _ as accounts; _ }) ->
      [ Models_about.shares_a_login (List.map (Models_words.account settings) accounts) ]
  | Known (Here { same_login_as = []; _ } | Listed _) | Own_server _ -> []

let service_of = function
  | Known (Here { service; _ }) -> Some service
  | Known (Listed { name; _ }) -> Some name
  | Own_server _ -> None

let suggested_by : next -> Wire_model_connections.suggestion option = function
  | Joins { suggested; _ } | Signs_in { suggested; _ }
  | Enters { into = New { suggested; _ }; _ } ->
      suggested
  | Enters { into = Again _; _ }
  | Page _ | Not_here _ | Only_one _ | Misdirected _ | Already_here ->
      None

let not_at_its_command settings
    ({ label; connected; misdirected_accounts; _ } : Wire_model_connections.service) =
  if connected > 1 then
    let accounts = List.map (Models_words.account settings) misdirected_accounts in
    Say.make
      ~ko:
        (Printf.sprintf
           "설정 파일에서 %s 계정의 command 경로에 %s 프로그램이 없습니다. command를 수정하세요."
           (Models_words.joined accounts) label)
      ~en:
        (Printf.sprintf
           "%s was not found at the command path for %s in the settings file. Update command."
           label
           (String.concat ", " (List.map (Printf.sprintf "“%s”") accounts)))
  else
    Say.make
      ~ko:
        (Printf.sprintf
           "설정 파일의 command 경로에 %s 프로그램이 없습니다. command를 수정하세요." label)
      ~en:
        (Printf.sprintf
           "%s was not found at the command path in the settings file. Update command." label)

(* A client that is nowhere has to be installed first. *)
let misdirected settings = function
  | Known (Listed ({ installed = Some true; misdirected_accounts = _ :: _; _ } as service))
    ->
      [ not_at_its_command settings service ]
  | Known (Listed _ | Here _) | Own_server _ -> []

let about (settings : Wire_models.t) item (next : next) =
  let called () =
    Option.to_list
      (Option.map (will_be_called settings (suggested_by next)) (service_of item))
    @ same_login settings item
  in
  misdirected settings item
  @
  match next with
  | Joins _ -> called ()
  | Enters { way = Command _; _ } ->
      Say.make ~ko:"터미널에서 로그인 명령을 한 번 실행해야 합니다."
        ~en:"You run its login command once in a terminal."
      :: called ()
  | Enters { way = Key _ | Login _; _ } | Signs_in _ -> called ()
  | Page (Placing _ | Choosing _) ->
      Say.make ~ko:"새 계정을 호출하는 순서가 아직 없습니다. 어느 순서에 추가할지 먼저 선택합니다."
        ~en:"No order uses the new account yet, so choose an order first."
      :: same_login settings item
  | Page (Own _) ->
      Say.make ~ko:"직접 실행한 모델 서버를 주소로 연결합니다. OpenAI 호환 API를 지원해야 합니다."
        ~en:
          "Connect a self-hosted model server by URL. It must support an OpenAI-compatible API."
      :: (if settings.orders = [] then [ needs_an_order ] else [])
  | Not_here { label; page = _ } ->
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "이 컴퓨터에 %s 프로그램이 없습니다. 설치한 뒤 Tab을 눌러 다시 찾으세요." label)
          ~en:
            (Printf.sprintf
               "%s is not installed on this machine. Install it, then press Tab to check again."
               label);
      ]
  (* That is all there is to say: nobody can sign in to it either. *)
  | Misdirected _ -> []
  | Only_one _ ->
      [
        Say.make ~ko:"로그인은 하나만 유지할 수 있습니다. 변경하려면 해당 계정에서 다시 로그인하세요."
          ~en:"Only one login is kept at a time. To switch it, sign in again on that account.";
      ]
  | Already_here ->
      [ Say.make ~ko:"이 서버는 이미 연결되어 있습니다." ~en:"This server is already connected." ]

(* {1 Where it is called from} *)

let place_title ({ known; _ } : placing) =
  let label = label known in
  Say.make
    ~ko:(Printf.sprintf "%s 계정을 어느 순서에 추가하시겠습니까?" label)
    ~en:(Printf.sprintf "Which order should use %s?" label)

let no_order = Say.make ~ko:"나중에 추가" ~en:"None yet"

let place_about settings ({ model; _ } as placing : placing) =
  let is_empty name =
    List.exists
      (fun (order : order) -> String.equal order.name name && order.steps = [])
      settings.orders
  in
  let says = function
    | No_order ->
        Say.make ~ko:"연결만 합니다. 순서에 추가하기 전에는 호출되지 않습니다."
          ~en:"Connects the account only. It will not be called until added to an order."
    | Order name when is_empty name ->
        Say.make
          ~ko:(Printf.sprintf "%s 모델이 「%s」 순서의 첫 모델이 됩니다." model.model name)
          ~en:(Printf.sprintf "%s becomes the first model of “%s”." model.model name)
    | Order name ->
        Say.make
          ~ko:
            (Printf.sprintf
               "「%s」 순서의 맨 끝에 %s 모델을 추가합니다. 앞 모델이 모두 실패할 때 호출합니다."
               name model.model)
          ~en:
            (Printf.sprintf
               "Adds %s at the end of “%s”. Called when earlier models fail."
               model.model name)
  in
  Option.map says (place settings placing)

let place_narrows settings connections placing =
  match place settings placing with
  | None | Some No_order -> []
  | Some (Order order) ->
      Models_beyond.narrows_by_adding settings ~order ~size:(size_of connections placing)

(* {1 A server of one's own} *)

let field = function
  | Address -> Say.make ~ko:"주소" ~en:"Address"
  | Label -> Say.make ~ko:"이름" ~en:"Name"
  | Key -> Say.make ~ko:"키" ~en:"Key"

let field_hint own = function
  | Address -> Say.literal "http://127.0.0.1:8000/v1"
  | Label -> (
      match address_of own with
      | At host -> Say.make ~ko:("비워 두면 " ^ host) ~en:("If empty: " ^ host)
      | Not_written | Not_read | Holds_a_password ->
          Say.make ~ko:"화면에 표시할 이름" ~en:"Display name")
  | Key -> Say.make ~ko:"필요 없으면 비워 두세요" ~en:"Leave empty if not required"

let about_address own : Models_sentence.t option =
  match address_of own with
  | Not_written | At _ -> None
  | Not_read ->
      Some
        (Models_sentence.calm ~ko:"http:// 또는 https://로 시작하는 주소를 입력하세요."
           ~en:"Enter an address starting with http:// or https://.")
  | Holds_a_password ->
      Some
        (Models_sentence.urgent ~ko:"주소에 비밀번호를 포함하지 마세요. 키 입력란에 입력하세요."
           ~en:"Do not include a password in the address; enter it in the key field.")

(* {1 While it is being connected} *)

let joining_title label =
  Say.make ~ko:(label ^ " 계정 연결") ~en:(Printf.sprintf "Connect %s" label)

(* {1 Disconnecting an account} *)

let disconnect_title settings ~account =
  let account = Models_words.account_of settings account in
  Say.make ~ko:(account.ko ^ " 계정의 연결을 끊으시겠습니까?")
    ~en:(Printf.sprintf "Disconnect %s?" account.en)

(* Every list with a step that calls the account, each once. Of those that lose a step
   with it the steps are listed. *)
let called_from settings account ~without =
  let told = List.map fst (Models_disconnected.by_list settings without) in
  let calls (step : step) =
    List.exists (fun (call : call) -> String.equal call.account account) step.calls
  in
  List.fold_left
    (fun owners (owner, _, step) ->
      if calls step && not (List.mem owner (told @ owners)) then owners @ [ owner ]
      else owners)
    [] (Models_edit.every_step settings)

let for_good settings account =
  let credential =
    Option.map
      (fun (service, account) -> Models_standing.credential service account)
      (Models_words.account_named settings account)
  in
  match credential with
  | Some New_login ->
      Models_sentence.calm
        ~ko:
          "되돌릴 수 없습니다. 로그인 정보는 이 컴퓨터에 남아 「모델 계정 연결」에서 다시 선택할 수 있습니다."
        ~en:
          "This cannot be undone. The saved login remains on this machine and can be reconnected \
           under “Connect a model account”."
  (* The settings do not say which of the two its key is. *)
  | Some New_key ->
      Models_sentence.calm
        ~ko:
          "되돌릴 수 없습니다. 다시 사용하려면 새로 연결하세요. 키 파일은 남고, 설정 파일에 직접 적은 키는 지워집니다."
        ~en:
          "This cannot be undone. To use it again, reconnect it. A key file stays, and a key \
           written in the settings file is deleted."
  | Some Its_environment | None ->
      Models_sentence.calm ~ko:"되돌릴 수 없습니다. 다시 사용하려면 새로 연결하세요."
        ~en:"This cannot be undone. To use it again, reconnect it."

let left_empty steps =
  let is_of_a_job : Wire_models_write.lone_step -> bool = function
    | In_a_job _ -> true
    | In_an_order _ | In_a_seat _ -> false
  in
  let is_of_a_seat : Wire_models_write.lone_step -> bool = function
    | In_a_seat _ -> true
    | In_an_order _ | In_a_job _ -> false
  in
  List.concat
    [
      (if List.exists is_of_a_job steps then
         [
           Models_sentence.calm ~ko:"모델이 모두 빠진 작업은 기본 순서를 따릅니다."
             ~en:"Jobs with no remaining model follow the default order.";
         ]
       else []);
      (if List.exists is_of_a_seat steps then
         [
           Models_sentence.calm ~ko:"비게 된 이미지 작업은 MASC가 자동으로 모델을 선택합니다."
             ~en:"MASC selects a model automatically for an empty image slot.";
         ]
       else []);
    ]

(* As many as a line or two hold. *)
let most_names = 6

(* That it is for good comes first, so there is always room for it. *)
let disconnect_about settings ~account : Models_panel.cost -> Models_sentence.t list =
  function
  | Steps { steps; _ } ->
      let callers = List.map Models_words.owner (called_from settings account ~without:steps) in
      let named = Models_words.places ~most:most_names callers in
      let used =
        match steps, callers with
        | [], [] -> [ Models_sentence.calm ~ko:"사용하는 곳이 없습니다." ~en:"Not used anywhere." ]
        | [], _ :: _ ->
            [
              Models_sentence.calm
                ~ko:(Printf.sprintf "사용처: %s." named.ko)
                ~en:(Printf.sprintf "Used by: %s." named.en);
            ]
        | _ :: _, _ ->
            let count = List.length steps in
            Models_sentence.urgent
              ~ko:(Printf.sprintf "이 계정으로만 호출하는 모델도 아래 %d곳에서 함께 빠집니다." count)
              ~en:
                (Printf.sprintf
                   "Models that only this account answers are removed too, from %d %s below." count
                   (if count = 1 then "place" else "places"))
            ::
            (if callers = [] then []
             else
               [
                 Models_sentence.calm
                   ~ko:(Printf.sprintf "그 밖의 사용처: %s." named.ko)
                   ~en:(Printf.sprintf "Also used by: %s." named.en);
               ])
      in
      for_good settings account :: used
  | Whole_orders orders ->
      let names = Models_words.joined orders in
      [
        Models_sentence.urgent
          ~ko:
            (Printf.sprintf
               "%s 순서에 호출할 모델이 하나도 남지 않습니다. 다른 모델을 먼저 추가하세요." names)
          ~en:
            (Printf.sprintf
               "This would leave %s without any callable model. Add another model first."
               (String.concat ", " (List.map (Printf.sprintf "“%s”") orders)));
      ]

(* {1 Removing a login} *)

let remove_title ({ found; id = _ } : kept) =
  match found.login with
  | None ->
      Say.make
        ~ko:(found.label ^ "에 저장된 로그인을 삭제하시겠습니까?")
        ~en:(Printf.sprintf "Delete the saved login for %s?" found.label)
  | Some login ->
      Say.make
        ~ko:(Printf.sprintf "%s에 저장된 %s 로그인을 삭제하시겠습니까?" found.label login)
        ~en:(Printf.sprintf "Delete the saved %s login for %s?" login found.label)

let remove_about ({ found; id = _ } : kept) ~is_sent =
  if is_sent then [ Models_sentence.calm ~ko:"삭제하는 중입니다." ~en:"Deleting." ]
  else
    let removed =
      Models_sentence.calm
        ~ko:"이 컴퓨터에 저장된 로그인 정보를 삭제합니다. 다시 사용하려면 새로 로그인해야 합니다."
        ~en:"Deletes the saved login from this machine. You will need to sign in again to use it."
    in
    let stays =
      Models_sentence.calm
        ~ko:"폴더만 삭제합니다. Claude Code가 키체인에 저장한 토큰은 그대로 남습니다."
        ~en:"Only its folder is deleted. The token Claude Code stored in the keychain remains."
    in
    if Wire_model_kept_login.leaves_token ~service:found.service then [ removed; stays ]
    else [ removed ]
