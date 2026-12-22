open Masc_tui_core
open Masc_tui_protocol

type step = Models_store.t -> Models_store.t * Models_request.t list

let show panel t = (Models_store.show panel t, [])

(* Whether an account answers now that somebody got into it again. What is shown
   of it is of before that, so it is read again too. *)
let try_again account t =
  let t, requests = Models_store.try_out Got_into (Account account) t in
  (t, Models_request.Settings Read :: requests)

let connections result : step =
 fun t ->
  match t.panel, result, Observed.to_option t.settings with
  | Some (Connect (Reading aim)), Error why, _ -> show (Connect (Unread { aim; why })) t
  | Some (Connect (Reading New_account)), Ok connections, _ ->
      show (Connect (Models_connect.read connections)) t
  | Some (Connect (Reading (Into account))), Ok connections, Some settings -> (
      match Models_connect.again settings connections account with
      | Through entry -> show (Get_in { entry; behind = None }) t
      | By_login -> Models_store.sign_in (Again account) ~behind:None t)
  | Some (Connect (Reading (Into _))), Ok _, None
  | ( ( Some
          ( Connect (Unread _ | Open _)
          | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Get_in _ | Check _
          | Disconnect _ | Remove_login _ )
      | None )
    , (Ok _ | Error _)
    , _ ) ->
      (t, [])

(* {1 A login} *)

(* The window of this login, while it is open and the login has not ended. *)
let window ~attempt (t : Models_store.t) =
  match t.panel with
  | Some (Get_in { entry = { way = Login ({ failed = None; _ } as login); into }; behind })
    when Int.equal login.attempt attempt ->
      Some (into, login, behind)
  | Some
      ( Get_in { entry = { way = Login _ | Key _ | Command _; _ }; _ }
      | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Check _
      | Disconnect _ | Remove_login _ )
  | None ->
      None

let put (into, login, behind) =
  show (Get_in { entry = { Models_entry.way = Login login; into }; behind })

let signed_in into behind id : step =
  match into with
  | Models_entry.New fresh ->
      (* The login is over, so what is opened again is the list before it. *)
      let from = Option.map (fun connect -> Models_panel.Connect connect) behind in
      Models_store.ask_from from
        (Connect (Models_entry.joining fresh (Finished_login id)))
  | Again account -> try_again account

let nobody_in why login =
  let nobody = Say.make ~ko:"로그인하지 못했습니다." ~en:"Could not sign in." in
  Models_entry.failed (Say.concat ~sep:" " [ nobody; why ]) login

let login_told ~attempt told : step =
 fun t ->
  match window ~attempt t with
  | None -> (t, [])
  | Some (into, login, behind) -> (
      let now login = put (into, login, behind) t in
      match (told : Wire_model_login.told) with
      | Begun { login = id } -> now (Models_entry.named id login)
      | Wrote { is_screen; text } -> now (Models_entry.wrote ~is_screen text login)
      | Page { address; code } -> (
          let after = Models_entry.page ~address ~code login in
          let t, _ = now after in
          match login.address, after.address with
          | None, Some page -> (t, [ Models_request.Open_page page ])
          | None, None | Some _, (Some _ | None) -> (t, []))
      | Input_taken -> (t, [])
      | Signed_in { login = id } -> signed_in into behind id t
      | Not_signed_in why -> now (nobody_in (Say.literal why) login))

let hung_up =
  Say.make ~ko:"서버와 연결이 끊겼습니다." ~en:"The connection to the server was cut."

let login_ended ~attempt result : step =
 fun t ->
  match window ~attempt t with
  | None -> (t, [])
  | Some (into, login, behind) ->
      let why = match result with Ok () -> hung_up | Error why -> why in
      put (into, nobody_in why login, behind) t

let login_took ~attempt result : step =
 fun t ->
  match window ~attempt t, result with
  | None, (Ok () | Error _) | Some _, Ok () -> (t, [])
  | Some _, Error why ->
      let not_sent = Say.make ~ko:"보내지 못했습니다." ~en:"That was not sent." in
      (Models_store.tell (Say.concat ~sep:" " [ not_sent; why ]) t, [])

let login_removed result : step =
 fun t ->
  let says =
    match result with
    | Ok () ->
        Say.make ~ko:"이 컴퓨터에 남은 로그인을 지웠습니다."
          ~en:"The login is removed from this computer."
    | Error why -> why
  in
  let t = Models_store.tell says t in
  match t.panel with
  | Some (Remove_login { is_sent = true; _ }) ->
      (Models_store.show (Connect (Reading New_account)) t, [ Models_request.Connections ])
  | Some
      ( Remove_login { is_sent = false; _ }
      | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Get_in _ | Check _
      | Disconnect _ )
  | None ->
      (t, [])

(* {1 A key and an answer} *)

(* The window whose key for this account is on its way. *)
let waits ~account (t : Models_store.t) =
  match t.panel with
  | Some
      (Get_in
        { entry = { into = Again name; way = Key { is_sent = true; _ } } as entry; behind })
    when String.equal name account ->
      Some (entry, behind)
  | Some
      ( Get_in { entry = { into = Again _ | New _; way = Key _ | Command _ | Login _ }; _ }
      | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Check _
      | Disconnect _ | Remove_login _ )
  | None ->
      None

let key_replaced ~account result : step =
 fun t ->
  match waits ~account t, result with
  | Some _, Ok () -> try_again account t
  | Some (entry, behind), Error why ->
      let entry = Models_entry.sent false entry in
      show (Get_in { entry; behind }) (Models_store.tell why t)
  (* The key is another one, and so is the revision a change is made on. *)
  | None, Ok () -> (t, [ Models_request.Settings Read ])
  | None, Error _ -> (t, [])

let check ~attempt change : step =
 fun t ->
  match t.panel with
  | Some (Check check) when Int.equal check.attempt attempt -> show (Check (change check)) t
  | Some
      ( Check _ | Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Get_in _
      | Disconnect _ | Remove_login _ )
  | None ->
      (t, [])

let check_told ~attempt event = check ~attempt (Models_check.heard event)
let check_ended ~attempt result = check ~attempt (Models_check.ended result)

(* {1 The models of a server} *)

(* The list of models has no field for a key. *)
let not_listed settings refusal =
  match Models_refusal.remedy refusal with
  | Some Give_key ->
      Say.make ~ko:"서버가 이 계정의 키를 받아 주지 않습니다. 계정 줄에서 l을 눌러 키를 바꾸세요."
        ~en:
          "The server does not accept the key of this account. Press l on the account to \
           replace it."
  | Some (Say_window | Drop_step _ | Fill_order _) | None ->
      Models_refusal.refusal settings refusal

let listed ~account (result : (Wire_model_listing.answer, Say.t) result) : step =
 fun t ->
  match t.panel, Observed.to_option t.settings with
  | Some (Model choice), Some settings ->
      let result =
        match result with
        | Ok (Models models) -> Ok models
        | Ok (Declined refusals) ->
            Error (Say.concat ~sep:" " (List.map (not_listed settings) refusals))
        | Error why -> Error why
      in
      show (Model (Models_choice.heard settings ~account result choice)) t
  | Some (Model _), None
  | ( ( Some
          ( Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Get_in _ | Check _
          | Disconnect _ | Remove_login _ )
      | None )
    , (Some _ | None) ) ->
      (t, [])

(* {1 The connection} *)

let lost ~reason t =
  let t = Models_store.lost ~reason t in
  let after (t, (_ : Models_request.t list)) = t in
  match t.panel with
  | Some (Connect (Reading _)) -> after (connections (Error reason) t)
  | Some (Get_in { entry = { way = Login { attempt; _ }; _ }; _ }) ->
      after (login_ended ~attempt (Error reason) t)
  | Some (Get_in { entry = { way = Key { is_sent = true; _ }; into = Again account }; _ }) ->
      after (key_replaced ~account (Error reason) t)
  | Some (Check { attempt; progress = Asking; _ }) ->
      after (check_ended ~attempt (Error reason) t)
  | Some (Model choice) ->
      Models_store.show (Model (Models_choice.lost ~reason choice)) t
  (* Whether the login is gone is not known until the list is read again. *)
  | Some (Remove_login { is_sent = true; _ }) ->
      Models_store.show (Connect (Unread { aim = New_account; why = reason })) t
  | Some
      ( Connect (Unread _ | Open _)
      | Get_in { entry = { way = Key _ | Command _; into = Again _ | New _ }; _ }
      | Check { progress = Over | Broken _; _ }
      | Remove_login { is_sent = false; _ }
      | Keepers _ | Orders _ | Menu _ | Value _ | Disconnect _ )
  | None ->
      t
