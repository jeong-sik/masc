(* See the interface. *)

module R = Login_routes
module Failure = Slack_link_failure
module T = Oidc_login_transaction

type routes =
  { start : string
  ; unlink : string
  ; links : string
  ; code : string
  ; link_id_member : string
  ; code_member : string
  ; expires_at_ms_member : string
  }

let page_path = "/auth/slack/link"

(* The dashboard routes by the fragment, so its Slack tab is a fragment of
   /dashboard: no path of the host names it. *)
let dashboard_path = "/dashboard#/account/slack"

let return_path = function
  | T.Slack_link.Page -> page_path
  | T.Slack_link.Dashboard -> dashboard_path
  | T.Slack_link.Keeper (name, _) ->
    "/dashboard#/keepers/" ^ Uri.pct_encode (Authz_types.Engine_name.to_string name) ^ "/config?section=connections"
;;

let html_type = "content-type", "text/html; charset=utf-8"

(* The callback URL carries the code and the state; the pages it answers do
   not send it on as a Referer. *)
let no_referrer = "referrer-policy", "no-referrer"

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

let refused ~back failure =
  let title, heading, button, detail =
    match back with
    | T.Slack_link.Page | T.Slack_link.Dashboard ->
      "Slack 계정 연결 실패", "Slack 계정을 연결하지 못했어요", "Slack 연결 화면으로",
      Failure.sentence failure
    | T.Slack_link.Keeper _ ->
      (* A personal link may already be valid. Reconnecting it does not
         change the Keeper's first registration. *)
      let detail =
        match failure with
        | Failure.Not_allowed -> "이 Keeper의 관리 권한과 처음 등록한 Slack 계정을 확인해 주세요."
        | Already_linked -> "이 Slack 계정의 기존 연결을 확인해 주세요."
        | Not_finished -> "Slack 인증을 처음부터 다시 진행해 주세요."
        | Bad_request | Keeper_app_unavailable | Keeper_login_unavailable | Workspace_differs
        | Signed_out | Another_person | Several_sessions | Not_configured | Not_found
        | Unlink_pending | Internal_error | Bad_gateway | Unavailable -> Failure.sentence failure
      in
      "Keeper의 Slack 주인 등록 실패", "이 Keeper의 Slack 주인 등록을 마치지 못했어요",
      "Keeper 설정으로", detail
  in
  let nonce = Csp_nonce.draw () in
  html
    ~status:(Failure.status failure)
    ~nonce
    ~policy:(formless_policy ~nonce ~script:false)
    ~title
    (R.card
       [ "<h1>" ^ heading ^ "</h1>"
       ; "<p>" ^ detail ^ "</p>"
       ; Printf.sprintf
           "<p><a class=\"button primary block\" href=\"%s\">%s</a></p>"
           (R.escape (return_path back)) button
       ; "<ul class=\"notes\">"
       ; "<li>계속 안 되면 이 서버를 운영하는 사람에게 알려 주세요.</li>"
       ; "</ul>"
       ])
;;

(* The script reads the path from the link, so no request data is in the
   script, and a browser without scripts follows the link. *)
let linked ~return_to =
  let title, heading =
    match return_to with
    | T.Slack_link.Page | T.Slack_link.Dashboard -> "Slack 계정 연결 완료", "Slack 계정을 연결했어요"
    | T.Slack_link.Keeper _ -> "Keeper의 Slack 주인 등록 완료", "이 Keeper의 Slack 주인 등록을 확인했어요"
  in
  let nonce = Csp_nonce.draw () in
  html
    ~status:R.Ok_200
    ~nonce
    ~policy:(formless_policy ~nonce ~script:true)
    ~title
    (R.card
       [ "<h1>" ^ heading ^ "</h1>"
       ; "<p>곧 이동해요. 이동하지 않으면 아래 단추를 눌러 주세요.</p>"
       ; Printf.sprintf
           "<p><a id=\"next\" class=\"button primary block\" href=\"%s\">계속하기</a></p>"
           (R.escape (return_path return_to))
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
let script routes =
  Printf.sprintf
    {|const csrfHeader = "%s";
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
  document.getElementById("take-code").hidden = false;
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
  const answer = await post("%s", {});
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
const takeCode = document.getElementById("take-code");
const codeBox = document.getElementById("code-box");
takeCode.addEventListener("click", async () => {
  takeCode.disabled = true;
  const answer = await post("%s", {});
  if (answer && answer.status === 200) {
    const body = await answer.json();
    const code = body["%s"];
    const until = body["%s"];
    if (typeof code === "string" && typeof until === "number") {
      document.getElementById("code").textContent = code;
      document.getElementById("code-until").textContent = new Date(until).toLocaleTimeString();
      codeBox.hidden = false;
      takeCode.disabled = false;
      return;
    }
  }
  takeCode.disabled = false;
  status.textContent = "연결 코드를 받지 못했어요. 잠시 뒤에 다시 눌러 주세요.";
});
load();|}
    Authz_browser_request.csrf_header
    routes.unlink
    routes.link_id_member
    routes.links
    routes.start
    routes.code
    routes.code_member
    routes.expires_at_ms_member
;;

(* Under no-referrer a browser may send "Origin: null" with a request that
   changes something, which the session routes refuse; same-origin keeps the
   origin and sends no Referer to Slack. *)
let page routes ~nonce =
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
           [ R.card
               [ "<h1>Slack 계정 연결</h1>"
               ; "<p>Slack 계정을 내 계정에 연결합니다. Keeper 주인 인증은 해당 Keeper 설정에서 진행하세요.</p>"
               ; "<p id=\"none\" class=\"hint\">연결된 Slack 계정이 없어요.</p>"
               ; "<ul id=\"links\" class=\"notes\"></ul>"
               ; "<p><button id=\"connect\" type=\"button\" class=\"primary block\" hidden>Slack 계정 연결하기</button></p>"
               ; "<h2>다른 워크스페이스의 Slack 계정</h2>"
               ; "<p>위 버튼으로 연결되지 않는 워크스페이스라면, 코드를 받아 그 워크스페이스의 Keeper 앱에 DM으로 보내 주세요.</p>"
               ; "<p><button id=\"take-code\" type=\"button\" class=\"block\" hidden>연결 코드 받기</button></p>"
               ; "<div id=\"code-box\" hidden><p><code id=\"code\"></code></p>"
               ; "<p class=\"hint\"><span id=\"code-until\"></span>까지 한 번 쓸 수 있어요. 이 코드를 남에게 주지 마세요. 보낸 사람의 Slack 계정이 내 계정에 연결돼요. Keeper 사용 권한은 별도예요.</p></div>"
               ; "<p id=\"status\" class=\"hint\" role=\"status\"></p>"
               ]
           ; Printf.sprintf "<script %s>%s</script>" (Csp_nonce.attribute nonce) (script routes)
           ])
  }
;;
