(* See the interface. *)

module R = Login_routes
module Failure = Slack_link_failure
module T = Oidc_login_transaction

type routes =
  { start : string
  ; unlink : string
  ; links : string
  ; code : string
  ; redeem : string
  ; team_member : string
  ; link_id_member : string
  ; code_member : string
  }

let page_path = "/auth/slack/link"

(* The dashboard routes by the fragment, so its Slack tab is a fragment of
   /dashboard: no path of the host names it. *)
let dashboard_path = "/dashboard#/account/slack"

let return_path = function
  | T.Slack_link.Page -> page_path
  | T.Slack_link.Dashboard -> dashboard_path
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
  let nonce = Csp_nonce.draw () in
  html
    ~status:(Failure.status failure)
    ~nonce
    ~policy:(formless_policy ~nonce ~script:false)
    ~title:"Slack 계정 연결 실패"
    (R.card
       [ "<h1>Slack 계정을 연결하지 못했어요</h1>"
       ; "<p>" ^ Failure.sentence failure ^ "</p>"
       ; Printf.sprintf
           "<p><a class=\"button primary block\" href=\"%s\">Slack 연결 화면으로</a></p>"
           (R.escape (return_path back))
       ; "<ul class=\"notes\">"
       ; "<li>계속 안 되면 이 서버를 운영하는 사람에게 알려 주세요.</li>"
       ; "</ul>"
       ])
;;

(* The script reads the path from the link, so no request data is in the
   script, and a browser without scripts follows the link. *)
let linked ~return_to =
  let nonce = Csp_nonce.draw () in
  html
    ~status:R.Ok_200
    ~nonce
    ~policy:(formless_policy ~nonce ~script:true)
    ~title:"Slack 계정 연결 완료"
    (R.card
       [ "<h1>Slack 계정을 연결했어요</h1>"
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
const query = new URLSearchParams(location.search);
const team = query.get("%s");
const code = query.get("%s");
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
const claim = document.getElementById("claim");
const claimAccount = document.getElementById("claim-account");
const claimLink = document.getElementById("claim-link");
function codeGone() {
  claim.hidden = true;
  const rest = new URLSearchParams(location.search);
  rest.delete("%s");
  const search = rest.toString();
  history.replaceState(null, "", location.pathname + (search ? "?" + search : ""));
}
async function refusal(answer, fallback) {
  if (!answer) return fallback;
  const body = await answer.json().catch(() => null);
  return body && typeof body.error === "string" ? body.error : fallback;
}
async function showClaim() {
  const answer = await post("%s", { %s: code });
  if (!answer || answer.status !== 200) {
    status.textContent = await refusal(answer, "연결 주소를 확인하지 못했어요. 잠시 뒤에 다시 열어 주세요.");
    if (answer && answer.status === 404) codeGone();
    return;
  }
  const pending = await answer.json();
  claimAccount.textContent =
    "Keeper " + pending.keeper + "의 Slack 앱 · 워크스페이스 " + pending.team_id +
    " · 사용자 " + pending.slack_user_id;
  claim.hidden = false;
}
claimLink.addEventListener("click", async () => {
  claimLink.disabled = true;
  const answer = await post("%s", { %s: code });
  claimLink.disabled = false;
  if (answer && answer.status === 204) {
    codeGone();
    status.textContent = "Slack 계정을 연결했어요. Slack에서 Keeper에게 다시 말을 걸어 주세요.";
    load();
    return;
  }
  status.textContent = await refusal(answer, "연결하지 못했어요. 잠시 뒤에 다시 눌러 주세요.");
  if (answer && answer.status !== 401 && answer.status !== 403) codeGone();
});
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
  if (!body.connect && !code) status.textContent = "이 서버에는 Slack 연결이 설정되어 있지 않아요.";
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
load().then(() => {
  if (code && csrf) showClaim();
});|}
    Authz_browser_request.csrf_header
    routes.team_member
    routes.code_member
    routes.unlink
    routes.link_id_member
    routes.code_member
    routes.code
    routes.code_member
    routes.redeem
    routes.code_member
    routes.links
    routes.start
    routes.team_member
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
               ; "<p>Slack 계정을 내 계정에 연결하면, Slack에서 Keeper에게 말을 걸 때 내 계정으로 답해요.</p>"
               ; "<p id=\"none\" class=\"hint\">연결된 Slack 계정이 없어요.</p>"
               ; "<ul id=\"links\" class=\"notes\"></ul>"
               ; "<p><button id=\"connect\" type=\"button\" class=\"primary block\" hidden>Slack 계정 연결하기</button></p>"
               ; "<div id=\"claim\" hidden>"
               ; "<h2>이 Slack 계정을 연결할까요?</h2>"
               ; "<p id=\"claim-account\"></p>"
               ; "<p>이 Slack 계정이 Slack 앱에서 당신으로 Keeper 에게 말하게 됩니다. 본인 계정이 아니면 연결하지 마세요.</p>"
               ; "<p><button id=\"claim-link\" type=\"button\" class=\"primary block\">연결</button></p>"
               ; "</div>"
               ; "<p id=\"status\" class=\"hint\" role=\"status\"></p>"
               ]
           ; Printf.sprintf "<script %s>%s</script>" (Csp_nonce.attribute nonce) (script routes)
           ])
  }
;;
