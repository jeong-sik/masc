(* See the interface. *)

open Authz_types
module R = Login_routes

let github_authorize_origin = "https://github.com"
let google_authorize_origin = "https://accounts.google.com"

(* The start of a login answers a 303 to GitHub (or Google when configured),
   and a browser checks [form-action] on that redirect too. *)
let policy ?(google = false) ~nonce () =
  let form_origins =
    if google
    then github_authorize_origin ^ " " ^ google_authorize_origin
    else github_authorize_origin
  in
  Printf.sprintf
    "default-src 'none'; script-src %s; %s; connect-src 'self'; form-action 'self' %s; \
     base-uri 'none'; frame-ancestors 'none'"
    (Csp_nonce.source nonce)
    (Account_page.style_source ~nonce)
    form_origins
;;

(* Under no-referrer a browser sends "Origin: null" with a form POST (Fetch,
   "append a request Origin header"), and the start route refuses a null
   origin; Chromium 148 did so on 2026-11-08. same-origin keeps the origin on
   the form and still sends no Referer to GitHub. *)
let referrer_policy = "referrer-policy", "same-origin"

let page ?(google = false) ~nonce ~title ~body ~script () =
  { R.status = R.Ok_200
  ; headers =
      [ "content-type", "text/html; charset=utf-8"; referrer_policy ]
      @ Csp_nonce.html_headers ~policy:(policy ~google ~nonce ())
  ; body =
      Account_page.document
        ~nonce
        ~title
        (String.concat
           "\n"
           [ "<main>"
           ; body
           ; "</main>"
           ; Printf.sprintf "<script %s>%s</script>" (Csp_nonce.attribute nonce) script
           ])
  ; refusal = None
  }
;;

(* The form is the same whether the server has a GitHub login client or
   not, so the scripts of the pages find its elements either way. Without a
   client the start is a 404, and the button cannot be pressed. *)
let no_github_login =
  "이 서버에는 GitHub 로그인이 설정되어 있지 않습니다. 이 서버 운영자에게 알려 주세요."
;;

let escape_html text =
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

(* Strictly validate relative return_to paths via [Oidc_login_transaction.Local_path]
   (starts with "/", never "//", no scheme or backslash). The dashboard account
   screen ["/dashboard#/account"] maps to [Account_page.console_path], which passes
   [Local_path] validation on [/auth/*/start] and 303-redirects to ["/dashboard#/account"]. *)
let resolve_return_to = function
  | None -> Account_page.console_path
  | Some raw ->
    if String.equal raw Dashboard_link.(path Account)
    then Account_page.console_path
    else (
      match Oidc_login_transaction.Local_path.of_string raw with
      | Some path -> Oidc_login_transaction.Local_path.to_string path
      | None -> Account_page.console_path)
;;

let transport_callout = function
  | Authz_browser_request.Https_secure_cookies -> []
  | Authz_browser_request.Loopback_http_cookies as status ->
    (match Authz_browser_request.cookie_transport_warning status with
     | None -> []
     | Some warning ->
       [ Printf.sprintf
           "<p id=\"transport-note\" class=\"callout\" role=\"note\" data-cookie-transport=\"%s\">%s</p>"
           (Authz_browser_request.cookie_transport_code status)
           (escape_html warning)
       ])
  | Authz_browser_request.Non_https_cookies_dropped as status ->
    (match Authz_browser_request.cookie_transport_warning status with
     | None -> []
     | Some warning ->
       [ Printf.sprintf
           "<p id=\"transport-note\" class=\"callout\" role=\"alert\" data-cookie-transport=\"%s\">%s</p>"
           (Authz_browser_request.cookie_transport_code status)
           (escape_html warning)
       ])
;;

(* [label] is what the button says: each page names what the login does
   there. *)
let start_form ~invite ~github ~return_to ~label =
  String.concat
    "\n"
    [ "<form method=\"post\" action=\"/auth/github/start\">"
    ; (if invite then "<input type=\"hidden\" id=\"invite\" name=\"invite\">" else "")
    ; Printf.sprintf
        "<input type=\"hidden\" id=\"return-to\" name=\"return_to\" value=\"%s\">"
        (escape_html return_to)
    ; Printf.sprintf
        "<button id=\"go\" class=\"primary block\"%s>%s</button>"
        (if github then "" else " disabled aria-describedby=\"go-note\"")
        label
    ; "</form>"
    ; (if github then "" else "<p id=\"go-note\" class=\"callout\">" ^ no_github_login ^ "</p>")
    ]
;;

let google_start_form ~invite ~google ~return_to ~label =
  if not google
  then ""
  else
    String.concat
      "\n"
      [ "<form method=\"post\" action=\"/auth/oidc/start\">"
      ; (if invite then "<input type=\"hidden\" id=\"google-invite\" name=\"invite\">" else "")
      ; Printf.sprintf
          "<input type=\"hidden\" name=\"return_to\" value=\"%s\">"
          (escape_html return_to)
      ; Printf.sprintf "<button id=\"google-go\" class=\"button block\">%s</button>" label
      ; "</form>"
      ]
;;

(* The script takes the token from the fragment and drops the fragment from
   the address bar, so the token is in no request line, and the entry of the
   tab's history that the page read it in keeps the address without it. The
   list of visited pages of the browser keeps the address as it was opened,
   and a page cannot take it out of there. An address with no token cannot
   start a login that takes an invitation, so the page shows how to open the
   invitation again in place of the form.

   A link that is opened in a tab that already shows this page changes only
   the fragment, and a browser does not load the document again for that. The
   page then turns its button off, hides its form, says that it loads the new
   link, and loads itself again. So the form of the link before cannot be sent
   while the server answers, by a pointer or by a key on a button that kept
   the focus. When the answer is this page, it reads the new link; any other
   answer, such as a 503, leaves the link in the address bar. A load that is
   stopped before the answer leaves the page saying that it loads, with a word
   on how to load it again. *)
let invite_script =
  {|const token = location.hash.slice(1);
history.replaceState(null, "", location.pathname);
addEventListener("hashchange", () => {
  document.getElementById("go").disabled = true;
  const googleGo = document.getElementById("google-go");
  if (googleGo) googleGo.disabled = true;
  document.getElementById("accept").hidden = true;
  document.getElementById("note").textContent =
    "새 초대 링크를 불러오고 있습니다. 화면이 바뀌지 않으면 새로고침해 주세요.";
  location.reload();
});
document.getElementById("invite").value = token;
const googleInvite = document.getElementById("google-invite");
if (googleInvite) googleInvite.value = token;
if (token === "") {
  document.title = "이 주소에는 초대 정보가 없습니다";
  document.getElementById("title").textContent = document.title;
  document.getElementById("note").textContent =
    "받은 초대 링크 전체를 그대로 다시 열어 주세요. 주소 끝의 # 뒤 글자까지 있어야 합니다.";
  document.getElementById("accept").hidden = true;
  document.getElementById("back").hidden = false;
}|}
;;

let invite_page ?return_to ?(cookie_transport = Authz_browser_request.Https_secure_cookies)
    ~google ~nonce ~github () =
  let return_to = resolve_return_to return_to in
  page
    ~google
    ~nonce
    ~title:"MASC 초대"
    ~body:
      (String.concat
         "\n"
         ([ "<div class=\"narrow\">"
          ; "<div class=\"card\">"
          ; "<h1 id=\"title\">초대를 받았습니다</h1>"
          ; "<p id=\"note\">계정으로 로그인하면 초대를 수락하고 이 서버를 사용할 수 있습니다.</p>"
          ; "<div id=\"accept\">"
          ; start_form ~invite:true ~github ~return_to ~label:"GitHub로 로그인하고 수락하기"
          ]
          @ (if google
             then
               [ google_start_form
                   ~invite:true
                   ~google
                   ~return_to
                   ~label:"Google로 로그인하고 수락하기"
               ]
             else [])
          @ transport_callout cookie_transport
          @ [ "<ul class=\"notes\">"
            ; "<li>초대 링크는 한 번만 사용할 수 있습니다.</li>"
            ; "<li>기한이 지나면 사용할 수 없습니다.</li>"
            ; "</ul>"
            ; "</div>"
            ; "<p id=\"back\" hidden><a class=\"button block\" href=\"/\">로그인 화면으로</a></p>"
            ; "</div>"
            ; "</div>"
            ]))
    ~script:invite_script
    ()
;;

(* The subscription connect route of the server, which the preview serves
   for a person (plan D1-4). *)
let connect_path = "/api/v1/setup/accounts/login"
let connect_prefix = connect_path ^ "/"
let verify_path = Runtime_verification_account.path

(* The session routes answer one of three things: a session (200), no
   session (401), and anything else, which leaves that unknown. The page shows
   the sign-in until it knows where the person goes, so a browser that runs no
   script can still sign in; a signed-in person sees it meanwhile, while the
   page reads the session and asks for the console. Once the answers come, the
   sign-in is shown for a 401 alone: shown for a server that cannot tell, it
   would say to a signed-in person that the session is over.

   A session goes on to the console of the person, the address the form
   returns to, and the page takes itself out of the history of the tab, so
   Back does not come here again. It asks for the console first. A server
   that cannot give the console answers it with a page that links back here
   (a 503 when the dashboard bundle cannot be read), and the two would send
   the person to each other. The page then stays and says so, and offers the
   sign-out that only the console has.

   The server refuses a sign-out whose token is not the one of the session,
   which is what the page holds when another tab signed in. After a refusal
   the page reads the session again, as the console does: a session that
   ended leaves the person out, a session of another person loads the page
   again for that person, and a token of the same person that changed is sent
   once more. *)
let home_script =
  Printf.sprintf
    {|const views = ["signin", "unread", "stuck"].map((id) => document.getElementById(id));
const consolePath = document.getElementById("return-to").value;
const leave = document.getElementById("leave");
const leaveNote = document.getElementById("leave-note");
let csrf = "";
let user = "";
let leaving = false;
function only(id) {
  for (const view of views) view.hidden = view.id !== id;
}
async function readSession() {
  try {
    const answer = await fetch("/auth/session");
    if (answer.status !== 200) return { status: answer.status };
    const session = await answer.json();
    return typeof session.csrf_token === "string" && typeof session.user_id === "string"
      ? { status: 200, csrf: session.csrf_token, user: session.user_id }
      : { status: 0 };
  } catch {
    return { status: 0 };
  }
}
const signOut = (token) =>
  fetch("/auth/logout", { method: "POST", headers: { "%s": token } }).then((answer) => answer.status, () => 0);
const out = (status) => status === 204 || status === 401;
async function show() {
  const session = await readSession();
  if (session.status !== 200) {
    only(session.status === 401 ? "signin" : "unread");
    return;
  }
  const opened = await fetch(consolePath).then((answer) => answer.status, () => 0);
  if (opened === 200) {
    location.replace(consolePath);
    return;
  }
  csrf = session.csrf;
  user = session.user;
  only("stuck");
}
leave.addEventListener("click", async () => {
  if (leaving) return;
  leaving = true;
  leave.setAttribute("aria-disabled", "true");
  leaveNote.textContent = "";
  let status = await signOut(csrf);
  if (!out(status)) {
    const now = await readSession();
    if (now.status === 401 || (now.status === 200 && now.user !== user)) {
      location.reload();
      return;
    }
    if (now.status === 200 && now.csrf !== csrf) {
      csrf = now.csrf;
      status = await signOut(csrf);
    }
  }
  if (out(status)) {
    location.reload();
    return;
  }
  leaving = false;
  leave.removeAttribute("aria-disabled");
  leaveNote.textContent = "로그아웃하지 못했습니다. 잠시 뒤에 다시 눌러 주세요.";
});
show();|}
    Authz_browser_request.csrf_header
;;

(* The person who started the server, on its computer, signs in with the
   key of the installation, which a browser cannot read: the command turns it
   into a link (RFC sign-in-after-rbac 3.2). *)
let local_operator_card =
  [ "<div class=\"card\">"
  ; "<h1>이 컴퓨터에서 로그인</h1>"
  ; "<p>이 서버를 실행한 사용자라면 터미널에서 아래 명령을 실행해 주세요. 로그인된 대시보드가 브라우저에 열립니다.</p>"
  ; "<pre><code>masc dashboard</code></pre>"
  ; Printf.sprintf
      "<p class=\"hint\">명령을 쓸 수 없으면 <a href=\"%s\">대시보드의 계정 화면</a>에 작업 공간의 <code>.masc/auth/local-operator.key</code> 파일 내용을 붙여 넣어도 됩니다.</p>"
      Dashboard_link.(path Account)
  ; "</div>"
  ]
;;

(* The script reads where a session goes from this field, which the GitHub
   form carries when the page has one. *)
let return_to_input return_to =
  Printf.sprintf
    "<input type=\"hidden\" id=\"return-to\" name=\"return_to\" value=\"%s\">"
    (escape_html return_to)
;;

let home_page ?return_to ?(cookie_transport = Authz_browser_request.Https_secure_cookies)
    ~local_operator ~google ~nonce ~github () =
  let return_to = resolve_return_to return_to in
  (* A server with no login client of its own still has the local operator:
     the page then offers that path alone, and does not send the person to
     an operator who is the person. *)
  let people_sign_in = github || google || not local_operator in
  let people_card =
    if not people_sign_in
    then [ return_to_input return_to ]
    else
      [ "<div class=\"card\">"
      ; "<h1>로그인</h1>"
      ; "<p>초대받은 계정으로 로그인하면 구독을 연결하고 개인 Keeper를 만들 수 있습니다.</p>"
      ; start_form ~invite:false ~github ~return_to ~label:"GitHub로 계속하기"
      ]
      @ (if google
         then [ google_start_form ~invite:false ~google ~return_to ~label:"Google로 계속하기" ]
         else [])
      @ [ "</div>" ]
  in
  page
    ~google
    ~nonce
    ~title:"MASC 계정"
    ~body:
      (String.concat
         "\n"
         ([ "<div id=\"signin\" class=\"narrow\">" ]
          @ (if local_operator then local_operator_card else [])
          @ people_card
          @ transport_callout cookie_transport
          @ (if people_sign_in
             then
               [ "<p class=\"hint center\">초대 링크를 받았다면 그 링크를 먼저 열어 주세요. 초대는 이 서버 운영자에게 요청할 수 있습니다.</p>" ]
             else [])
          @ [ "</div>"
              (* The two views below are shown in place of the sign-in, so each
                 is an alert: a screen reader says it as it appears. This one is
                 for session routes that did not say whether a session is
                 open. *)
            ; "<div id=\"unread\" class=\"narrow\" role=\"alert\" hidden>"
            ; "<div class=\"card\">"
            ; "<h1>로그인 상태를 확인하지 못했습니다</h1>"
            ; "<p>서버가 지금 로그인 상태를 알려 주지 못합니다. 로그인은 유지되고 있을 수 있습니다. 잠시 뒤에 다시 열어 주세요.</p>"
            ; "<p><a class=\"button block\" href=\"/\">다시 열기</a></p>"
            ; "</div>"
            ; "<p class=\"hint center\">계속 이러면 이 서버 운영자에게 알려 주세요.</p>"
            ; "</div>"
              (* For a session whose console the server cannot give now. *)
            ; "<div id=\"stuck\" class=\"narrow\" role=\"alert\" hidden>"
            ; "<div class=\"card\">"
            ; "<h1>지금은 내 계정 화면을 열 수 없습니다</h1>"
            ; "<p>로그인은 되어 있습니다. 서버가 지금 이 화면을 보여 주지 못합니다. 잠시 뒤에 다시 열어 주세요.</p>"
            ; "<p><a class=\"button primary block\" href=\"/\">다시 열기</a></p>"
            ; "<p><button id=\"leave\" type=\"button\" class=\"block\">로그아웃</button></p>"
            ; "<p id=\"leave-note\" class=\"hint\" role=\"status\"></p>"
            ; "</div>"
            ; "<p class=\"hint center\">계속 이러면 이 서버 운영자에게 알려 주세요.</p>"
            ; "</div>"
            ]))
    ~script:home_script
    ()
;;

(* [/auth/local?page=<page>#<code>]: the page of the link that
   [masc dashboard] opens (RFC sign-in-after-rbac 3.1). The code stays in the
   fragment, which the browser does not send, and leaves the address before
   the page sends it to the sign-in. A signed-in browser goes on to the
   dashboard page the link names. *)
let local_link_script page =
  Printf.sprintf
    {|const code = location.hash.slice(1);
history.replaceState(null, "", location.pathname);
function fail(text) {
  document.title = "로그인하지 못했습니다";
  document.getElementById("title").textContent = document.title;
  document.getElementById("note").textContent = text;
  document.getElementById("again").hidden = false;
}
const rerun = "터미널에서 masc dashboard를 다시 실행해 주세요.";
if (code === "") {
  fail("주소에 로그인 코드가 없습니다. " + rerun);
} else {
  fetch("%s", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ link: code }),
  }).then((answer) => {
    if (answer.status === 200) {
      fetch("/auth/session").then((session) => {
        if (session.status === 200) {
          location.replace(%s);
        } else {
          fail("로그인은 되었지만 브라우저가 로그인 쿠키를 저장하지 않았습니다. Safari는 http 주소에서 이 쿠키를 버립니다. 링크를 Chrome이나 Firefox로 열고 " + rerun);
        }
      }, () => fail("서버에 연결하지 못했습니다. " + rerun));
    } else if (answer.status === 401) {
      fail("링크가 만료되었거나 이미 사용되었습니다. 링크는 한 번만, 2분 안에 사용할 수 있습니다. " + rerun);
    } else if (answer.status === 403) {
      fail("서버가 이 로그인을 거절했습니다. 링크는 서버를 실행한 컴퓨터의 브라우저에서 127.0.0.1이나 localhost 주소로만 열립니다. 그 컴퓨터에서 열었다면 로컬 운영자 계정이 꺼져 있거나 더 이상 Admin이 아닙니다.");
    } else if (answer.status === 404) {
      fail("이 서버에는 로컬 운영자 로그인이 꺼져 있습니다. 작업 공간의 .masc/auth/local-operator.key가 있는지 확인해 주세요.");
    } else {
      fail("서버가 지금 로그인을 받을 수 없습니다. 잠시 뒤에 " + rerun);
    }
  }, () => fail("서버에 연결하지 못했습니다. 서버가 켜져 있는지 확인하고 " + rerun));
}|}
    Login_routes.local_login_path
    (Yojson.Safe.to_string (`String (Dashboard_page.path page)))
;;

let local_link_page
      ?(cookie_transport = Authz_browser_request.Https_secure_cookies)
      ~page:destination
      ~nonce
      ()
  =
  page
    ~nonce
    ~title:"MASC 로그인"
    ~body:
      (String.concat
         "\n"
         ([ "<div class=\"narrow\">"
          ; "<div class=\"card\">"
          ; "<h1 id=\"title\">로그인하고 있습니다</h1>"
          ; "<p id=\"note\" role=\"status\">잠시만 기다려 주세요. 로그인되면 대시보드가 열립니다.</p>"
          ]
          @ transport_callout cookie_transport
          @ [ "</div>"
            ; "<p id=\"again\" class=\"hint center\" hidden><a href=\"/\">로그인 화면으로</a></p>"
            ; "</div>"
            ]))
    ~script:(local_link_script destination)
    ()
;;

(* The code is single-use and short-lived, but it is a credential: it leaves
   the address here too, so the history keeps no copy. *)
let unknown_dashboard_page ~nonce () =
  { (page
       ~nonce
       ~title:"MASC 로그인"
       ~body:
         (String.concat
            "\n"
            [ "<div class=\"narrow\">"
            ; "<div class=\"card\">"
            ; "<h1>이 서버가 모르는 화면을 가리키는 링크입니다</h1>"
            ; "<p role=\"status\">masc를 새로 설치했다면 서버를 다시 시작한 뒤, \
               터미널에서 masc dashboard를 다시 실행해 주세요.</p>"
            ; "</div>"
            ; "<p class=\"hint center\"><a href=\"/\">로그인 화면으로</a></p>"
            ; "</div>"
            ])
       ~script:{|history.replaceState(null, "", location.pathname);|}
       ())
    with
    R.status = R.Bad_request_400
  }
;;

let principal_json = function
  | Principal.Human user_id ->
    `Assoc [ "kind", `String "human"; "id", `String (User_id.to_string user_id) ]
  | Principal.Service service_id ->
    `Assoc [ "kind", `String "service"; "id", `String (Service_id.to_string service_id) ]
;;

let binding_json = function
  | Auth_gate.Session id -> `Assoc [ "kind", `String "session"; "id", `String (Session_id.to_string id) ]
  | Auth_gate.Pat id -> `Assoc [ "kind", `String "pat"; "id", `String (Pat_id.to_string id) ]
  | Auth_gate.Service_credential id ->
    `Assoc [ "kind", `String "service_credential"; "id", `String (Service_credential_id.to_string id) ]
  | Auth_gate.Player_credential id ->
    `Assoc [ "kind", `String "player_credential"; "id", `String (Player_credential_id.to_string id) ]
;;

(* How a person signs in, by the name of the provider alone: nothing of the
   identity the provider gave. A service signs in nowhere, so it has none. *)
let identity_provider_members (trusted : Authz_zone.trusted) = function
  | Principal.Human user_id ->
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    (match Authz_principal_state.find state.Authz_state.principals user_id with
     | Some { Authz_principal_state.identity; status = _ } ->
       [ "identity_provider", `String (Authz_external_identity.provider_label identity) ]
     | None ->
       (* The gate judged this person on the same snapshot, so a principal is
          found. Were it not, the answer names no provider and the reader
          shows none, as for a server that predates the member. *)
       [])
  | Principal.Service (_ : Service_id.t) -> []
;;

(* The permission set that narrows the caller inside their role. *)
let permission_set_json ~role narrowing =
  match narrowing with
  | Auth.Unnarrowed -> `Null
  | Auth.Narrowed_by { name; permission_set_id = _; permissions = _ } ->
    `Assoc
      [ "name", `String name
      ; ( "narrowed_permissions"
        , Json_encode.string_list (Login_member_routes.narrowed_permissions ~role narrowing) )
      ]
;;

let whoami trusted ~now_ms request =
  match Auth_gate.decide trusted ~now_ms Route_access.Read_auth request with
  | Ok
      (Auth_gate.Authenticated { Auth_gate.principal; binding; role; narrowing; pat_binding = _ })
    ->
    R.json
      R.Ok_200
      ([ "principal", principal_json principal ]
       @ identity_provider_members trusted principal
       @ [ "role", `String (Masc_domain.agent_role_to_string role)
         ; "permission_set", permission_set_json ~role narrowing
         ; "binding", binding_json binding
         ])
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
    (* [Read_auth] needs a credential, so [decide] answers neither of these
       for it; were it to, no one is signed in. *)
    Auth_gate.answer Auth_gate.Credential_required
  | Error reason -> Auth_gate.answer reason
;;

type person =
  { user_id : User_id.t
  ; namespace : Account_home_namespace.t
  }

(* The human a [Manage_own_*] route lets through, with the personal access
   token that authenticated the request, if one did. *)
let authenticated_human trusted ~now_ms access ~service_refused request =
  match Auth_gate.decide trusted ~now_ms access request with
  | Error reason -> Error (Auth_gate.answer reason)
  | Ok
      (Auth_gate.Authenticated
         { Auth_gate.principal = Principal.Human user_id
         ; pat_binding
         ; binding = _
         ; role = _
         ; narrowing = _
         }) ->
    Ok (user_id, pat_binding)
  | Ok (Auth_gate.Authenticated { Auth_gate.principal = Principal.Service service_id; _ }) ->
    (* [decide] refuses a service on these kinds; were it not to, it still
       owns nothing. *)
    Error (Auth_gate.answer (service_refused service_id))
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
    (* These kinds need a credential, so [decide] answers neither. *)
    Error (Auth_gate.answer Auth_gate.Credential_required)
;;

(* The human a [Manage_own_*] route lets through. *)
let human trusted ~now_ms access ~service_refused request =
  Result.map
    (fun (user_id, (_ : Pat_binding.t)) -> user_id)
    (authenticated_human trusted ~now_ms access ~service_refused request)
;;

(* The person of [user_id], with the namespace their admission fixed. *)
let with_namespace (trusted : Authz_zone.trusted) user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match Authz_principal_state.find_membership state.Authz_state.principals user_id with
  | Some { Authz_principal_state.account_home_namespace = namespace; workspace_id = _ } ->
    Ok { user_id; namespace }
  | None ->
    (* The admission that made an active principal made its membership in
       the same record, so none is a log this build did not write. *)
    Error (R.json R.Internal_error_500 [ "error", `String "the principal has no membership" ])
;;

(* The human a [Manage_own_*] route lets through, with the namespace their
   admission fixed. *)
let member trusted ~now_ms access ~service_refused request =
  Result.bind (human trusted ~now_ms access ~service_refused request) (with_namespace trusted)
;;

let person_access = Route_access.Manage_own_provider

let person trusted ~now_ms request =
  member
    trusted
    ~now_ms
    person_access
    ~service_refused:(fun service_id -> Auth_gate.Service_owns_no_provider service_id)
    request
;;

let keeper_owner trusted ~now_ms request =
  human
    trusted
    ~now_ms
    Route_access.Manage_own_keeper
    ~service_refused:(fun service_id -> Auth_gate.Service_owns_no_keeper service_id)
    request
;;

(* The caller the gate lets through when it holds [permission], as GraphQL
   judges its patch fields: [Query.patchbay] by [CanReadState],
   [Mutation.savePatch] and [Mutation.deletePatch] by [CanBroadcast]. *)
let holder permission trusted ~now_ms request =
  match Auth_gate.decide trusted ~now_ms (Route_access.Permission permission) request with
  | Error reason -> Error (Auth_gate.answer reason)
  | Ok (Auth_gate.Authenticated who) -> Ok who
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
    (* [Permission] needs a credential, so [decide] answers neither. *)
    Error (Auth_gate.answer Auth_gate.Credential_required)
;;

let patch_reader trusted ~now_ms request = holder Masc_domain.CanReadState trusted ~now_ms request
let patch_writer trusted ~now_ms request = holder Masc_domain.CanBroadcast trusted ~now_ms request

type turn_caller =
  { person : person
  ; pat : Pat_binding.t
  }

let keeper_turn_caller trusted ~now_ms request =
  Result.bind
    (authenticated_human
       trusted
       ~now_ms
       Route_access.Manage_own_keeper
       ~service_refused:(fun service_id -> Auth_gate.Service_owns_no_keeper service_id)
       request)
    (fun (user_id, pat) ->
      Result.map (fun person -> { person; pat }) (with_namespace trusted user_id))
;;

let keeper_conversation_reader trusted ~now_ms request =
  Result.bind
    (keeper_turn_caller trusted ~now_ms request)
    (fun { person; pat = (_ : Pat_binding.t) } ->
      match Auth_gate.decide trusted ~now_ms Route_access.Read_auth request with
      | Ok (Auth_gate.Authenticated (_ : Auth_gate.authenticated)) -> Ok person
      | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
        (* [Read_auth] needs a credential, so [decide] answers neither. *)
        Error (Auth_gate.answer Auth_gate.Credential_required)
      | Error reason -> Error (Auth_gate.answer reason))
;;

module V = Provider_accounts_view

(* The names of the states in the answer. *)
let start_given_up_code = "start_given_up"

let key_state_code = function
  | V.Key_readable -> "readable"
  | V.Key_missing -> "key_missing"
  | V.Key_unreadable -> "key_unreadable"
  | V.Key_not_looked_at -> "not_looked_at"
;;

(* A removal at the stage it stayed, or the start of a replacement of its
   key: the member it is under says which. *)
let blocked_member = function
  | V.Removal_start_given_up -> "removal", `String start_given_up_code
  | V.Removal_key_not_removed -> "removal", `String "key_not_removed"
  | V.Removal_home_not_removed -> "removal", `String "home_not_removed"
  | V.Replacement_start_given_up -> "replacement", `String start_given_up_code
;;

let unread_code = function
  | V.Unread_configuration_unavailable -> "configuration_unavailable"
  | V.Unread_template_not_declared -> "template_not_declared"
  | V.Unread_not_materialized -> "not_materialized"
;;

let account_json (account : V.account) =
  let of_kind =
    match account.kind with
    | V.Login -> [ "kind", `String "login" ]
    | V.Key key -> [ "kind", `String "key"; "key", `String (key_state_code key) ]
  in
  let of_blocked = Option.to_list (Option.map blocked_member account.blocked) in
  `Assoc
    ((("provider_account_id", `String account.provider_account_id) :: of_kind)
     @ of_blocked
     @ [ "integration_id", `String account.integration_id ])
;;

let runtime_json
      ({ runtime_id; provider_account_id; asked = { model; effort; thinking }; unread } : V.runtime)
  =
  let stated value to_json = Option.fold value ~none:`Null ~some:to_json in
  `Assoc
    [ "runtime_id", `String runtime_id
    ; "provider_account_id", `String provider_account_id
    ; "model", `String model
    ; ( "effort"
      , stated effort (fun effort -> `String (Llm_provider.Reasoning_effort.to_string effort)) )
    ; "thinking", stated thinking (fun on -> `Bool on)
    ; "unread", stated unread (fun unread -> `String (unread_code unread))
    ]
;;

let provider_accounts ~base_path ~config state { user_id; namespace } =
  let runtime_root = Runtime_account_home_layout.person_runtime_root ~base_path ~namespace in
  let { V.accounts; runtimes } = V.load ~runtime_root ~config state user_id in
  R.json
    R.Ok_200
    [ "provider_accounts", `List (List.map account_json accounts)
    ; "runtimes", `List (List.map runtime_json runtimes)
    ]
;;
