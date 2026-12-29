(* See the interface. *)

module Bs = Authz_browser_session
module Q = Authz_browser_request
module T = Oidc_login_transaction

open Result.Syntax

type status =
  | Ok_200
  | No_content_204
  | See_other_303
  | Bad_request_400
  | Unauthorized_401
  | Forbidden_403
  | Not_found_404
  | Conflict_409
  | Too_many_requests_429
  | Internal_error_500
  | Bad_gateway_502
  | Service_unavailable_503
  | Gateway_timeout_504

let status_code = function
  | Ok_200 -> 200
  | No_content_204 -> 204
  | See_other_303 -> 303
  | Bad_request_400 -> 400
  | Unauthorized_401 -> 401
  | Forbidden_403 -> 403
  | Not_found_404 -> 404
  | Conflict_409 -> 409
  | Too_many_requests_429 -> 429
  | Internal_error_500 -> 500
  | Bad_gateway_502 -> 502
  | Service_unavailable_503 -> 503
  | Gateway_timeout_504 -> 504
;;

type answer =
  { status : status
  ; headers : (string * string) list
  ; body : string
  ; refusal : string option
  }

type provider =
  | Google
  | Github

type google_login =
  { client : Login_client.t
  ; cache : Oidc_google_exchange.cache
  }

type t =
  { zone : Authz_zone.t
  ; transactions : T.t
  ; google : google_login option
  ; github : Login_client.t option
  ; get : Login_transport.get
  ; post : Login_transport.post
  ; now : unit -> Ptime.t
  ; draw : unit -> string
  }

(* Why an answer is not the one asked for. Only a refusal has one, so a page
   or a JSON error cannot be made with a status that means success. *)
type failure =
  | Bad_request
  | Unauthorized
  | Forbidden
  | Not_found
  | Conflict
  | Already_joined
  | Internal_error
  | Login_client_refused
  | Bad_gateway
  | Unavailable

let failure_status = function
  | Bad_request -> Bad_request_400
  | Unauthorized -> Unauthorized_401
  | Forbidden -> Forbidden_403
  | Not_found -> Not_found_404
  | Conflict | Already_joined -> Conflict_409
  | Internal_error | Login_client_refused -> Internal_error_500
  | Bad_gateway -> Bad_gateway_502
  | Unavailable -> Service_unavailable_503
;;

(* The sentence of a refused page. It names no invitation and no account that
   was refused, so a page tells a visitor nothing about them. [Already_joined]
   is the exception: the provider has just proved that the account is the
   visitor's own. *)
let failure_sentence = function
  | Bad_request -> "로그인 요청을 읽을 수 없습니다."
  | Unauthorized -> "로그인이 끝나지 않았습니다. 처음부터 다시 시도해 주세요."
  | Forbidden -> "이 계정은 여기에 로그인할 수 없습니다."
  | Not_found -> "이 서버에는 이 로그인 방법이 설정되어 있지 않습니다."
  | Conflict -> "이 초대나 계정으로 다른 로그인이 먼저 끝났습니다."
  | Already_joined ->
    "이미 이 서버에 가입한 계정입니다. 이번 로그인에는 초대를 쓰지 않았습니다. 초대 링크 없이 로그인해 주세요."
  | Internal_error -> "서버가 로그인을 마치지 못했습니다."
  | Login_client_refused ->
    "이 서버에 이 로그인 방법이 잘못 설정되어 있습니다. 이 서버 운영자가 고치기 전에는 다시 시도해도 이 방법으로 로그인할 수 없습니다."
  | Bad_gateway -> "로그인 서비스가 예상과 다르게 응답했습니다. 다시 시도해 주세요."
  | Unavailable -> "지금은 서버가 로그인을 받을 수 없습니다. 잠시 뒤에 다시 시도해 주세요."
;;

let if_it_goes_on = "계속 안 되면 이 서버 운영자에게 알려 주세요."

(* What a refused page says to do next. The failures share two steps, so the
   steps tell a visitor no more about an invitation or an account than the
   sentence does. Two failures drop what does not help: the invitation link
   brings a person who joined before back to the same page, and nothing a
   visitor does gets past a login client that the provider refuses. *)
let next_steps = function
  | Bad_request
  | Unauthorized
  | Forbidden
  | Not_found
  | Conflict
  | Internal_error
  | Bad_gateway
  | Unavailable -> [ "초대를 받았다면 받은 초대 링크를 다시 열어 주세요."; if_it_goes_on ]
  | Already_joined -> [ if_it_goes_on ]
  | Login_client_refused -> [ "이 서버 운영자에게 알려 주세요." ]
;;

(* ---- answers ---- *)

let no_store = "cache-control", "no-store"

(* The callback URL carries the code and the state; the page it answers must
   not send it on as a Referer. *)
let no_referrer = "referrer-policy", "no-referrer"
let html_type = "content-type", "text/html; charset=utf-8"
let json_type = "content-type", "application/json"
let set_cookie value = "set-cookie", value

let escape text =
  let buffer = Buffer.create (String.length text) in
  String.iter
    (function
      | '&' -> Buffer.add_string buffer "&amp;"
      | '<' -> Buffer.add_string buffer "&lt;"
      | '>' -> Buffer.add_string buffer "&gt;"
      | '"' -> Buffer.add_string buffer "&quot;"
      | '\'' -> Buffer.add_string buffer "&#39;"
      | other -> Buffer.add_char buffer other)
    text;
  Buffer.contents buffer
;;

(* A page of one decision, as the sign-in page is. *)
let card parts =
  String.concat
    "\n"
    ([ "<main>"; "<div class=\"narrow\">"; "<div class=\"card\">" ] @ parts @ [ "</div>"; "</div>"; "</main>" ])
;;

let refused_page ~nonce failure =
  { status = failure_status failure
  ; headers =
      [ html_type; no_referrer ]
      @ Csp_nonce.html_headers
          ~policy:(Printf.sprintf
            "default-src 'none'; %s; %s"
            (Account_page.style_source ~nonce)
            Account_page.formless_limits)
  ; body =
      Account_page.document
        ~nonce
        ~title:"MASC 로그인 실패"
        (card
           ([ "<h1>로그인하지 못했습니다</h1>"
            ; "<p>" ^ failure_sentence failure ^ "</p>"
            ; "<p><a class=\"button primary block\" href=\"/\">로그인 화면으로</a></p>"
            ; "<ul class=\"notes\">"
            ]
            @ List.map (fun step -> "<li>" ^ step ^ "</li>") (next_steps failure)
            @ [ "</ul>" ]))
  ; refusal = None
  }
;;

(* The script reads the path from the link, so no request data is in the
   script, and a browser without scripts follows the link. *)
let completion_page ~nonce ~return_to ~cookie =
  { status = Ok_200
  ; headers =
      [ html_type; no_referrer; set_cookie (Q.set_session_cookie cookie) ]
      @ Csp_nonce.html_headers
          ~policy:(Printf.sprintf
            "default-src 'none'; script-src %s; %s; %s"
            (Csp_nonce.source nonce)
            (Account_page.style_source ~nonce)
            Account_page.formless_limits)
  ; body =
      Account_page.document
        ~nonce
        ~title:"MASC 로그인 완료"
        (card
           [ "<h1>로그인되었습니다</h1>"
           ; "<p>곧 이동합니다. 이동하지 않으면 아래 버튼을 눌러 주세요.</p>"
           ; Printf.sprintf
               "<p><a id=\"next\" class=\"button primary block\" href=\"%s\">계속하기</a></p>"
               (escape (T.Local_path.to_string return_to))
           ]
         ^ Printf.sprintf
             "\n<script %s>location.replace(document.getElementById(\"next\").getAttribute(\"href\"));</script>"
             (Csp_nonce.attribute nonce))
  ; refusal = None
  }
;;

(* The server logs the sentence that the client reads. *)
let refusal_of status fields =
  match status with
  | Unauthorized_401 | Forbidden_403 ->
    (match List.assoc_opt "error" fields with
     | Some (`String text) -> Some text
     | Some _ | None -> None)
  | Ok_200
  | No_content_204
  | See_other_303
  | Bad_request_400
  | Not_found_404
  | Conflict_409
  | Too_many_requests_429
  | Internal_error_500
  | Bad_gateway_502
  | Service_unavailable_503
  | Gateway_timeout_504 -> None
;;

let json ?(cookies = []) status fields =
  { status
  ; headers = [ json_type; no_store ] @ List.map set_cookie cookies
  ; body = Yojson.Safe.to_string (`Assoc fields)
  ; refusal = refusal_of status fields
  }
;;

let unsigned text = { (json Unauthorized_401 [ "error", `String text ]) with refusal = None }

let json_refused failure text = json (failure_status failure) [ "error", `String text ]

let no_content = { status = No_content_204; headers = [ no_store ]; body = ""; refusal = None }

let clearing_the_session answer =
  { answer with headers = answer.headers @ [ set_cookie Q.clear_session_cookie ] }
;;

(* The reason names a path of the server (issue #50018), so it goes to the
   log and the person gets one fixed sentence. *)
let zone_uncertain_message uncertain =
  Log.Auth.warn
    "a request was refused, because the authorization zone cannot be trusted: %s"
    (Authz_zone.uncertain_detail uncertain);
  "The server cannot read its accounts right now. Try again later."
;;

let zone_uncertain uncertain =
  json (failure_status Unavailable)
    [ "code", `String "authorization_zone_uncertain"
    ; "error", `String (zone_uncertain_message uncertain)
    ]
;;

(* ---- what the routes share ---- *)

(* Milliseconds since the epoch. A float holds them exactly for the next few
   hundred thousand years. *)
let ms_of instant = Float.to_int (Ptime.to_float_s instant *. 1000.)

type configured =
  | Google_login of google_login
  | Github_login of Login_client.t

let configured t = function
  | Google -> Option.map (fun login -> Google_login login) t.google
  | Github -> Option.map (fun client -> Github_login client) t.github
;;

(* ---- start ---- *)

let invite_field = "invite"
let return_to_field = "return_to"

let single fields name =
  match List.filter (fun (key, (_ : string)) -> String.equal key name) fields with
  | [] -> Ok None
  | [ (_, value) ] -> Ok (Some value)
  | _ :: _ :: _ -> Error Bad_request
;;

let read_start_form fields =
  let known (key, (_ : string)) = String.equal key invite_field || String.equal key return_to_field in
  if not (List.for_all known fields)
  then Error Bad_request
  else
    let* invite = single fields invite_field in
    let* return_to = single fields return_to_field in
    let* invite =
      match invite with
      | None -> Ok None
      | Some text ->
        Option.to_result ~none:Bad_request (T.Invite_token.of_form text) |> Result.map Option.some
    in
    let* return_to =
      match return_to with
      | None -> Ok T.Local_path.root
      | Some text -> Option.to_result ~none:Bad_request (T.Local_path.of_string text)
    in
    Ok (invite, return_to)
;;

(* The session of the cookie, when the cookie acts. No cookie acts in a zone
   that cannot be trusted, and the sign-in that follows is refused there.
   Several cookies name no one session to end, so the start is refused. *)
let session_of_browser t ~now_ms = function
  | Q.No_cookie -> Ok None
  | Q.Several_cookies -> Error Unauthorized
  | Q.One_cookie value ->
    Ok
      (Option.bind (Bs.Cookie.of_value value) (fun cookie ->
         match Authz_zone.read t.zone with
         | Error (_ : Authz_zone.uncertain) -> None
         | Ok trusted ->
           (match Bs.authenticate trusted ~now_ms cookie with
            | Ok { Bs.session_id; user_id = _; expires_at_ms = _ } -> Some session_id
            | Error (_ : Bs.refusal) -> None)))
;;

let begin_login t login ~invite ~return_to ~replaces =
  match login with
  | Google_login { client; cache } ->
    (match
       Google_login_flow.start ~get:t.get cache t.transactions client ~now:t.now ~invite ~return_to ~replaces
     with
     | Ok { Google_login_flow.sealed; authorization_url } -> Ok (sealed, authorization_url)
     | Error (Google_login_flow.Google_unavailable error) ->
       Log.Auth.warn "login: Google did not start a login: %s" (Oidc_google_exchange.error_to_string error);
       Error Bad_gateway
     | Error Google_login_flow.Return_path_too_long -> Error Bad_request)
  | Github_login client ->
    (match Github_login_flow.start t.transactions client ~now:t.now ~invite ~return_to ~replaces with
     | Ok { Github_login_flow.sealed; authorization_url } -> Ok (sealed, authorization_url)
     | Error T.Too_long -> Error Bad_request)
;;

let start t provider ~origin ~session_cookie ~fields =
  let started =
    let* login = Option.to_result ~none:Not_found (configured t provider) in
    let* () =
      match origin with
      | Q.Same_origin -> Ok ()
      | Q.Other_origin | Q.No_origin -> Error Forbidden
    in
    let* invite, return_to = read_start_form fields in
    let* replaces = session_of_browser t ~now_ms:(ms_of (t.now ())) session_cookie in
    begin_login t login ~invite ~return_to ~replaces
  in
  match started with
  | Error failure -> refused_page ~nonce:(Csp_nonce.draw ()) failure
  | Ok (sealed, authorization_url) ->
    { status = See_other_303
    ; headers =
        [ "location", authorization_url; set_cookie (Q.set_transaction_cookie sealed); no_store; no_referrer ]
    ; body = ""
    ; refusal = None
    }
;;

(* ---- callback ---- *)

type returned =
  | Code of string
  | Refused

let read_callback ~transaction_cookie ~query =
  let* sealed =
    Option.to_result ~none:Unauthorized (Option.bind transaction_cookie T.Sealed.of_string)
  in
  let* state = single query "state" in
  let* state = Option.to_result ~none:Bad_request state in
  let* code = single query "code" in
  let* error = single query "error" in
  match code, error with
  | Some code, None -> Ok (sealed, state, Code code)
  | None, Some (_ : string) -> Ok (sealed, state, Refused)
  | None, None | Some _, Some _ -> Error Bad_request
;;

let provider_name = function
  | Google -> "Google"
  | Github -> "GitHub"
;;

(* The page of a refusal tells the person one sentence per failure
   ([failure_sentence]), so every 401 and every 403 of a sign-in reads the
   same to them. The server log is where the operator reads which one it was. *)
let not_finished ~provider reason =
  Log.Auth.warn "login: the sign-in with %s did not finish: %s" (provider_name provider) reason;
  Unauthorized
;;

let google_failure = function
  | Oidc_google_exchange.Discovery_unavailable (_ : string)
  | Oidc_google_exchange.Discovery_malformed (_ : string)
  | Oidc_google_exchange.Token_unavailable (_ : string)
  | Oidc_google_exchange.Token_answer_malformed
  | Oidc_google_exchange.Keys_unavailable (_ : string) -> Bad_gateway
  | Oidc_google_exchange.Token_refused { status = _; error = Some Oidc_google_exchange.Invalid_client } ->
    Login_client_refused
  | Oidc_google_exchange.Token_refused
      { status = _
      ; error =
          Some (Oidc_google_exchange.Invalid_grant | Oidc_google_exchange.Other_token_error (_ : string)) | None
      }
  | Oidc_google_exchange.Signature_refused (_ : Oidc_id_token_signature.error)
  | Oidc_google_exchange.Claims_refused (_ : Oidc_google.error) -> Unauthorized
;;

let github_failure = function
  | Github_oauth.Token_unavailable (_ : string)
  | Github_oauth.User_unavailable (_ : string)
  | Github_oauth.User_answer_malformed
  | Github_oauth.Identity_refused (_ : Authz_external_identity.error) -> Bad_gateway
  | Github_oauth.Token_refused { status = _; error = Some Github_oauth.Incorrect_client_credentials } ->
    Login_client_refused
  | Github_oauth.Token_refused
      { status = _
      ; error = Some (Github_oauth.Bad_verification_code | Github_oauth.Other_token_error (_ : string)) | None
      } -> Unauthorized
;;

let not_written = function
  | Authz_write.Id_not_drawn (_ : Authz_id.error) | Authz_write.Body_not_built (_ : Authz_body.error) ->
    Internal_error
  | Authz_write.Commit_failed (_ : Authz_zone.error) -> Unavailable
;;

let login_failure refusal =
  match refusal with
  | Authz_login.Already_joined (_ : Authz_types.User_id.t) -> Already_joined
  | Authz_login.Admission_refused (_ : Authz_principal_state.refusal) ->
    if Authz_login.is_conflict refusal then Conflict else Forbidden
  | Authz_login.Not_invited
  | Authz_login.Disabled (_ : Authz_types.User_id.t)
  | Authz_login.Blocked (_ : Authz_types.User_id.t)
  | Authz_login.Invitation_unknown
  | Authz_login.Issuer_ended (_ : Authz_types.Invite_id.t) -> Forbidden
  | Authz_login.Uncertain | Authz_login.Not_bootstrapped -> Unavailable
  | Authz_login.Not_written error -> not_written error
;;

let login_refused ~provider refusal =
  Log.Auth.warn
    "login: the sign-in with %s was refused: %s"
    (provider_name provider)
    (Authz_login.refusal_label refusal);
  login_failure refusal
;;

let user_of = function
  | Authz_login.Signed_in user_id -> user_id
  | Authz_login.Admitted { user_id; role = _; previously_deleted = _ } -> user_id
;;

let ended_there = "the provider sent the person back with an error and no code"

let complete t login sealed ~state returned =
  match login with
  | Google_login { client; cache } ->
    let answer =
      match returned with
      | Code code -> Google_login_flow.Code code
      | Refused -> Google_login_flow.Refused
    in
    (match
       Google_login_flow.callback
         ~get:t.get
         ~post:t.post
         cache
         t.transactions
         t.zone
         client
         ~now:t.now
         ~draw:t.draw
         sealed
         ~state
         answer
     with
     | Ok { Google_login_flow.outcome; return_to; replaces } -> Ok (user_of outcome, return_to, replaces)
     | Error (Google_login_flow.Transaction_refused error) ->
       Error (not_finished ~provider:Google (T.open_error_to_string error))
     | Error Google_login_flow.Refused_at_google -> Error (not_finished ~provider:Google ended_there)
     | Error (Google_login_flow.Exchange_failed error) ->
       Log.Auth.warn "login: the exchange with Google failed: %s" (Oidc_google_exchange.error_to_string error);
       Error (google_failure error)
     | Error (Google_login_flow.Login_refused refusal) -> Error (login_refused ~provider:Google refusal))
  | Github_login client ->
    let answer =
      match returned with
      | Code code -> Github_login_flow.Code code
      | Refused -> Github_login_flow.Refused
    in
    (match
       Github_login_flow.callback
         ~get:t.get
         ~post:t.post
         t.transactions
         t.zone
         client
         ~now:t.now
         ~draw:t.draw
         sealed
         ~state
         answer
     with
     | Ok { Github_login_flow.outcome; return_to; replaces } -> Ok (user_of outcome, return_to, replaces)
     | Error (Github_login_flow.Transaction_refused error) ->
       Error (not_finished ~provider:Github (T.open_error_to_string error))
     | Error Github_login_flow.Refused_at_github -> Error (not_finished ~provider:Github ended_there)
     | Error (Github_login_flow.Exchange_failed error) ->
       Log.Auth.warn "login: the exchange with GitHub failed: %s" (Github_oauth.error_to_string error);
       Error (github_failure error)
     | Error (Github_login_flow.Login_refused refusal) -> Error (login_refused ~provider:Github refusal))
;;

(* The session that the start named is ended only while it still acts: one
   that was signed out, replaced or expired since the start needs no end, and
   the session record would refuse to end it again. The commit that issues
   the new session judges the record that ends this one, so this reads what
   the zone last published. *)
let still_acting t ~now_ms session_id =
  let sessions = (Authz_zone.snapshot t.zone).Authz_zone.state.Authz_state.sessions in
  match Authz_session_state.find_active sessions session_id ~now_ms with
  | Ok (_ : Authz_session_state.session) -> Some session_id
  | Error (Authz_session_state.Unknown | Authz_session_state.Ended | Authz_session_state.Expired) -> None
;;

let callback t provider ~transaction_cookie ~query =
  let completed =
    let* login = Option.to_result ~none:Not_found (configured t provider) in
    let* sealed, state, returned = read_callback ~transaction_cookie ~query in
    let* user_id, return_to, replaces = complete t login sealed ~state returned in
    let now_ms = ms_of (t.now ()) in
    let replaces = Option.bind replaces (still_acting t ~now_ms) in
    let* cookie =
      match Bs.issue t.zone ~user_id ~draw:t.draw ~replaces with
      | Ok cookie -> Ok cookie
      | Error (Authz_write.Commit_failed _) as first_err ->
        (* If the replaced session concurrently ended or expired between
           [still_acting] and [Bs.issue], retry without [replaces] so a
           redeemed one-time invitation still receives its session cookie. *)
        (match replaces with
         | Some old_sid when Option.is_none (still_acting t ~now_ms:(ms_of (t.now ())) old_sid) ->
           Bs.issue t.zone ~user_id ~draw:t.draw ~replaces:None
           |> Result.map_error not_written
         | Some _ | None -> Result.map_error not_written first_err)
      | Error (Authz_write.Id_not_drawn _ | Authz_write.Body_not_built _) as err ->
        Result.map_error not_written err
    in
    Ok (return_to, cookie)
  in
  let answer =
    match completed with
    | Error failure -> refused_page ~nonce:(Csp_nonce.draw ()) failure
    | Ok (return_to, cookie) -> completion_page ~nonce:(Csp_nonce.draw ()) ~return_to ~cookie
  in
  { answer with headers = answer.headers @ [ set_cookie Q.clear_transaction_cookie ] }
;;

(* ---- sign-out and session ---- *)

let session_refused refusal =
  let status = if Q.is_unauthenticated refusal then Unauthorized_401 else Forbidden_403 in
  let code =
    match refusal with
    | Q.Csrf_missing -> [ "code", `String "csrf_missing" ]
    | Q.Csrf_differs -> [ "code", `String "csrf_invalid" ]
    | Q.Not_a_session_cookie
    | Q.Session_refused _
    | Q.Query_credential
    | Q.Session_and_bearer
    | Q.Several_session_cookies
    | Q.Cross_origin
    | Q.Origin_missing -> []
  in
  json status (("error", `String (Q.refusal_to_string refusal)) :: code)
;;

(* A cookie that does not act is of no use to the browser. A refusal for the
   origin or the token keeps the cookie: a request that another page made
   must not sign the person out. *)
let clears_the_cookie = function
  | Q.Not_a_session_cookie | Q.Session_refused (_ : Bs.refusal) -> true
  | Q.Query_credential
  | Q.Session_and_bearer
  | Q.Several_session_cookies
  | Q.Cross_origin
  | Q.Origin_missing
  | Q.Csrf_missing
  | Q.Csrf_differs -> false
;;

let no_session = "no session cookie came with the request"

(* A zone that cannot be trusted says nothing of a session, so the cookie of
   the request is kept: the session may still act once the files are read
   again. *)
let logout t request =
  match Authz_zone.read t.zone with
  | Error uncertain -> zone_uncertain uncertain
  | Ok trusted ->
    (match Q.check trusted ~now_ms:(ms_of (t.now ())) request with
     | Error refusal ->
       let response = session_refused refusal in
       if clears_the_cookie refusal then clearing_the_session response else response
     | Ok Q.No_session -> unsigned no_session
     | Ok (Q.Session { cookie = _; signed_in = { Bs.user_id; session_id; expires_at_ms = _ } }) ->
       (match Bs.sign_out t.zone ~user_id session_id with
        | Ok () -> clearing_the_session no_content
        | Error error -> json_refused (not_written error) (Authz_write.error_to_string error)))
;;

let acting_in t request =
  match Authz_zone.read t.zone with
  | Error uncertain -> Error (zone_uncertain uncertain)
  | Ok trusted ->
    (match Q.check trusted ~now_ms:(ms_of (t.now ())) request with
     | Error refusal -> Error (session_refused refusal)
     | Ok Q.No_session -> Error (unsigned no_session)
     | Ok (Q.Session { cookie; signed_in }) -> Ok (trusted, cookie, signed_in))
;;

let acting t request =
  Result.map (fun ((_ : Authz_zone.trusted), cookie, signed_in) -> cookie, signed_in) (acting_in t request)
;;

(* A route answers what it reads in this state to the
   person of the session, with no commit to judge it again. The state is the
   one trusted snapshot that judged the session, so no second read of the zone
   can answer from a state that a restart would not confirm. *)
let acting_reading t request =
  Result.map
    (fun ((trusted : Authz_zone.trusted), (_ : Bs.Cookie.t), signed_in) ->
      signed_in, (trusted :> Authz_zone.snapshot).Authz_zone.state)
    (acting_in t request)
;;

let not_an_admin = "only an Admin reads this"

(* The role is read in the snapshot that judged the
   session, as the gate reads it in the snapshot that authenticated a
   credential. A wrong role here shows an installation to someone who is not
   an Admin. *)
let admin_reading_snapshot t request =
  match acting_in t request with
  | Error answer -> Error answer
  | Ok (trusted, (_ : Bs.Cookie.t), { Bs.user_id; session_id = _; expires_at_ms = _ }) ->
    let snapshot = (trusted :> Authz_zone.snapshot) in
    if Authz_principal_state.is_admin snapshot.Authz_zone.state.Authz_state.principals user_id
    then Ok snapshot
    else Error (json_refused Forbidden not_an_admin)
;;

let admin_reading t request =
  Result.map
    (fun (snapshot : Authz_zone.snapshot) -> snapshot.Authz_zone.state)
    (admin_reading_snapshot t request)
;;

let session t request =
  match acting t request with
  | Error answer -> answer
  | Ok (cookie, { Bs.user_id; session_id = _; expires_at_ms }) ->
    json
      Ok_200
      [ "user_id", `String (Authz_types.User_id.to_string user_id)
      ; "expires_at_ms", `Int expires_at_ms
      ; "csrf_token", `String (Bs.csrf_token cookie)
      ]
;;

(* ---- loopback local-operator login ---- *)

let local_login_path = "/api/v1/auth/local-login"
let local_login_links_path = "/api/v1/auth/local-login-links"
let local_link_page_path = "/auth/local"

let is_json_content_type = function
  | None -> false
  | Some raw ->
    let media_type =
      match String.index_opt raw ';' with
      | Some idx -> String.sub raw 0 idx
      | None -> raw
    in
    String.equal (String.lowercase_ascii (String.trim media_type)) "application/json"
;;

(* What a local-login is asked with: the key of the installation, or a code
   that [local_login_link] gave for that key (RFC sign-in-after-rbac 3.1). *)
type local_credential =
  | Key of string
  | Link of string

let one_string_member body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> None
  | `Assoc [ (name, `String value) ] ->
    (match String.trim value with
     | "" -> None
     | trimmed -> Some (name, trimmed))
  | _ -> None
;;

let key_of_local_login_body body =
  match one_string_member body with
  | Some ("key", key) -> Ok key
  | Some ((_ : string), (_ : string)) | None -> Error {|the body must be {"key": "..."}|}
;;

let local_credential_of_body body =
  match one_string_member body with
  | Some ("key", key) -> Ok (Key key)
  | Some ("link", code) -> Ok (Link code)
  | Some ((_ : string), (_ : string)) | None ->
    Error {|the body must be {"key": "..."} or {"link": "..."}|}
;;

let active_local_operator_admin (state : Authz_state.t) =
  match
    Authz_principal_state.find_identity
      state.Authz_state.principals
      Authz_external_identity.local_operator
  with
  | None -> None
  | Some user_id -> if Authz_state.acts_as_admin state user_id then Some user_id else None
;;

let local_operator_available t ~base_path =
  let state = (Authz_zone.snapshot t.zone).Authz_zone.state in
  Option.is_some (active_local_operator_admin state) && Authz_local_operator.has_key ~base_path
;;

let not_an_active_local_operator =
  "local operator principal is disabled, blocked, or no longer an Admin"
;;

let local_login_disabled = "local operator login is not enabled on this installation"

(* Both local routes take a request from this computer only, from no page of
   another origin, and with a JSON body. *)
let local_request ~is_loopback_peer ~origin ~content_type continue =
  if not is_loopback_peer
  then json_refused Forbidden "local operator login is only allowed from a loopback connection"
  else (
    match origin with
    | Q.Other_origin -> json_refused Forbidden "cross-origin local operator login is refused"
    | Q.Same_origin | Q.No_origin ->
      if not (is_json_content_type content_type)
      then json_refused Bad_request "Content-Type must be application/json"
      else continue ())
;;

let with_trusted_state t continue =
  match Authz_zone.read t.zone with
  | Error uncertain -> zone_uncertain uncertain
  | Ok trusted -> continue (trusted :> Authz_zone.snapshot).Authz_zone.state
;;

let key_refused = function
  | Authz_local_operator.Key_absent -> json_refused Not_found local_login_disabled
  | Authz_local_operator.Key_unreadable detail ->
    Log.Auth.warn "local-login: local operator key unreadable: %s" detail;
    json_refused Unavailable "local operator key cannot be read"
  | Authz_local_operator.Key_mismatch -> json_refused Unauthorized "invalid local operator key"
;;

let with_verified_key ~base_path candidate continue =
  match Authz_local_operator.verify_key ~base_path candidate with
  | Error error -> key_refused error
  | Ok () -> continue ()
;;

let with_stored_key ~base_path continue =
  match Authz_local_operator.read_key ~base_path with
  | Error error -> key_refused error
  | Ok key -> continue key
;;

let with_redeemed_link t ~links ~key code continue =
  match Local_login_link.redeem links ~now_ms:(ms_of (t.now ())) ~key code with
  | Local_login_link.Redeemed -> continue ()
  | Local_login_link.Expired ->
    json_refused Unauthorized "the sign-in link expired; run masc dashboard again"
  | Local_login_link.Key_replaced ->
    json_refused Unauthorized "the local key was replaced after this link was made; run masc dashboard again"
  | Local_login_link.Unknown ->
    json_refused Unauthorized "the sign-in link is unknown or was used already; run masc dashboard again"
;;

(* The session of the local operator, which [Set-Cookie] alone carries: the
   JSON names the person and the CSRF token, never the cookie. [admit] runs
   after the Admin and session-cookie checks, so a request those refuse keeps
   its link. A session that then fails to be written has spent it. *)
let issue_local_session t ~state ~session_cookie ~admit =
  match active_local_operator_admin state with
  | None -> json_refused Forbidden not_an_active_local_operator
  | Some user_id ->
    let now_ms = ms_of (t.now ()) in
    (match session_of_browser t ~now_ms session_cookie with
     | Error failure -> json_refused failure "several session cookies came with the request"
     | Ok replaces ->
       admit @@ fun () ->
       let replaces = Option.bind replaces (still_acting t ~now_ms) in
       let issued =
         match Bs.issue t.zone ~user_id ~draw:t.draw ~replaces with
         | Ok cookie -> Ok cookie
         | Error (Authz_write.Commit_failed _) as first_err ->
           (match replaces with
            | Some old_sid when Option.is_none (still_acting t ~now_ms:(ms_of (t.now ())) old_sid) ->
              Bs.issue t.zone ~user_id ~draw:t.draw ~replaces:None
            | Some _ | None -> first_err)
         | Error (Authz_write.Id_not_drawn _ | Authz_write.Body_not_built _) as err -> err
       in
       (match issued with
        | Error error -> json_refused (not_written error) (Authz_write.error_to_string error)
        | Ok cookie ->
          let expires_at_ms =
            let sessions = (Authz_zone.snapshot t.zone).Authz_zone.state.Authz_state.sessions in
            match Authz_session_state.find sessions (Bs.Cookie.session_id cookie) with
            | Some session -> session.Authz_session_state.issued_at_ms + Authz_session_state.lifetime_ms
            | None -> now_ms + Authz_session_state.lifetime_ms
          in
          json
            ~cookies:[ Q.set_session_cookie cookie ]
            Ok_200
            [ "user_id", `String (Authz_types.User_id.to_string user_id)
            ; "expires_at_ms", `Int expires_at_ms
            ; "csrf_token", `String (Bs.csrf_token cookie)
            ]))
;;

let local_login t ~links ~base_path ~is_loopback_peer ~origin ~content_type ~session_cookie ~body =
  local_request ~is_loopback_peer ~origin ~content_type (fun () ->
    match local_credential_of_body body with
    | Error detail -> json_refused Bad_request detail
    | Ok credential ->
      with_trusted_state t (fun state ->
        match credential with
        | Key candidate ->
          with_verified_key ~base_path candidate (fun () ->
            issue_local_session t ~state ~session_cookie ~admit:(fun issue -> issue ()))
        | Link code ->
          with_stored_key ~base_path (fun key ->
            issue_local_session t ~state ~session_cookie ~admit:(with_redeemed_link t ~links ~key code))))
;;

let local_login_link t ~links ~base_path ~is_loopback_peer ~origin ~content_type ~body =
  local_request ~is_loopback_peer ~origin ~content_type (fun () ->
    match key_of_local_login_body body with
    | Error detail -> json_refused Bad_request detail
    | Ok candidate ->
      with_trusted_state t (fun state ->
        with_verified_key ~base_path candidate (fun () ->
          match active_local_operator_admin state with
          | None -> json_refused Forbidden not_an_active_local_operator
          | Some (_ : Authz_types.User_id.t) ->
            let code = t.draw () in
            let expires_at_ms =
              Local_login_link.issue links ~now_ms:(ms_of (t.now ())) ~key:candidate code
            in
            json Ok_200 [ "code", `String code; "expires_at_ms", `Int expires_at_ms ])))
;;

let json status fields = json status fields

type expected_user =
  | No_expectation
  | Expected_user of Authz_types.User_id.t
  | Invalid_expectation

let expected_user_of_values = function
  | [] -> No_expectation
  | [ value ] ->
    (match Authz_types.User_id.of_string value with
     | Ok user_id -> Expected_user user_id
     | Error _ -> Invalid_expectation)
  | _ :: _ :: _ -> Invalid_expectation
;;

let require_expected_user expected user_id =
  match expected with
  | No_expectation -> Ok ()
  | Expected_user expected when Authz_types.User_id.equal expected user_id -> Ok ()
  | Expected_user _ | Invalid_expectation ->
    Error
      (json Forbidden_403
         [ "error", `String "The signed-in account differs from the account shown in the console." ])
;;
