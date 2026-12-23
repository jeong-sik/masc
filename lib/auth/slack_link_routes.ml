(* See the interface. *)

module R = Login_routes
module Q = Authz_browser_request
module Bs = Authz_browser_session
module S = Authz_state
module T = Oidc_login_transaction
module Flow = Slack_link_flow
module Failure = Slack_link_failure
module Page = Slack_link_page

let ( let* ) = Result.bind

type slack =
  { clients : Slack_link_flow.clients
  ; cache : Oidc_slack_exchange.cache
  }

type t =
  { login : Login_routes.t
  ; slack : slack option
  ; installation : Authz_types.Engine_name.t -> Oidc_login_transaction.Slack_link.installation option
  ; codes : Slack_account.Link_codes.store
  ; owner_codes : Slack_account.Owner_codes.store
  }

let page_path = Page.page_path
let start_path = page_path ^ "/start"
let callback_path = page_path ^ "/callback"
let unlink_path = page_path ^ "/unlink"
let code_path = page_path ^ "/code"
let owner_code_path = page_path ^ "/owner-code"
let links_path = "/api/v1/auth/slack-links"
let return_member = "return"
let dashboard_return = "dashboard"
let keeper_member = "keeper"
let link_id_member = "link_id"
let code_member = "code"
let expires_at_ms_member = "expires_at_ms"

let page_routes =
  { Page.start = start_path
  ; unlink = unlink_path
  ; links = links_path
  ; code = code_path
  ; link_id_member
  ; code_member
  ; expires_at_ms_member
  }
;;

let page ~nonce = Page.page page_routes ~nonce

(* ---- answers ---- *)

let no_store = "cache-control", "no-store"
let refused status text = R.json status [ "error", `String text ]
let json_failure failure = refused (Failure.status failure) (Failure.sentence failure)

let keeper_failure code failure =
  R.json (Failure.status failure)
    [ "code", `String code; "error", `String (Failure.sentence failure) ]
;;

(* ---- the list ---- *)

let listed (link_id, { Authz_slack_link_state.owner = _; team_id; slack_user_id }) =
  `Assoc
    [ link_id_member, `String (Authz_types.Slack_link_id.to_string link_id)
    ; "team_id", `String (Authz_types.Slack_team_id.to_string team_id)
    ; "slack_user_id", `String (Authz_types.Slack_user_id.to_string slack_user_id)
    ]
;;

let list t request =
  match R.acting_reading t.login request with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = _; expires_at_ms = _ }, state) ->
    R.json
      R.Ok_200
      [ "slack_links", `List (List.map listed (S.slack_links_of state user_id))
      ; "connect", `Bool (Option.exists (fun slack -> Option.is_some slack.clients.shared) t.slack)
      ]
;;

(* ---- a Keeper's own app ---- *)

(* The app whose owner [user_id] may register. Both ways to register ask
   this, so a person learns the same reason from either. *)
let managed_app t state user_id engine =
  if not (S.slack_manager state user_id engine)
  then Error (json_failure Failure.Not_allowed)
  else (
    match t.installation engine with
    | Some app -> Ok app
    | None -> Error (keeper_failure "slack_keeper_app_unavailable" Failure.Keeper_app_unavailable))
;;

(* ---- the start ---- *)

let start_shape = {|expected {}, {"return":"dashboard"} or {"keeper":"<name>"}|}

(* The screen to return to, named once at most. A return that is not the
   dashboard is refused, not read as the page: a client that names a screen
   this server does not know is told so, as a member it does not know is. *)
let start_request t ~state ~user_id body =
  let malformed text = Error (refused R.Bad_request_400 text) in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> malformed "the body is not JSON"
  | `Assoc [] -> Ok T.Slack_link.Page
  | `Assoc [ (name, `String keeper) ] when String.equal name keeper_member ->
    (match Authz_types.Engine_name.of_string keeper with
     | Error (_ : Authz_id.error) -> malformed start_shape
     | Ok engine ->
       Result.map (fun app -> T.Slack_link.Keeper (engine, app)) (managed_app t state user_id engine))
  | `Assoc [ (name, `String label) ] when String.equal name return_member ->
    if String.equal label dashboard_return
    then Ok T.Slack_link.Dashboard
    else malformed {|the return is not "dashboard"|}
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    malformed start_shape
;;

let start t request ~body =
  let authorize () =
    let* { Bs.user_id; session_id; expires_at_ms = _ }, state = R.acting_reading t.login request in
    let* return_to = start_request t ~state ~user_id body in
    let started =
      match t.slack with
      | None -> Error Flow.Client_unavailable
      | Some { clients; cache = _ } ->
        Flow.start t.login.R.transactions clients ~now:t.login.R.now
          ~person:user_id ~session:session_id ~return_to
    in
    match started with
    | Error Flow.Client_unavailable ->
      Error
        (match return_to with
         | T.Slack_link.Keeper _ ->
           keeper_failure "slack_keeper_login_unavailable" Failure.Keeper_login_unavailable
         | T.Slack_link.Page | T.Slack_link.Dashboard -> json_failure Failure.Not_configured)
    | Error (Flow.Cookie_error T.Too_long) ->
      Error (refused R.Internal_error_500 "the link does not fit its cookie")
    | Ok { Flow.sealed; authorization_url } ->
      Ok
        { R.status = R.Ok_200
        ; headers =
            [ "content-type", "application/json"; no_store; "set-cookie", Q.set_transaction_cookie sealed ]
        ; body = Yojson.Safe.to_string (`Assoc [ "authorization_url", `String authorization_url ])
        }
  in
  Result.fold ~ok:Fun.id ~error:Fun.id (authorize ())
;;

(* ---- the callback ---- *)

let single fields name =
  match List.filter (fun (key, (_ : string)) -> String.equal key name) fields with
  | [] -> Ok None
  | [ (_, value) ] -> Ok (Some value)
  | _ :: _ :: _ -> Error Failure.Bad_request
;;

let read_callback ~transaction_cookie ~query =
  let* sealed =
    Option.to_result ~none:Failure.Not_finished (Option.bind transaction_cookie T.Sealed.of_string)
  in
  let* state = single query "state" in
  let* state = Option.to_result ~none:Failure.Bad_request state in
  let* code = single query "code" in
  let* error = single query "error" in
  match code, error with
  | Some code, None -> Ok (sealed, state, Flow.Code code)
  | None, Some (_ : string) -> Ok (sealed, state, Flow.Refused)
  | None, None | Some _, Some _ -> Error Failure.Bad_request
;;

(* The person of a session cookie that came with the callback and acts.
   Slack sends the browser back cross-site, so a browser that keeps
   [SameSite=Strict] sends none. A cookie that does not act names nobody.
   Several cookies name no one person, so they cannot show that the browser
   is not another person's, and the callback is refused. *)
let browser_person (login : R.t) ~now_ms = function
  | Q.No_cookie -> Ok None
  | Q.Several_cookies -> Error Failure.Several_sessions
  | Q.One_cookie value ->
    Ok
      (Option.bind (Bs.Cookie.of_value value) (fun cookie ->
         match Authz_zone.read login.R.zone with
         | Error (_ : Authz_zone.uncertain) -> None
         | Ok trusted ->
           (match Bs.authenticate trusted ~now_ms cookie with
            | Ok { Bs.user_id; session_id = _; expires_at_ms = _ } -> Some user_id
            | Error (_ : Bs.refusal) -> None)))
;;

(* The page tells the person one sentence per failure; the log tells the
   operator which refusal it was. A transaction that does not open, or a
   person Slack did not sign in, is not logged: any request can bring one,
   and the log would hold whatever a stranger sends (as Login_routes.callback
   does). *)
let callback_failure error =
  (match error with
   | Flow.Refused_at_slack -> ()
   | Flow.Installation_changed | Flow.Workspace_differs
   | Flow.Zone_uncertain (_ : Authz_zone.uncertain)
   | Flow.Not_bound (_ : Flow.unbound)
   | Flow.Exchange_failed (_ : Oidc_slack_exchange.error)
   | Flow.Link_refused (_ : Authz_slack_link.error) ->
     Log.Auth.warn "slack link: the link was refused: %s" (Flow.callback_error_to_string error));
  Failure.of_callback_error error
;;

(* A refusal before the transaction opens goes back to the page: nothing
   says which screen the link started from. *)
let callback t ~transaction_cookie ~session_cookie ~query =
  let opened =
    let* { clients; cache } = Option.to_result ~none:Failure.Not_configured t.slack in
    let* sealed, state, answer = read_callback ~transaction_cookie ~query in
    let login = t.login in
    let* browser = browser_person login ~now_ms:(R.ms_of (login.R.now ())) session_cookie in
    Result.map_error
      (fun (_ : T.open_error) -> Failure.Not_finished)
      (Flow.callback
         ~installation:t.installation
         ~get:login.R.get
         ~post:login.R.post
         cache
         login.R.transactions
         login.R.zone
         clients
         ~now:login.R.now
         ~draw:login.R.draw
         ~browser
         sealed
         ~state
         answer)
  in
  let answer =
    match opened with
    | Error failure -> Page.refused ~back:T.Slack_link.Page failure
    | Ok { Flow.return_to; linked = Ok () } -> Page.linked ~return_to
    | Ok { Flow.return_to; linked = Error error } -> Page.refused ~back:return_to (callback_failure error)
  in
  { answer with R.headers = answer.R.headers @ [ "set-cookie", Q.clear_transaction_cookie ] }
;;

(* ---- the unlink ---- *)

let unlink_request body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | `Assoc [ (name, `String link_id) ] when String.equal name link_id_member ->
    Result.map_error
      (fun error -> "the link id is refused: " ^ Authz_id.error_to_string error)
      (Authz_types.Slack_link_id.of_string link_id)
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error {|the body is not {"link_id": "..."}|}
;;

let unlink t request ~body =
  match R.acting t.login request with
  | Error answer -> answer
  | Ok ((_ : Bs.Cookie.t), { Bs.user_id; session_id = _; expires_at_ms = _ }) ->
    (match unlink_request body with
     | Error text -> refused R.Bad_request_400 text
     | Ok link_id ->
       (match Authz_slack_link.unlink t.login.R.zone ~person:user_id link_id with
        | Ok () -> { R.status = R.No_content_204; headers = [ no_store ]; body = "" }
        | Error error ->
          (match Failure.of_link_error error with
           | Failure.Not_found ->
             refused
               R.Not_found_404
               ("this person has no Slack link " ^ Authz_types.Slack_link_id.to_string link_id)
           | ( Failure.Bad_request
             | Failure.Keeper_app_unavailable
             | Failure.Keeper_login_unavailable
             | Failure.Workspace_differs
             | Failure.Not_finished
             | Failure.Signed_out
             | Failure.Another_person
             | Failure.Several_sessions
             | Failure.Not_allowed
             | Failure.Not_configured
             | Failure.Unlink_pending
             | Failure.Already_linked
             | Failure.Internal_error
             | Failure.Bad_gateway
             | Failure.Unavailable ) as failure ->
             refused (Failure.status failure) (Authz_slack_link.error_to_string error))))
;;

(* ---- a one-time link code (RFC a-keeper-app-links-its-owners-slack-account, D2) ---- *)

let empty_request body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | `Assoc [] -> Ok ()
  | `Assoc (_ :: _) | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "the body is not {}"
;;

let ms_of_s seconds = Float.to_int (seconds *. 1000.)

let after ~now lifetime = ms_of_s (Ptime.to_float_s now) + ms_of_s (Ptime.Span.to_float_s lifetime)

let code_answer ~expires_at_ms text =
  { R.status = R.Ok_200
  ; headers = [ "content-type", "application/json"; no_store ]
  ; body =
      Yojson.Safe.to_string (`Assoc [ code_member, `String text; expires_at_ms_member, `Int expires_at_ms ])
  }
;;

(* The person comes from the session alone: the body names no one, so no
   request can take a code for another person. *)
let code t request ~body =
  match R.acting t.login request with
  | Error answer -> answer
  | Ok ((_ : Bs.Cookie.t), { Bs.user_id; session_id = _; expires_at_ms = _ }) ->
    (match empty_request body with
     | Error text -> refused R.Bad_request_400 text
     | Ok () ->
       let now = t.login.R.now () in
       code_answer
         ~expires_at_ms:(after ~now Slack_account.Link_codes.lifetime)
         (Slack_account.Link_codes.issue t.codes ~now ~person:user_id))
;;

(* ---- a one-time owner code (user decision 2026-12-22) ---- *)

let owner_code_request body =
  let malformed text = Error (refused R.Bad_request_400 text) in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> malformed "the body is not JSON"
  | `Assoc [ (name, `String keeper) ] when String.equal name keeper_member ->
    Result.map_error
      (fun error -> refused R.Bad_request_400 ("the Keeper name is refused: " ^ Authz_id.error_to_string error))
      (Authz_types.Engine_name.of_string keeper)
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    malformed {|the body is not {"keeper": "..."}|}
;;

(* The manager comes from the session, and the Keeper from the body once the
   session may manage it. Without a verified app the code could not be sent
   to anyone, so none is made. A code registers nobody once the session that
   took it ended, so the answer names the earlier of the two ends. *)
let owner_code t request ~body =
  let issued =
    let* ({ Bs.user_id; session_id; expires_at_ms = session_end_ms }, state) =
      R.acting_reading t.login request
    in
    let* engine_name = owner_code_request body in
    let* app = managed_app t state user_id engine_name in
    let now = t.login.R.now () in
    Ok
      (code_answer
         ~expires_at_ms:(Int.min session_end_ms (after ~now Slack_account.Owner_codes.lifetime))
         (Slack_account.Owner_codes.issue t.owner_codes ~now ~manager:user_id ~session:session_id
            ~engine_name ~app))
  in
  match issued with
  | Ok answer | Error answer -> answer
;;
