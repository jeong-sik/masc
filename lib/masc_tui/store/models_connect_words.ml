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
          signed_in ~ko:"로그인돼 있습니다" ~en:"Signed in" login
      | Own_login { variable = Some variable } ->
          Say.make
            ~ko:("로그인 대신 환경 변수를 씁니다: " ^ variable)
            ~en:(Printf.sprintf "Uses %s instead of a login" variable)
      | Kept_login _ -> signed_in ~ko:"전에 로그인해 두었습니다" ~en:"Signed in before" login
      | Environment variable ->
          Say.make ~ko:("환경 변수에 키가 있습니다: " ^ variable) ~en:("Its key is in " ^ variable)
      | Local_server -> Say.make ~ko:"모델 서버가 켜져 있습니다" ~en:"Its server is running")
  | Known (Listed { installed = Some false; _ }) ->
      Say.make ~ko:"이 컴퓨터에 없습니다" ~en:"Not on this computer"
  | Known (Listed { takes_another = false; _ }) ->
      Say.make ~ko:"이미 연결했습니다" ~en:"Connected already"
  | Known (Listed { way; _ }) -> (
      match way with
      | Login -> Say.make ~ko:"브라우저로 로그인" ~en:"Sign in with your browser"
      | Terminal _ -> Say.make ~ko:"터미널에서 로그인" ~en:"Sign in from a terminal"
      | Key -> Say.make ~ko:"키 붙여 넣기" ~en:"Paste its key"
      | Open -> Say.make ~ko:"키 없이 연결" ~en:"Asks for no key")
  | Own_server _ -> Say.make ~ko:"주소 적기" ~en:"Type its address"

let may_be_connected = function
  | Known (Listed { takes_another; installed; _ }) -> takes_another && installed <> Some false
  | Known (Here _) | Own_server _ -> true

let connected = function
  | Known (Listed { connected; _ }) | Own_server { connected } -> connected
  | Known (Here _) -> 0

(* The server saves no file without an order, and there is no model to begin one. *)
let needs_an_order =
  Say.make
    ~ko:"설정 파일에 순서가 없어서 계정만 연결할 수는 없습니다. 「새 순서」부터 만드세요."
    ~en:
      "The settings file has no order, so an account alone cannot be connected. Make a new \
       order first."

let will_be_called (settings : Wire_models.t) suggested service =
  let callers = List.map (fun (order : order) -> order.name) (callers settings service) in
  match callers, settings.orders, suggested with
  | (_ :: _ as orders), _, _ ->
      Say.make
        ~ko:(Models_words.joined orders ^ " 순서가 이 계정도 부르게 됩니다.")
        ~en:
          (Printf.sprintf "After this, %s will call it too."
             (String.concat ", " (List.map (Printf.sprintf "“%s”") orders)))
  | [], [], Some model ->
      let model = Models_words.model (Models_edit.plain ~service model) in
      Say.make
        ~ko:
          (Printf.sprintf "첫 순서를 %s 모델로 만듭니다. 모든 Keeper가 이 순서를 씁니다." model.ko)
        ~en:
          (Printf.sprintf "%s starts the first order, and every Keeper goes by it." model.en)
  | [], [], None -> needs_an_order
  | [], _ :: _, _ ->
      Say.make ~ko:"새 계정을 부르는 순서는 아직 없습니다. 연결한 뒤 순서에 넣으세요."
        ~en:"No order would call the new account yet. Put it in one after this."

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
           "설정 파일에서 %s 계정의 command가 가리키는 자리에 %s가 없습니다. command를 고치세요."
           (Models_words.joined accounts) label)
      ~en:
        (Printf.sprintf
           "%s is not where command of %s in the settings file points. Correct command." label
           (String.concat ", " (List.map (Printf.sprintf "“%s”") accounts)))
  else
    Say.make
      ~ko:
        (Printf.sprintf
           "설정 파일의 command가 가리키는 자리에 %s가 없습니다. command를 고치세요." label)
      ~en:
        (Printf.sprintf
           "%s is not where command in the settings file points. Correct command." label)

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
      Say.make ~ko:"새 계정을 부르는 순서는 아직 없습니다. 어느 순서에 넣을지 먼저 묻습니다."
        ~en:"No order would call the new account yet, so you choose one first."
      :: same_login settings item
  | Page (Own _) ->
      Say.make ~ko:"직접 띄운 모델 서버를 주소로 연결합니다. OpenAI API처럼 답하는 서버여야 합니다."
        ~en:
          "A model server you run, connected by its address. It has to answer like the OpenAI \
           API."
      :: (if settings.orders = [] then [ needs_an_order ] else [])
  | Not_here { label; page = _ } ->
      [
        Say.make
          ~ko:
            (Printf.sprintf
               "이 컴퓨터에 %s 프로그램이 없습니다. 설치한 뒤 Tab을 눌러 다시 찾으세요." label)
          ~en:
            (Printf.sprintf "%s is not on this computer. Install it, then press Tab to look again."
               label);
      ]
  (* That is all there is to say: nobody can sign in to it either. *)
  | Misdirected _ -> []
  | Only_one _ ->
      [
        Say.make ~ko:"로그인은 하나만 둘 수 있습니다. 바꾸려면 그 계정에서 다시 로그인하세요."
          ~en:"It keeps only one login. To change it, sign in again on its account.";
      ]
  | Already_here ->
      [ Say.make ~ko:"이 서버는 이미 연결했습니다." ~en:"This server is connected already." ]

(* {1 Where it is called from} *)

let place_title ({ known; _ } : placing) =
  let label = label known in
  Say.make
    ~ko:(Printf.sprintf "%s 계정을 어느 순서에 넣을까요?" label)
    ~en:(Printf.sprintf "Which order should call %s?" label)

let no_order = Say.make ~ko:"아직 넣지 않기" ~en:"None yet"

let place_about settings ({ model; _ } as placing : placing) =
  let is_empty name =
    List.exists
      (fun (order : order) -> String.equal order.name name && order.steps = [])
      settings.orders
  in
  let says = function
    | No_order ->
        Say.make ~ko:"연결만 합니다. 순서에 넣기 전에는 아무도 부르지 않습니다."
          ~en:"It is only connected. Nothing calls it until it is in an order."
    | Order name when is_empty name ->
        Say.make
          ~ko:(Printf.sprintf "%s 모델이 「%s」 순서의 첫 모델이 됩니다." model.model name)
          ~en:(Printf.sprintf "%s becomes the first model of “%s”." model.model name)
    | Order name ->
        Say.make
          ~ko:
            (Printf.sprintf
               "「%s」 순서의 맨 끝에 %s 모델을 넣습니다. 앞의 모델이 모두 안 될 때 부릅니다."
               name model.model)
          ~en:
            (Printf.sprintf
               "Adds %s at the end of “%s”. It is called when the ones before it fail."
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
      | At host -> Say.make ~ko:("비우면 " ^ host) ~en:("Left empty: " ^ host)
      | Not_written | Not_read | Holds_a_password ->
          Say.make ~ko:"이 화면에서 부를 이름" ~en:"What to call it here")
  | Key -> Say.make ~ko:"없으면 비워 두세요" ~en:"Leave it empty if it asks for none"

let about_address own : Models_sentence.t option =
  match address_of own with
  | Not_written | At _ -> None
  | Not_read ->
      Some
        (Models_sentence.calm ~ko:"http:// 나 https:// 로 시작하는 주소를 적으세요."
           ~en:"Write an address that starts with http:// or https://.")
  | Holds_a_password ->
      Some
        (Models_sentence.urgent ~ko:"주소에 비밀번호를 적지 마세요. 키 칸에 적으세요."
           ~en:"Leave the password out of the address, and write it as the key.")

(* {1 While it is being connected} *)

let joining_title label =
  Say.make ~ko:(label ^ " 계정 연결") ~en:(Printf.sprintf "Connect %s" label)

(* {1 Disconnecting an account} *)

let disconnect_title settings ~account =
  let account = Models_words.account_of settings account in
  Say.make ~ko:(account.ko ^ " 계정의 연결을 끊을까요?")
    ~en:(Printf.sprintf "Disconnect %s?" account.en)

(* Every list with a step that calls the account, each once. *)
let called_from settings account =
  let calls (step : step) =
    List.exists (fun (call : call) -> String.equal call.account account) step.calls
  in
  List.fold_left
    (fun owners (owner, _, step) ->
      if calls step && not (List.mem owner owners) then owners @ [ owner ] else owners)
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
          "되돌릴 수 없습니다. 로그인은 이 컴퓨터에 남아서 「모델 계정 연결」에서 다시 고를 수 있습니다."
        ~en:
          "This cannot be undone. The login stays on this computer, so you can connect it \
           again under “Connect a model account”."
  | Some (New_key | Its_environment) | None ->
      Models_sentence.calm ~ko:"되돌릴 수 없습니다. 다시 쓰려면 새로 연결하세요."
        ~en:"This cannot be undone. To use it again, connect it again."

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
           Models_sentence.calm ~ko:"칸이 다 없어진 작업은 기본 순서를 따릅니다."
             ~en:"A job without steps goes by the default order.";
         ]
       else []);
      (if List.exists is_of_a_seat steps then
         [
           Models_sentence.calm ~ko:"비게 된 그림 자리는 MASC가 고릅니다."
             ~en:"MASC picks a model for an empty image seat.";
         ]
       else []);
    ]

(* As many as a line or two hold. *)
let most_names = 6

(* That it is for good comes first, so there is always room for it. *)
let disconnect_about settings ~account : Models_panel.cost -> Models_sentence.t list =
  function
  | Not_asked ->
      let called =
        match List.map Models_words.owner (called_from settings account) with
        | [] -> Models_sentence.calm ~ko:"부르는 곳이 없습니다." ~en:"Nothing calls it."
        | _ :: _ as callers ->
            let callers = Models_words.places ~most:most_names callers in
            Models_sentence.calm
              ~ko:(Printf.sprintf "부르는 곳: %s." callers.ko)
              ~en:(Printf.sprintf "Called by %s." callers.en)
      in
      [ for_good settings account; called ]
  | Steps { steps; cursor = _ } ->
      let count = List.length steps in
      [
        for_good settings account;
        Models_sentence.urgent
          ~ko:(Printf.sprintf "이 계정만 부르는 칸도 지웁니다. 모두 %d개입니다." count)
          ~en:
            (Printf.sprintf "The steps only it answers go with it: %d in all." count);
      ]
  | Whole_orders orders ->
      let names = Models_words.joined orders in
      [
        Models_sentence.urgent
          ~ko:
            (Printf.sprintf
               "%s 순서에 부를 모델이 하나도 안 남습니다. 다른 모델을 먼저 넣으세요." names)
          ~en:
            (Printf.sprintf
               "This would leave %s without a model that can be called. Add another one first."
               (String.concat ", " (List.map (Printf.sprintf "“%s”") orders)));
      ]

(* {1 Removing a login} *)

let remove_title ({ found; id = _ } : kept) =
  match found.login with
  | None ->
      Say.make
        ~ko:(found.label ^ "에 남은 로그인을 지울까요?")
        ~en:(Printf.sprintf "Remove the login %s left here?" found.label)
  | Some login ->
      Say.make
        ~ko:(Printf.sprintf "%s에 남은 %s 로그인을 지울까요?" found.label login)
        ~en:(Printf.sprintf "Remove the %s login of %s?" found.label login)

let remove_about ({ found; id = _ } : kept) ~is_sent =
  if is_sent then [ Models_sentence.calm ~ko:"지우는 중입니다." ~en:"Removing it." ]
  else
    let removed =
      Models_sentence.calm
        ~ko:"이 컴퓨터에 남은 로그인을 지웁니다. 다시 쓰려면 새로 로그인해야 합니다."
        ~en:"It is removed from this computer. To use it again you have to sign in anew."
    in
    let stays =
      Models_sentence.calm
        ~ko:"폴더만 지웁니다. Claude Code가 키체인에 넣은 토큰은 남습니다."
        ~en:"Only its folder is removed. The token Claude Code put in the keychain stays."
    in
    if Wire_model_kept_login.leaves_token ~service:found.service then [ removed; stays ]
    else [ removed ]
