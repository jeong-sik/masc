(* See the interface. *)

module R = Login_routes
module Q = Authz_browser_request
module Bs = Authz_browser_session
module S = Authz_state
module T = Oidc_login_transaction
module Flow = Slack_link_flow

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

(* Why a request is not answered as asked. A page gives one sentence for
   it, and a JSON answer its status. *)
type failure =
  | Bad_request
  | Not_finished  (** The transaction, Slack, or the code did not prove an account. *)
  | Signed_out  (** The session that started the link does not act any more. *)
  | Another_person
  | Not_allowed
  | Not_configured
  | Not_found
  | Already_linked
  | Internal_error
  | Bad_gateway
  | Unavailable

let failure_status = function
  | Bad_request -> R.Bad_request_400
  | Not_finished | Signed_out -> R.Unauthorized_401
  | Another_person | Not_allowed -> R.Forbidden_403
  | Not_configured | Not_found -> R.Not_found_404
  | Already_linked -> R.Conflict_409
  | Internal_error -> R.Internal_error_500
  | Bad_gateway -> R.Bad_gateway_502
  | Unavailable -> R.Service_unavailable_503
;;

let failure_sentence = function
  | Bad_request -> "Slack에서 돌아온 요청을 읽을 수 없어요."
  | Not_finished -> "Slack 계정 연결이 끝나지 않았어요. 처음부터 다시 해 주세요."
  | Signed_out -> "연결을 시작한 로그인이 끝났어요. 다시 로그인한 뒤 처음부터 해 주세요."
  | Another_person -> "연결을 시작한 사람과 지금 로그인한 사람이 달라요."
  | Not_allowed -> "이 계정은 Slack 계정을 연결할 수 없어요."
  | Not_configured -> "이 서버에는 Slack 연결이 설정되어 있지 않아요."
  | Not_found -> "이 연결은 없어요."
  | Already_linked -> "이 Slack 계정은 이미 연결되어 있어요. 연결을 끊은 뒤에 다시 연결할 수 있어요."
  | Internal_error -> "서버가 연결을 마치지 못했어요."
  | Bad_gateway -> "Slack이 예상과 다르게 답했어요. 다시 해 주세요."
  | Unavailable -> "지금은 서버가 연결을 받을 수 없어요. 잠시 뒤에 다시 해 주세요."
;;

(* ---- what the zone says of a link record ---- *)

(* The person of the session writes a record about their own link, so the
   state refuses it for these reasons. The link of another person gets the
   answer of an id that names nothing. The last four mean a bug: the route
   links for the session's own human principal, with an id it drew. *)
let link_refusal_failure : Authz_slack_link_state.refusal -> failure = function
  | Authz_slack_link_state.Account_already_linked (_ : Authz_types.Slack_link_id.t) -> Already_linked
  | Authz_slack_link_state.User_not_active (_ : Authz_types.User_id.t) -> Not_allowed
  | Authz_slack_link_state.Not_linked (_ : Authz_types.Slack_link_id.t)
  | Authz_slack_link_state.Not_the_owner (_ : Authz_types.Slack_link_id.t) -> Not_found
  | Authz_slack_link_state.Link_id_used (_ : Authz_types.Slack_link_id.t)
  | Authz_slack_link_state.Linked_for_another _
  | Authz_slack_link_state.Not_a_human (_ : Authz_types.Principal.t)
  | Authz_slack_link_state.Not_a_link_author (_ : Authz_records.Author.t) -> Internal_error
;;

(* Only the link itself, the author, and the mode can refuse a link record;
   the other refusals are of other kinds of record. *)
let state_failure = function
  | S.Slack_link refusal -> link_refusal_failure refusal
  | S.Author_inactive (_ : Authz_types.User_id.t) | S.Revocation_pending (_ : Authz_records.Subject.t) ->
    Not_allowed
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) -> Unavailable
  | S.Slack_link_unreadable _
  | S.Pat_unreadable _
  | S.Pat _
  | S.Registration_unreadable _
  | S.Registration _
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Invite_unreadable _
  | S.Invite _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Admin_assignment _
  | S.Admin_grant _
  | S.Principal_unreadable _
  | S.Principal_event _
  | S.Kind_not_read _
  | S.Admission_behind_log _
  | S.Closes_without_reduction
  | S.Closes_not_held _
  | S.Cancel_unreadable _
  | S.Canceller_is_not_an_admin _
  | S.Cancel_not_held _
  | S.Cancel_subject_differs _
  | S.Canceller_owns_the_subject _
  | S.Cancel_owner_unknown _
  | S.Session_unreadable _
  | S.Session _
  | S.Service_credential_unreadable _
  | S.Service_credential _
  | S.Player_credential_unreadable _
  | S.Player_credential _
  | S.Provider_account_unreadable _
  | S.Provider_account _
  | S.Runtime_unreadable _
  | S.Runtime _
  | S.Runtime_grant_unreadable _
  | S.Runtime_grant _
  | S.Permission_revocation_unreadable _
  | S.Permission_revocation _
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Purge _
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _ -> Internal_error
;;

let link_error_failure = function
  | Authz_slack_link.Commit_failed (Authz_zone.Refused refusal) -> state_failure refusal
  | Authz_slack_link.Id_not_drawn (_ : Authz_id.error)
  | Authz_slack_link.Body_not_built (_ : Authz_body.error)
  | Authz_slack_link.Commit_failed (Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _) ->
    Internal_error
  | Authz_slack_link.Commit_failed
      ( Authz_zone.Store_stopped _
      | Authz_zone.Log_stopped _
      | Authz_zone.Uncertain _
      | Authz_zone.Store_holds_no_answer
      | Authz_zone.Store_entry_refused _
      | Authz_zone.Abort_not_confirmed _
      | Authz_zone.Settlement_not_written _
      | Authz_zone.Intent_not_written _
      | Authz_zone.Record_not_appended _
      | Authz_zone.Answer_not_written _ ) -> Unavailable
;;

(* ---- answers ---- *)

let no_store = "cache-control", "no-store"
let html_type = "content-type", "text/html; charset=utf-8"

(* The callback URL carries the code and the state; no page of these routes
   sends a Referer. *)
let no_referrer = "referrer-policy", "no-referrer"
let refused status text = R.json status [ "error", `String text ]
let json_failure failure = refused (failure_status failure) (failure_sentence failure)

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

let card parts =
  String.concat
    "\n"
    ([ "<main>"; "<div class=\"narrow\">"; "<div class=\"card\">" ] @ parts @ [ "</div>"; "</div>"; "</main>" ])
;;

let html ~status ~nonce ~policy ~title body =
  { R.status
  ; headers = [ html_type; no_referrer ] @ Csp_nonce.html_headers ~policy
  ; body = Account_page.document ~nonce ~title body
  }
;;

let formless_policy ~nonce ~script =
  Printf.sprintf
    "default-src 'none';%s %s; %s"
    (if script then Printf.sprintf " script-src %s;" (Csp_nonce.source nonce) else "")
    (Account_page.style_source ~nonce)
    Account_page.formless_limits
;;

let refused_page failure =
  let nonce = Csp_nonce.draw () in
  html
    ~status:(failure_status failure)
    ~nonce
    ~policy:(formless_policy ~nonce ~script:false)
    ~title:"Slack 계정 연결 실패"
    (card
       [ "<h1>Slack 계정을 연결하지 못했어요</h1>"
       ; "<p>" ^ failure_sentence failure ^ "</p>"
       ; Printf.sprintf "<p><a class=\"button primary block\" href=\"%s\">Slack 연결 화면으로</a></p>" page_path
       ; "<ul class=\"notes\">"
       ; "<li>계속 안 되면 이 서버를 운영하는 사람에게 알려 주세요.</li>"
       ; "</ul>"
       ])
;;

(* The script reads the path from the link, so no request data is in the
   script, and a browser without scripts follows the link. *)
let linked_page ~return_to =
  let nonce = Csp_nonce.draw () in
  html
    ~status:R.Ok_200
    ~nonce
    ~policy:(formless_policy ~nonce ~script:true)
    ~title:"Slack 계정 연결 완료"
    (card
       [ "<h1>Slack 계정을 연결했어요</h1>"
       ; "<p>곧 이동해요. 이동하지 않으면 아래 단추를 눌러 주세요.</p>"
       ; Printf.sprintf
           "<p><a id=\"next\" class=\"button primary block\" href=\"%s\">계속하기</a></p>"
           (escape (T.Local_path.to_string return_to))
       ]
     ^ Printf.sprintf
         "\n<script %s>location.replace(document.getElementById(\"next\").getAttribute(\"href\"));</script>"
         (Csp_nonce.attribute nonce))
;;

(* ---- the page ---- *)

(* The page reads the session first. A browser that has none goes to the
   sign-in with a return path back here, and comes back after it. A browser
   with one lists its links. The start answers the address of Slack, and the
   page goes there itself. *)
let page_script =
  Printf.sprintf
    {|const csrfHeader = "%s";
const team = new URLSearchParams(location.search).get("%s");
const here = location.pathname + location.search;
const status = document.getElementById("status");
const list = document.getElementById("links");
const connect = document.getElementById("connect");
let csrf = "";
async function readSession() {
  try {
    const answer = await fetch("/auth/session");
    if (answer.status !== 200) return { status: answer.status };
    const session = await answer.json();
    return typeof session.csrf_token === "string"
      ? { status: 200, csrf: session.csrf_token }
      : { status: 0 };
  } catch {
    return { status: 0 };
  }
}
function post(path, body) {
  return fetch(path, {
    method: "POST",
    headers: { "content-type": "application/json", [csrfHeader]: csrf },
    body: JSON.stringify(body),
  }).catch(() => null);
}
function row(link) {
  const item = document.createElement("li");
  const text = document.createElement("span");
  text.textContent = "워크스페이스 " + link.team_id + " · 사용자 " + link.slack_user_id + " ";
  const remove = document.createElement("button");
  remove.type = "button";
  remove.textContent = "연결 끊기";
  remove.addEventListener("click", async () => {
    remove.disabled = true;
    const answer = await post("%s", { %s: link.link_id });
    if (answer && answer.status === 204) {
      load();
      return;
    }
    remove.disabled = false;
    status.textContent = "연결을 끊지 못했어요. 잠시 뒤에 다시 눌러 주세요.";
  });
  item.append(text, remove);
  return item;
}
async function load() {
  const session = await readSession();
  if (session.status === 401) {
    location.replace("/?return_to=" + encodeURIComponent(here));
    return;
  }
  if (session.status !== 200) {
    status.textContent = "로그인 상태를 확인하지 못했어요. 잠시 뒤에 다시 열어 주세요.";
    return;
  }
  csrf = session.csrf;
  const answer = await fetch("%s").catch(() => null);
  if (!answer || answer.status !== 200) {
    status.textContent = "연결된 Slack 계정을 읽지 못했어요. 잠시 뒤에 다시 열어 주세요.";
    return;
  }
  const body = await answer.json();
  list.replaceChildren(...body.slack_links.map(row));
  document.getElementById("none").hidden = body.slack_links.length > 0;
  connect.hidden = !body.connect;
  status.textContent = body.connect ? "" : "이 서버에는 Slack 연결이 설정되어 있지 않아요.";
}
connect.addEventListener("click", async () => {
  connect.disabled = true;
  const answer = await post("%s", team ? { %s: team } : {});
  if (answer && answer.status === 200) {
    const body = await answer.json();
    if (typeof body.authorization_url === "string") {
      location.assign(body.authorization_url);
      return;
    }
  }
  connect.disabled = false;
  status.textContent = "Slack 연결을 시작하지 못했어요. 잠시 뒤에 다시 눌러 주세요.";
});
load();|}
    Q.csrf_header
    team_member
    unlink_path
    link_id_member
    links_path
    start_path
    team_member
;;

(* Under no-referrer a browser may send "Origin: null" with a request that
   changes something, which the session routes refuse; same-origin keeps the
   origin and sends no Referer to Slack. *)
let page ~nonce =
  { R.status = R.Ok_200
  ; headers =
      [ html_type; "referrer-policy", "same-origin" ]
      @ Csp_nonce.html_headers
          ~policy:
            (Printf.sprintf
               "default-src 'none'; script-src %s; %s; connect-src 'self'; %s"
               (Csp_nonce.source nonce)
               (Account_page.style_source ~nonce)
               Account_page.formless_limits)
  ; body =
      Account_page.document
        ~nonce
        ~title:"Slack 계정 연결"
        (String.concat
           "\n"
           [ card
               [ "<h1>Slack 계정 연결</h1>"
               ; "<p>Slack 계정을 내 계정에 연결하면, Slack에서 Keeper에게 말을 걸 때 내 계정으로 답해요.</p>"
               ; "<p id=\"none\" class=\"hint\">연결된 Slack 계정이 없어요.</p>"
               ; "<ul id=\"links\" class=\"notes\"></ul>"
               ; "<p><button id=\"connect\" type=\"button\" class=\"primary block\" hidden>Slack 계정 연결하기</button></p>"
               ; "<p id=\"status\" class=\"hint\" role=\"status\"></p>"
               ]
           ; Printf.sprintf "<script %s>%s</script>" (Csp_nonce.attribute nonce) page_script
           ])
  }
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
  | None -> json_failure Not_configured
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
  | _ :: _ :: _ -> Error Bad_request
;;

let read_callback ~transaction_cookie ~query =
  let* sealed = Option.to_result ~none:Not_finished (Option.bind transaction_cookie T.Sealed.of_string) in
  let* state = single query "state" in
  let* state = Option.to_result ~none:Bad_request state in
  let* code = single query "code" in
  let* error = single query "error" in
  match code, error with
  | Some code, None -> Ok (sealed, state, Flow.Code code)
  | None, Some (_ : string) -> Ok (sealed, state, Flow.Refused)
  | None, None | Some _, Some _ -> Error Bad_request
;;

(* The person of a session cookie that came with the callback and acts.
   Slack sends the browser back cross-site, so a browser that keeps
   [SameSite=Strict] sends none. Several cookies name no one person. *)
let browser_person (login : R.t) ~now_ms = function
  | Q.No_cookie | Q.Several_cookies -> None
  | Q.One_cookie value ->
    Option.bind (Bs.Cookie.of_value value) (fun cookie ->
      match Authz_zone.read login.R.zone with
      | Error (_ : Authz_zone.uncertain) -> None
      | Ok trusted ->
        (match Bs.authenticate trusted ~now_ms cookie with
         | Ok { Bs.user_id; session_id = _; expires_at_ms = _ } -> Some user_id
         | Error (_ : Bs.refusal) -> None))
;;

let unbound_failure : Flow.unbound -> failure = function
  | Flow.Session_inactive (_ : Authz_session_state.inactive)
  | Flow.Session_revocation_pending
  | Flow.Person_inactive
  | Flow.Person_revocation_pending -> Signed_out
  | Flow.Session_of_another | Flow.Browser_of_another (_ : Authz_types.User_id.t) -> Another_person
;;

let exchange_failure : Oidc_slack_exchange.error -> failure = function
  | Oidc_slack_exchange.Token_unavailable (_ : string)
  | Oidc_slack_exchange.Token_answer_malformed
  | Oidc_slack_exchange.Keys_unavailable (_ : string) -> Bad_gateway
  | Oidc_slack_exchange.Token_refused { status = _; error = _ }
  | Oidc_slack_exchange.Identity_refused (_ : Oidc_slack.error) -> Not_finished
;;

(* The page tells the person one sentence per failure; the server log is
   where the operator reads which refusal it was. *)
let callback_failure error =
  Log.Auth.warn "slack link: the link was refused: %s" (Flow.callback_error_to_string error);
  match error with
  | Flow.Transaction_refused (_ : T.open_error) | Flow.Refused_at_slack -> Not_finished
  | Flow.Zone_uncertain (_ : Authz_zone.uncertain) -> Unavailable
  | Flow.Not_bound unbound -> unbound_failure unbound
  | Flow.Exchange_failed error -> exchange_failure error
  | Flow.Link_refused error -> link_error_failure error
;;

let callback t ~transaction_cookie ~session_cookie ~query =
  let completed =
    let* { client; cache } = Option.to_result ~none:Not_configured t.slack in
    let* sealed, state, answer = read_callback ~transaction_cookie ~query in
    let login = t.login in
    let browser = browser_person login ~now_ms:(R.ms_of (login.R.now ())) session_cookie in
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
    | Error failure -> refused_page failure
    | Ok { Flow.link_id = _; person = _; return_to } -> linked_page ~return_to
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
          (match link_error_failure error with
           | Not_found ->
             refused
               R.Not_found_404
               ("this person has no Slack link " ^ Authz_types.Slack_link_id.to_string link_id)
           | ( Bad_request
             | Not_finished
             | Signed_out
             | Another_person
             | Not_allowed
             | Not_configured
             | Already_linked
             | Internal_error
             | Bad_gateway
             | Unavailable ) as failure ->
             refused (failure_status failure) (Authz_slack_link.error_to_string error))))
;;
