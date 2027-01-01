open Masc_tui_core
open Masc_tui_protocol

type step = Models_store.t -> Models_store.t * Models_request.t list

let change panel t = (Models_store.change panel t, [])

(* Whether an account answers now that somebody got into it again. What is shown
   of it is of before that, so it is read again too. *)
let try_again account t =
  let t, requests = Models_store.try_out Got_into (Account account) t in
  (t, Models_request.Settings Read :: requests)

let connections result : step =
 fun t ->
  match t.panel, result, Observed.to_option t.settings with
  | Some (Connect (Reading _)), Error why, _ -> change (Connect (Unread why)) t
  | Some (Connect (Reading service)), Ok connections, _ ->
      change (Connect (Models_connect.read ?service connections)) t
  | ( Some (Get_in { entry = { into = Again account; way = Key _ } as entry; behind })
    , Ok connections
    , Some settings ) ->
      let page = Models_connect.key_page settings connections account in
      change (Get_in { entry = Models_entry.with_page page entry; behind }) t
  (* Asked for again after a login whose end is not known, which can be on it now. *)
  | ( Some
        (Get_in
          {
            entry = { into = New _; way = Login { failed = Some _; _ } } as entry;
            behind = Some _;
          })
    , Ok connections
    , _ ) ->
      change (Get_in { entry; behind = Some (Models_connect.read connections) }) t
  | ( ( Some
          ( Connect (Unread _ | Open _)
          | Get_in
              { entry = { into = New _ | Again _; way = Key _ | Command _ | Login _ }; _ }
          | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Joining _ | Check _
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
      | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Joining _ | Check _
      | Disconnect _ | Remove_login _ )
  | None ->
      None

let put (into, login, behind) =
  change (Get_in { entry = { Models_entry.way = Login login; into }; behind })

(* What is opened again when it cannot be connected is the list as it is by then,
   with this login on it. *)
let signed_in into login id : step =
  match into with
  | Models_entry.New fresh ->
      Models_store.ask_from
        (Some (Connect (Reading None)))
        (Connect (Models_entry.joining fresh (Finished_login id)))
  | Again account ->
      fun t ->
        (* The check also carries the same revision to the server. *)
        if Models_entry.still_selected (Observed.to_option t.settings) login then try_again account t
        else
          let changed =
            Say.make ~ko:"로그인 중 계정 설정이 바뀌어 모델을 호출하지 않았습니다."
              ~en:"Account settings changed during sign-in. No model was called."
          in
          (Models_store.tell changed (Models_store.close t), [ Models_request.Settings Read ])

let nobody_in why login =
  let nobody = Say.make ~ko:"로그인하지 못했습니다." ~en:"Could not sign in." in
  Models_entry.failed (Say.concat ~sep:" " [ nobody; why ]) login

let for_login id (login : Models_entry.login) =
  Option.exists (fun (started : Wire_setup_login.setup_login_receipt) ->
    String.equal started.login_id id) login.started

let login_told ~attempt told : step =
 fun t ->
  match window ~attempt t, (told : Wire_model_login.told) with
  (* It was given up before the server said its name. *)
  | None, Begun receipt -> (t, [ Models_request.Stop_login { attempt; login = receipt.login_id } ])
  | None, (Wrote _ | Page _ | Input_taken | Signed_in _ | Not_signed_in _) -> (t, [])
  | Some (into, login, behind), told -> (
      let now login = put (into, login, behind) t in
      match told with
      | Begun started ->
          (match login.started with
           | None -> now (Models_entry.named started login)
           | Some _ -> (t, []))
      | Wrote { is_screen; text } -> now (Models_entry.wrote ~is_screen text login)
      | Page { address; code } -> now (Models_entry.page ~address ~code login)
      | Input_taken -> now { login with delivery = Ready_for_input }
      | Signed_in { login = id } ->
          if for_login id login then signed_in into login id t
          else t, []
      | Not_signed_in why -> now (nobody_in (Say.literal why) login))

let hung_up =
  Say.make ~ko:"서버와 연결이 끊겼습니다." ~en:"The connection to the server was cut."

(* Somebody can have signed in although word of it never came. A login that never
   began can have been refused because the settings are other ones by now. *)
let login_ended ~attempt result : step =
 fun t ->
  match window ~attempt t with
  | None -> (t, [])
  | Some (_, { started = Some started; _ }, _) ->
      (t, [ Models_request.Look_up_login { attempt; started } ])
  | Some (into, ({ started = None; _ } as login), behind) ->
      let why = match result with Ok () -> hung_up | Error why -> why in
      let t, _ = put (into, nobody_in why login, behind) t in
      (t, [ Models_request.Settings Read ])

let may_be_in =
  Say.make ~ko:"서버와 연결이 끊겼습니다. 로그인이 됐을 수도 있습니다."
    ~en:"The connection was cut. The login may have gone through."

(* Only the word of it was cut off. Left alone it would keep the next one out. *)
let being_stopped =
  Say.make ~ko:"연결이 끊겨 취소를 요청합니다. 종료 여부는 확인되지 않았습니다."
    ~en:"The connection was cut. Requesting cancellation. The login may still finish."

let login_known ~attempt ~login:id (state : (Wire_model_login.state, Say.t) result) :
    step =
 fun t ->
  match window ~attempt t, state with
  | None, (Ok _ | Error _) -> (t, [])
  | Some (_, active, _), (Ok _ | Error _) when not (for_login id active) ->
      t, []
  | Some (into, login, _), Ok Somebody_got_in -> signed_in into login id t
  | Some (into, login, behind), Ok Nobody_got_in ->
      put (into, nobody_in hung_up login, behind) t
  | Some (into, login, behind), Ok Still_runs ->
      let t, _ = put (into, Models_entry.failed being_stopped login, behind) t in
      (t, [ Models_request.Stop_login { attempt; login = id } ])
  | Some (into, login, behind), ((Ok Nobody_knows | Error _) as state) ->
      let t, _ = put (into, Models_entry.failed may_be_in login, behind) t in
      (* It can still run when the server did not say. One that is over stays so. *)
      let stops =
        match state with
        | Error _ -> [ Models_request.Stop_login { attempt; login = id } ]
        | Ok (Still_runs | Somebody_got_in | Nobody_got_in | Nobody_knows) -> []
      in
      let finds =
        match into with New _ -> [ Models_request.Connections ] | Again _ -> []
      in
      (t, stops @ finds)

type admission = Admitted | Declined | Unknown_admission

let login_took ~attempt ~login:id ~sequence admission : step =
 fun t ->
  match window ~attempt t with
  | None -> t, []
  | Some (into, login, behind) ->
      match login.delivery with
      | Awaiting_admission input
        when Int.equal login.sequence sequence && for_login id login ->
          let save delivery = put (into, { login with delivery }, behind) t in
          (match admission with
           | Admitted -> save Awaiting_delivery
           | Unknown_admission -> save Admission_unknown
           | Declined ->
               let why = Say.make ~ko:"로그인 입력이 거절됐습니다." ~en:"Login input was refused." in
               put (into, Models_entry.not_taken input login, behind) (Models_store.tell why t))
      | Ready_for_input | Awaiting_admission _ | Awaiting_delivery | Admission_unknown -> t, []

let login_removed ~attempt (result : (Wire_model_kept_login.removed, Say.t) result) : step =
 fun t ->
  match t.panel with
  | Some (Remove_login { attempt = Some waits; kept; _ }) when Int.equal waits attempt ->
      let says =
        match result with
        | Ok { service; login }
          when String.equal service kept.found.service && String.equal login kept.id ->
            Say.make ~ko:"저장된 로그인 폴더를 삭제했습니다."
              ~en:"Deleted the saved login folder."
        | Ok _ ->
            Say.make ~ko:"이 로그인 폴더가 삭제됐는지 확인할 수 없습니다."
              ~en:"Deletion of this login folder is unconfirmed."
        | Error why -> why
      in
      let t = Models_store.tell says t in
      (Models_store.show (Connect (Reading None)) t, [ Models_request.Connections ])
  | Some
      ( Remove_login _
      | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _
      | Check _ | Disconnect _ )
  | None ->
      (t, [])

(* {1 A key and an answer} *)

(* The window whose key went out with this number. *)
let waits ~attempt (t : Models_store.t) =
  match t.panel with
  | Some
      (Get_in
        {
          entry = { into = Again account; way = Key { attempt = Some sent; _ } } as entry;
          behind;
        })
    when Int.equal sent attempt ->
      Some (account, entry, behind)
  | Some
      ( Get_in { entry = { into = Again _ | New _; way = Key _ | Command _ | Login _ }; _ }
      | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Joining _ | Check _
      | Disconnect _ | Remove_login _ )
  | None ->
      None

(* The settings can have moved on, whether or not the key is another one now, and
   the next one goes out on what they are by then. *)
let key_replaced ~attempt ~before result : step =
 fun t ->
  let reads = [ Models_request.Settings Read ] in
  match waits ~attempt t, result with
  | Some (_, entry, behind), Ok revision ->
      let entry = Models_entry.key ~page:(Models_entry.page_of entry) entry.into
                  |> Models_entry.sent (Some attempt) in
      let t = Models_store.change (Get_in { entry; behind }) t in
      (Models_store.key_revision_check (Some (attempt, revision)) t,
       [ Models_request.Read_key_settings { attempt; before } ])
  | Some (_, entry, behind), Error why ->
      let entry = Models_entry.sent None entry in
      (Models_store.change (Get_in { entry; behind }) (Models_store.tell why t), reads)
  | None, Ok _ -> (t, reads)
  (* What is open now is about something else, so it is not said there. *)
  | None, Error why ->
      let failed =
        Say.make ~ko:"API 키를 교체하지 못했습니다." ~en:"Failed to replace the API key."
      in
      let says = Say.concat ~sep:" " [ failed; why ] in
      ((if Option.is_none t.panel then Models_store.tell says t else t), reads)

let check_key_before_retry ~attempt reason (t : Models_store.t) =
  let t =
    match waits ~attempt t with
    | Some _ -> Models_store.tell reason (Models_store.close t)
    | None when Option.is_none t.panel -> Models_store.tell reason t
    | None -> t
  in
  t, [ Models_request.Settings Read ]

let key_not_checked =
  Say.make ~ko:"저장 판본이 확인되지 않아 계정을 검사하지 않았습니다."
    ~en:"The saved revision could not be confirmed. The account was not checked."

let key_settings_failed (t : Models_store.t) =
  match t.key_revision_check with
  | None -> t
  | Some (attempt, _) ->
      let t = Models_store.key_revision_check None t in
      if Option.is_some (waits ~attempt t) then
        fst (check_key_before_retry ~attempt key_not_checked t)
      else t

let key_settings_arrived (settings : Wire_models.t) (t : Models_store.t) =
  match t.key_revision_check with
  | None -> (t, [])
  | Some (attempt, revision) ->
      let matches (current : Wire_models.t) =
        String.equal current.revision revision && current.file = Running
      in
      match waits ~attempt t with
      | Some (account, _, _)
        when matches settings && Option.exists matches (Observed.to_option t.settings)
             && Option.is_some (Models_words.account_named settings account) ->
          Models_store.try_out Got_into (Account account) (Models_store.key_revision_check None t)
      | Some _ | None -> (key_settings_failed t, [])

let check ~attempt heard : step =
 fun t ->
  match t.panel with
  | Some (Check check) when Int.equal check.attempt attempt ->
      change (Check (heard check)) t
  | Some
      ( Check _ | Model _ | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _
      | Joining _ | Disconnect _ | Remove_login _ )
  | None ->
      (t, [])

let check_told ~attempt event = check ~attempt (Models_check.heard event)
let check_ended ~attempt ~may_be_asked result =
  check ~attempt (Models_check.ended ~may_be_asked result)

(* {1 The models of a server} *)

(* The list of models has no field for a key. *)
let not_listed settings refusal =
  match Models_refusal.remedy refusal with
  | Some Give_key ->
      Say.make ~ko:"제공자가 이 계정의 API 키를 거절했습니다. 계정 줄에서 l을 눌러 키를 교체하세요."
        ~en:
          "The provider rejected the API key for this account. Press l on the account row to \
           replace it."
  | Some (Say_window | Drop_step _ | Fill_order _) | None ->
      Models_refusal.refusal settings refusal

let listed ~request (result : (Wire_model_listing.answer, Say.t) result) : step =
 fun t ->
  match t.panel, Observed.to_option t.settings with
  | Some (Model choice), Some settings ->
      let heard reply =
        let defer = Observed.is_stale t.settings in
        change (Model (Models_choice.heard ~defer settings ~request reply choice)) t
      in
      if not (Models_choice.awaits settings ~request choice) then (t, [])
      else (
        match result with
        | Ok Settings_changed ->
            (Models_store.revision_conflict t, [ Models_request.Settings Read ])
        | Ok (Models models) -> heard (Ok models)
        | Ok (Declined refusals) ->
            heard (Error (Say.concat ~sep:" " (List.map (not_listed settings) refusals)))
        | Error why -> heard (Error why))
  | Some (Model _), None
  | ( ( Some
          ( Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Connect _ | Get_in _ | Joining _
          | Check _ | Disconnect _ | Remove_login _ )
      | None )
    , (Some _ | None) ) ->
      (t, [])

(* {1 The connection} *)

let lost ~reason t =
  let t = Models_store.lost ~reason (Models_store.key_revision_check None t) in
  let after (t, (_ : Models_request.t list)) = t in
  match t.panel with
  | Some (Connect (Reading _)) -> after (connections (Error reason) t)
  | Some (Get_in { entry = { way = Login { attempt; started = None; _ }; _ }; _ }) ->
      after (login_ended ~attempt (Error reason) t)
  | Some (Get_in { entry = { way = Login { attempt; started = Some receipt; _ }; _ }; _ }) ->
      after (login_known ~attempt ~login:receipt.login_id (Error reason) t)
  | Some (Get_in { entry = { way = Key { attempt = Some attempt; _ }; into = Again _ }; _ })
    ->
      after (check_key_before_retry ~attempt reason t)
  | Some (Check { attempt; progress = Asking; _ }) ->
      after (check_ended ~attempt ~may_be_asked:true (Error reason) t)
  | Some (Model choice) ->
      Models_store.change (Model (Models_choice.lost ~reason choice)) t
  (* Whether the login is gone is not known until the list is read again. *)
  | Some (Remove_login { attempt = Some _; _ }) ->
      Models_store.show (Connect (Unread reason)) t
  | Some
      ( Connect (Unread _ | Open _)
      | Get_in { entry = { way = Key _ | Command _; into = Again _ | New _ }; _ }
      | Check { progress = Over | Broken _; _ }
      | Remove_login { attempt = None; _ }
      | Keepers _ | Orders _ | Find _ | Menu _ | Value _ | Joining _ | Disconnect _ )
  | None ->
      t
