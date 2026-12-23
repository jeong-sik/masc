(* See the interface. *)

let ( let* ) = Result.bind

module Exchange = Oidc_slack_exchange
module Transaction = Oidc_login_transaction
module Subject = Authz_records.Subject
module Revocation_state = Authz_records.Revocation_state

type clients =
  { shared : Login_client.t option
  ; apps : (string * Login_client.t) list
  }

type start_error = Client_unavailable | Cookie_error of Transaction.start_error

type started =
  { sealed : Transaction.Sealed.t
  ; authorization_url : string
  }

(* Milliseconds since the epoch. A float holds them exactly for the next few
   hundred thousand years. *)
let ms_of instant = Float.to_int (Ptime.to_float_s instant *. 1000.)

module Link = Transaction.Slack_link

(* A personal link always uses the shared client. The Keeper's verified
   app ID is the only key into the operator's app registrations. *)
let select clients return_to =
  let target =
    match return_to with
    | Link.Keeper (_, app) ->
      Connector_laws.Owner_registration (List.assoc_opt app.app_id clients.apps)
    | Link.Page | Link.Dashboard -> Connector_laws.Personal_link
  in
  Connector_laws.select_login clients.shared target
;;

let parameters source client : Link.client =
  { source
  ; client_id = Login_client.client_id client
  ; redirect_uri = Login_client.redirect_uri client
  }
;;

let start transactions clients ~now ~person ~session ~return_to =
  let* source, client = Option.to_result ~none:Client_unavailable (select clients return_to) in
  Link.start transactions ~now_ms:(ms_of (now ())) ~person ~session ~return_to
    ~client:(parameters source client)
  |> Result.map_error (fun error -> Cookie_error error)
  |> Result.map (fun (started : Transaction.Slack_link.started) ->
    let team_id =
      match return_to with
      | Transaction.Slack_link.Keeper (_, app) -> Some app.team_id
      | Page | Dashboard -> None
    in
    { sealed = started.sealed
    ; authorization_url =
        Exchange.authorization_url ?team_id client ~state:started.state ~nonce:started.nonce
    })
;;

type unbound =
  | Session_inactive of Authz_session_state.inactive
  | Session_of_another
  | Session_revocation_pending
  | Person_inactive
  | Person_revocation_pending
  | Browser_of_another of Authz_types.User_id.t

let unbound_to_string = function
  | Session_inactive Authz_session_state.Unknown -> "the session that started the link is unknown"
  | Session_inactive Authz_session_state.Ended -> "the session that started the link has ended"
  | Session_inactive Authz_session_state.Expired -> "the session that started the link has expired"
  | Session_of_another -> "the session that started the link is another person's"
  | Session_revocation_pending -> "the session that started the link is being revoked"
  | Person_inactive -> "the person who started the link is not active"
  | Person_revocation_pending -> "the person who started the link is being revoked"
  | Browser_of_another (_ : Authz_types.User_id.t) ->
    "the browser came back signed in as another person"
;;

let check condition error = if condition then Ok () else Error error

let not_pending state subject error =
  match Authz_state.revocation state subject with
  | Revocation_state.Not_pending -> Ok ()
  | Revocation_state.Pending -> Error error
;;

(* Whether the session that started the link still acts for its person, with
   the checks of Authz_browser_session.authenticate except the secret, which
   neither the callback nor a Slack message can show. *)
let acting (state : Authz_state.t) ~now_ms ~person ~session =
  let* { Authz_session_state.user_id; secret_digest = _; issued_at_ms = _; status = _ } =
    Result.map_error
      (fun inactive -> Session_inactive inactive)
      (Authz_session_state.find_active state.sessions session ~now_ms)
  in
  let* () = check (Authz_types.User_id.equal user_id person) Session_of_another in
  let* () = not_pending state (Subject.Session session) Session_revocation_pending in
  let* () = check (Authz_principal_state.is_active state.principals person) Person_inactive in
  not_pending state (Subject.Principal (Authz_types.Principal.Human person)) Person_revocation_pending
;;

(* [browser] is the person whose session cookie came with the callback, if one
   came and acts. *)
let bound
  state
  ~now_ms
  ({ person; session; nonce = _; return_to = _; client = _ } : Transaction.Slack_link.taken)
  ~browser
  =
  let* () = acting state ~now_ms ~person ~session in
  match browser with
  | Some other when not (Authz_types.User_id.equal other person) -> Error (Browser_of_another other)
  | Some (_ : Authz_types.User_id.t) | None -> Ok ()
;;

type answer =
  | Code of string
  | Refused

type callback_error =
  | Refused_at_slack
  | Installation_changed
  | Workspace_differs
  | Zone_uncertain of Authz_zone.uncertain
  | Not_bound of unbound
  | Exchange_failed of Exchange.error
  | Link_refused of Authz_slack_link.error

let callback_error_to_string = function
  | Installation_changed -> "the verified Keeper app changed or is unavailable"
  | Workspace_differs -> "the sign-in workspace differs from the Keeper app"
  | Refused_at_slack -> "Slack did not sign the person in"
  | Zone_uncertain uncertain -> Authz_zone.uncertain_detail uncertain
  | Not_bound unbound -> unbound_to_string unbound
  | Exchange_failed error -> Exchange.error_to_string error
  | Link_refused error -> Authz_slack_link.error_to_string error
;;

(* [bound] on a trusted snapshot of the zone now. *)
let still_bound zone ~now_ms taken ~browser =
  let* trusted =
    Result.map_error (fun uncertain -> Zone_uncertain uncertain) (Authz_zone.read zone)
  in
  Result.map_error
    (fun unbound -> Not_bound unbound)
    (bound (trusted :> Authz_zone.snapshot).Authz_zone.state ~now_ms taken ~browser)
;;

let recorded result = Result.map_error (fun error -> Link_refused error) result |> Result.join

(* Both ways to register pass here, so the record always names the app that
   showed the account. *)
let register_owner zone ~person ~engine_name ~(app : Transaction.Slack_link.installation) ~guard ~draw account =
  let* app_id =
    Authz_types.Slack_app_id.of_string app.app_id
    |> Result.map_error (fun (_ : Authz_id.error) -> Installation_changed)
  in
  recorded (Authz_slack_link.register_owner zone ~person ~engine_name ~app_id ~guard ~draw account)
;;

(* The writer checks the session that took the code and the Keeper's app
   against its own state and clock, as it does for a sign-in. *)
let register_by_code
  zone
  ~engine_name
  ~installation_matches
  ~draw
  ({ manager; session; app; account } : Slack_account.Owner_codes.redeemed)
  =
  let guard state ~at_ms =
    let* () =
      Result.map_error (fun cause -> Not_bound cause)
        (acting state ~now_ms:at_ms ~person:manager ~session)
    in
    check (installation_matches ()) Installation_changed
  in
  register_owner zone ~person:manager ~engine_name ~app ~guard ~draw account
;;

type opened =
  { return_to : Transaction.Slack_link.return_to
  ; linked : (unit, callback_error) result
  }

(* What a callback does once its transaction opened. *)
let link
  ~installation
  ~get
  ~post
  cache
  zone
  clients
  ~now
  ~draw
  ~browser
  ~instant
  ~now_ms
  (taken : Transaction.Slack_link.taken)
  answer
  =
  let* code =
    match answer with
    | Code code -> Ok code
    | Refused -> Error Refused_at_slack
  in
  let* () = still_bound zone ~now_ms taken ~browser in
  (* The callback request cannot choose a client. In particular removing
     an app-specific entry must not send its code to the shared client. *)
  let* source, client =
    Option.to_result ~none:Installation_changed (select clients taken.return_to)
  in
  let installation_matches () =
    match taken.return_to with
    | Link.Page | Link.Dashboard -> true
    | Link.Keeper (engine_name, expected) ->
      (match installation engine_name with
       | Some (current : Link.installation) ->
         String.equal current.app_id expected.app_id
         && Authz_types.Slack_team_id.equal current.team_id expected.team_id
       | None -> false)
  in
  let* () =
    check
      (Connector_laws.may_exchange taken.client.source source
         (String.equal taken.client.client_id (Login_client.client_id client))
         (String.equal taken.client.redirect_uri (Login_client.redirect_uri client))
         (installation_matches ()))
      Installation_changed
  in
  let* identity =
    Exchange.identity ~get ~post cache ~now:instant ~now_ms client ~code ~nonce:taken.nonce
    |> Result.map_error (fun error -> Exchange_failed error)
  in
  (* Stop early after a slow exchange. Drawing a link id, waiting for
     the writer and settling a previous record may all follow. The writer
     therefore checks the same session against its own state and clock. *)
  let* () = still_bound zone ~now_ms:(ms_of (now ())) taken ~browser in
  let account = Slack_account.of_id_token identity in
  let guard state ~at_ms =
    Result.map_error (fun cause -> Not_bound cause)
      (bound state ~now_ms:at_ms taken ~browser)
  in
  let* (_ : Authz_types.Slack_link_id.t) =
    match taken.return_to with
    | Transaction.Slack_link.Keeper (engine_name, expected) ->
      let* () = check (installation_matches ()) Installation_changed in
      let* () =
        check (Authz_types.Slack_team_id.equal expected.team_id (Oidc_slack.team_id identity))
          Workspace_differs
      in
      let guard_owner state ~at_ms =
        let* () = guard state ~at_ms in
        check (installation_matches ()) Installation_changed
      in
      register_owner zone ~person:taken.person ~engine_name ~app:expected ~guard:guard_owner ~draw account
    | Transaction.Slack_link.Page | Transaction.Slack_link.Dashboard ->
      recorded (Authz_slack_link.link_if zone ~person:taken.person ~guard ~draw account)
  in
  Ok ()
;;

let callback ~installation ~get ~post cache transactions zone clients ~now ~draw ~browser sealed ~state answer =
  let instant = now () in
  let now_ms = ms_of instant in
  Transaction.Slack_link.open_ transactions ~now_ms sealed ~state
  |> Result.map (fun (taken : Transaction.Slack_link.taken) ->
    { return_to = taken.return_to
    ; linked = link ~installation ~get ~post cache zone clients ~now ~draw ~browser ~instant ~now_ms taken answer
    })
;;
