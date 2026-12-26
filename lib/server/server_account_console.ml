(* See the interface. *)

module Http = Http_server_eio

let page_path = Account_page.console_path
let workshop_frame_path = Dashboard_link.under_root ^ "workshop-preview-frame"
let console_redirect_target = Dashboard_link.(path Account)

(* The page and the assets of the dashboard inside the dashboard bundle. *)
let dashboard_bundle_page = Server_dashboard_bundle_health.page
let dashboard_bundle_assets = "assets/"

(* The dashboard fetches an attachment with the session cookie and draws it
   from a [blob:] URL, so images and media may come from one. An artifact
   preview runs under this policy, too, and a document that carries its
   pictures and its fonts has them in [data:] URLs. The music player
   compiles its WebAssembly in the audio thread, which runs under the policy of
   the page; ['wasm-unsafe-eval'] lets that in and still refuses [eval]. *)
let policy_with_style_src style_src =
  "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; script-src-attr 'none'; style-src "
  ^ style_src
  ^ "; style-src-attr 'unsafe-inline'; object-src 'none'; img-src 'self' data: blob:; \
     media-src 'self' blob:; font-src 'self' data:; connect-src 'self'; "
  ^ Account_page.formless_limits
;;

let policy = policy_with_style_src "'self'"

(* The page also names the nonce of its answer in style-src. An artifact
   preview is an iframe [srcdoc], and a [srcdoc] document runs under the
   policy of the page that holds it: under ['self'] alone every [<style>] of
   the artifact, the foundation sheet and the author's own, is refused. The
   dashboard reads the nonce from [<meta property="csp-nonce">] and puts it on
   those sheets ([prepareArtifactHtmlPreview]); a [<style>] that reaches the
   dashboard itself carries none and stays refused.

   For the one child URL the dashboard needs, use the authority accepted by
   ingress, never an unparsed header. Without it, keep default-src 'none'. *)
let page_policy nonce =
  let policy = policy_with_style_src ("'self' " ^ Csp_nonce.source nonce) in
  let module A = Server_request_authority in
  match A.current () with
  | None -> policy
  | Some authority ->
    Printf.sprintf "%s; frame-src %s://%s%s"
      policy (A.scheme_to_string (A.scheme authority)) (A.rendered authority)
      workshop_frame_path
;;

(* A static, origin-less document. It has no access to the operator or its
   cookies and never receives a run id or page via its URL. A fresh port goes
   to the embedding dashboard. The page goes only into a second origin-less
   frame. The outer policy also prevents the inner frame navigating away. *)
let workshop_frame reqd =
  let policy =
    "sandbox allow-scripts; default-src 'none'; frame-ancestors 'self'; \
     base-uri 'none'; form-action 'none'; connect-src 'none'; frame-src 'none'; \
     script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:"
  in
  let page = {|<!doctype html><meta charset="utf-8"><title>페이지 미리보기</title>
<style>html,body,iframe{display:block;width:100%;height:100%;margin:0;border:0}</style>
<body><script>
if (window.parent !== window && /^#[0-9a-f-]{36}$/.test(location.hash)) {
  const {port1, port2} = new MessageChannel();
  port1.onmessage = event => {
    port1.close();
    if (typeof event.data !== 'string' || !event.data) return;
    const frame = document.createElement('iframe');
    frame.title = '페이지 내용';
    frame.sandbox = 'allow-scripts';
    frame.referrerPolicy = 'no-referrer';
    frame.srcdoc = event.data;
    document.body.append(frame);
  };
  parent.postMessage({kind:'masc-workshop-frame-v1', id:location.hash.slice(1)},
    new URL(location.href).origin, [port2]);
}
</script>|} in
  Http.Response.html
    ~headers:
      [ "cache-control", "no-store"
      ; "content-security-policy", policy
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ; "x-dns-prefetch-control", "off"
      ]
    page reqd
;;

let head_end = "</head>"

(* The meta goes in at the end of the head of the page. A page with no
   [</head>] is answered as it is: its artifact previews then show no sheet,
   as under [policy], and nothing else changes. *)
let with_nonce_meta nonce page =
  match String_util.find_substring page head_end with
  | None -> page
  | Some at ->
    String.concat
      ""
      [ String.sub page 0 at
      ; "<meta property=\"csp-nonce\" "
      ; Csp_nonce.attribute nonce
      ; ">"
      ; String.sub page at (String.length page - at)
      ]
;;

let no_store = "cache-control", "no-store"

(* A link of the dashboard that leaves this origin (the login page of a
   provider) carries no Referer. The home page of the server says the same
   ([Auth_preview]). *)
let referrer_policy = "referrer-policy", "same-origin"

let unreadable () = Server_dashboard_bundle_health.unreadable ()

(* The page that stands in for the dashboard when the bundle cannot give it.
   It names no file and no reason: anyone who reaches the listener reads it.
   The server writes the reason to its log once, when it starts
   ([Server_accounts.run]); a request to this open route writes none, so a
   bundle that breaks after the start leaves no line. *)
let unavailable ~nonce reqd =
  Http.Response.html
    ~status:`Service_unavailable
    ~headers:
      (referrer_policy
      :: Csp_nonce.html_headers
           ~policy:(Printf.sprintf
             "default-src 'none'; %s; %s"
             (Account_page.style_source ~nonce)
             Account_page.formless_limits))
    (Account_page.document
       ~nonce
       ~title:"MASC 대시보드"
       (String.concat
          "\n"
          [ "<main>"
          ; "<div class=\"narrow\">"
          ; "<div class=\"card\">"
          ; "<h1>지금은 이 화면을 열 수 없습니다</h1>"
          ; "<p>서버가 이 화면의 파일을 읽지 못했습니다. 이 서버 운영자에게 알려 주세요.</p>"
          ; "<p><a class=\"button primary block\" href=\"/\">처음 화면으로</a></p>"
          ; "</div>"
          ; "</div>"
          ; "</main>"
          ]))
    reqd
;;

let dashboard_page (_ : Httpun.Request.t) reqd =
  let nonce = Csp_nonce.draw () in
  match Web_dashboard.load_dashboard_asset dashboard_bundle_page with
  | Ok { Web_dashboard.body; version = _ } ->
    Http.Response.html
      ~headers:(referrer_policy :: Csp_nonce.html_headers ~policy:(page_policy nonce))
      (with_nonce_meta nonce body)
      reqd
  | Error (_ : Web_dashboard.asset_load_error) -> unavailable ~nonce reqd
;;

let dashboard_deep_link request reqd =
  let req_path = Http.Request.path request in
  if String.equal req_path workshop_frame_path then workshop_frame reqd
  else if Server_routes_http_runtime.is_dashboard_spa_deep_link req_path
  then dashboard_page request reqd
  else Http.Response.not_found reqd
;;

let console_redirect (_ : Httpun.Request.t) reqd =
  let headers =
    Httpun.Headers.of_list
      [ "location", console_redirect_target
      ; no_store
      ; referrer_policy
      ; "content-length", "0"
      ]
  in
  Http_reqd.respond_with_string reqd (Httpun.Response.create ~headers `See_other) ""
;;

(* A file the bundle cannot give now. The answer of the operator dashboard
   points at a health field this server does not have. *)
let asset_unavailable reqd =
  Http.Response.text ~status:`Service_unavailable "This file cannot be read now." reqd
;;

(* The path of a request is the target as it came, not decoded
   ([Http.Request.path]), and the check takes it as a list of segments: a
   segment that is empty, "." or ".." is refused, so the name stays below the
   assets prefix. A file of the build carries the policy of the page:
   a browser that opens one as a document (an .html or .svg of a later build)
   runs on this origin under the same limits as the page. *)
let dashboard_asset request reqd =
  let path = Http.Request.path request in
  let prefix_len = String.length Dashboard_link.assets_prefix in
  let filename = String.sub path prefix_len (String.length path - prefix_len) in
  let relative = dashboard_bundle_assets ^ filename in
  if Web_dashboard.is_public_asset_relative_path filename
     && Web_dashboard.is_public_asset_relative_path relative
  then
    Server_routes_http_pages.serve_dashboard_asset
      ~headers:[ "content-security-policy", policy ]
      ~unavailable:asset_unavailable
      relative
      request
      reqd
  else Http.Response.not_found reqd
;;

let favicon (_ : Httpun.Request.t) reqd =
  Http.Response.bytes
    ~headers:[ "content-security-policy", "default-src 'none'" ]
    ~content_type:"image/svg+xml"
    Server_routes_http_pages.favicon_svg
    reqd
;;

let add_routes router =
  router
  |> Server_route.get Server_route.Always_public Dashboard_link.root dashboard_page
  |> Server_route.prefix_get Server_route.Always_public Dashboard_link.assets_prefix dashboard_asset
  |> Server_route.prefix_get Server_route.Always_public Dashboard_link.under_root dashboard_deep_link
  |> Server_route.get Server_route.Always_public "/favicon.ico" favicon
  |> Server_route.get Server_route.Always_public "/favicon.svg" favicon
  |> Server_route.get Server_route.Always_public page_path console_redirect
;;
