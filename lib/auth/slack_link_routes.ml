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
  { client : Login_client.t
  ; cache : Oidc_slack_exchange.cache
  }

type t =
  { login : Login_routes.t
  ; slack : slack option
  }

let page_path = "/auth/slack/link"
let start_path = page_path ^ "/start"
let callback_path = page_path ^ "/callback"
let unlink_path = page_path ^ "/unlink"
let links_path = "/api/v1/auth/slack-links"
let team_member = "team"
let link_id_member = "link_id"

let page_routes =
  { Page.page = page_path
  ; start = start_path
  ; unlink = unlink_path
  ; links = links_path
  ; team_member
  ; link_id_member
  }
;;

let page ~nonce = Page.page page_routes ~nonce

(* ---- answers ---- *)

let no_store = "cache-control", "no-store"
let refused status text = R.json status [ "error", `String text ]
let json_failure failure = refused (Failure.status failure) (Failure.sentence failure)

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
      ; "connect", `Bool (Option.is_some t.slack)
      ]
;;

(* ---- the start ---- *)

let start_request body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | `Assoc [] -> Ok None
  | `Assoc [ (name, `String team) ] when String.equal name team_member ->
    Result.map_error
      (fun error -> "the team is refused: " ^ Authz_id.error_to_string error)
      (Result.map Option.some (Authz_types.Slack_team_id.of_string team))
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error {|the body is not {} or {"team": "<Slack team id>"}|}
;;

let return_path =
  match T.Local_path.of_string page_path with
  | Some path -> path
  | None -> T.Local_path.root
;;

let start t request ~body =
  match t.slack with
  | None -> json_failure Failure.Not_configured
  | Some { client; cache = _ } ->
    (match R.acting t.login request with
     | Error answer -> answer
     | Ok ((_ : Bs.Cookie.t), { Bs.user_id; session_id; expires_at_ms = _ }) ->
       (match start_request body with
        | Error text -> refused R.Bad_request_400 text
        | Ok team ->
          (match
             Flow.start
               t.login.R.transactions
               client
               ~now:t.login.R.now
               ~person:user_id
               ~session:session_id
               ~team
               ~return_to:return_path
           with
           | Error T.Too_long -> refused R.Internal_error_500 "the link does not fit its cookie"
           | Ok { Flow.sealed; authorization_url } ->
             { R.status = R.Ok_200
             ; headers =
                 [ "content-type", "application/json"
                 ; no_store
                 ; "set-cookie", Q.set_transaction_cookie sealed
                 ]
             ; body = Yojson.Safe.to_string (`Assoc [ "authorization_url", `String authorization_url ])
             })))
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
   | Flow.Transaction_refused (_ : T.open_error) | Flow.Refused_at_slack -> ()
   | Flow.Zone_uncertain (_ : Authz_zone.uncertain)
   | Flow.Not_bound (_ : Flow.unbound)
   | Flow.Exchange_failed (_ : Oidc_slack_exchange.error)
   | Flow.Link_refused (_ : Authz_slack_link.error) ->
     Log.Auth.warn "slack link: the link was refused: %s" (Flow.callback_error_to_string error));
  Failure.of_callback_error error
;;

let callback t ~transaction_cookie ~session_cookie ~query =
  let completed =
    let* { client; cache } = Option.to_result ~none:Failure.Not_configured t.slack in
    let* sealed, state, answer = read_callback ~transaction_cookie ~query in
    let login = t.login in
    let* browser = browser_person login ~now_ms:(R.ms_of (login.R.now ())) session_cookie in
    Result.map_error
      callback_failure
      (Flow.callback
         ~get:login.R.get
         ~post:login.R.post
         cache
         login.R.transactions
         login.R.zone
         client
         ~now:login.R.now
         ~draw:login.R.draw
         ~browser
         sealed
         ~state
         answer)
  in
  let answer =
    match completed with
    | Error failure -> Page.refused page_routes failure
    | Ok { Flow.return_to } -> Page.linked ~return_to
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
             | Failure.Not_finished
             | Failure.Signed_out
             | Failure.Another_person
             | Failure.Several_sessions
             | Failure.Not_allowed
             | Failure.Not_configured
             | Failure.Already_linked
             | Failure.Internal_error
             | Failure.Bad_gateway
             | Failure.Unavailable ) as failure ->
             refused (Failure.status failure) (Authz_slack_link.error_to_string error))))
;;
