
open Server_auth

module Http = Http_server_eio

let graphql_json_content_type = "application/json; charset=utf-8"
let graphql_response_content_type = "application/graphql-response+json; charset=utf-8"

let parse_q_param params =
  let rec loop = function
    | [] -> 1.0
    | raw :: rest ->
        (match String.split_on_char '=' raw with
         | [ k; v ]
           when String.equal (String.lowercase_ascii (String.trim k)) "q" ->
             (match float_of_string_opt (String.trim v) with
              | Some q when Float.is_finite q && q >= 0.0 && q <= 1.0 -> q
              | Some _ | None -> 0.0)
         | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ -> loop rest)
  in
  loop params

let parse_accept_ranges (request : Httpun.Request.t) =
  let raw_values =
    Httpun.Headers.get_multi request.Httpun.Request.headers "accept"
  in
  let idx = ref 0 in
  List.concat_map
    (fun header_val ->
      String.split_on_char ',' header_val
      |> List.filter_map (fun item ->
             let trimmed = String.trim item in
             if String.length trimmed = 0 then None
             else
               match String.split_on_char ';' trimmed with
               | [] -> None
               | media :: params ->
                   let media_type =
                     String.lowercase_ascii (String.trim media)
                   in
                   if String.length media_type = 0 then None
                   else
                     let pos = !idx in
                     incr idx;
                     Some (pos, media_type, parse_q_param params)))
    raw_values

let best_accept_match ranges target =
  List.fold_left
    (fun best (pos, media_type, q) ->
      if not (String.equal media_type target) then best
      else
        match best with
        | None -> Some (q, pos)
        | Some (best_q, best_pos) ->
            if q > best_q || (Float.equal q best_q && pos < best_pos) then
              Some (q, pos)
            else best)
    None ranges

let prefers_graphql_response_json request =
  let ranges = parse_accept_ranges request in
  match
    best_accept_match ranges "application/graphql-response+json",
    best_accept_match ranges "application/json"
  with
  | Some (qg, _), None -> qg > 0.0
  | Some (qg, pos_g), Some (qj, pos_j) ->
      qg > 0.0 && (qg > qj || (Float.equal qg qj && pos_g < pos_j))
  | None, (None | Some _) -> false

let get_without_query_wants_json_error request =
  let ranges = parse_accept_ranges request in
  match ranges with
  | [] -> false
  | _ :: _ ->
      let accepts_any targets =
        List.exists
          (fun (_, media_type, q) ->
            q > 0.0 && List.exists (String.equal media_type) targets)
          ranges
      in
      let wants_json =
        accepts_any [ "application/graphql-response+json"; "application/json" ]
      in
      let wants_html_or_wildcard =
        accepts_any [ "text/html"; "application/xhtml+xml"; "text/*"; "*/*" ]
      in
      wants_json && not wants_html_or_wildcard

(** GraphQL Playground HTML (GET /graphql) *)
let graphql_playground_html ~nonce =
  String.concat "" [
    {|
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="initial-scale=1" />
    <title>MASC GraphQL Playground</title>
    <link rel="stylesheet" href="/static/css/middleware.css" />
  </head>
  <body>
    <style>
      html { font-family: "Open Sans", sans-serif; overflow: hidden; }
      body { margin: 0; background: #172a3a; }
      .playgroundIn { animation: playgroundIn .5s ease-out forwards; }
      @keyframes playgroundIn {
        from { opacity: 0; transform: translateY(10px); }
        to { opacity: 1; transform: translateY(0); }
      }
    </style>
    <style>
      .fadeOut { animation: fadeOut .5s ease-out forwards; }
      @keyframes fadeIn {
        from { opacity: 0; transform: translateY(-10px); }
        to { opacity: 1; transform: translateY(0); }
      }
      @keyframes fadeOut {
        from { opacity: 1; transform: translateY(0); }
        to { opacity: 0; transform: translateY(-10px); }
      }
      @keyframes appearIn {
        from { opacity: 0; transform: translateY(0); }
        to { opacity: 1; transform: translateY(0); }
      }
      @keyframes scaleIn {
        from { transform: scale(0); }
        to { transform: scale(1); }
      }
      @keyframes innerDrawIn {
        0% { stroke-dashoffset: 70; }
        50% { stroke-dashoffset: 140; }
        100% { stroke-dashoffset: 210; }
      }
      @keyframes outerDrawIn {
        0% { stroke-dashoffset: 76; }
        100% { stroke-dashoffset: 152; }
      }
      #loading-wrapper {
        position: absolute;
        width: 100vw;
        height: 100vh;
        display: flex;
        align-items: center;
        justify-content: center;
        flex-direction: column;
      }
      .logo {
        width: 75px;
        height: 75px;
        margin-bottom: 20px;
        opacity: 0;
        animation: fadeIn .5s ease-out forwards;
      }
      .text {
        font-size: 32px;
        font-weight: 200;
        text-align: center;
        color: rgba(255, 255, 255, .6);
        opacity: 0;
        animation: fadeIn .5s ease-out forwards;
      }
      .text strong { font-weight: 400; }
    </style>
    <div id="loading-wrapper">
      <svg class="logo" viewBox="0 0 128 128" xmlns:xlink="http://www.w3.org/1999/xlink">
        <title>GraphQL Playground Logo</title>
        <defs>
          <linearGradient id="linearGradient-1" x1="4.86%" x2="96.21%" y1="0%" y2="99.66%">
            <stop stop-color="#E00082" stop-opacity=".8" offset="0%"></stop>
            <stop stop-color="#E00082" offset="100%"></stop>
          </linearGradient>
        </defs>
        <g>
          <rect id="Gradient" width="127.96" height="127.96" y="1" fill="url(#linearGradient-1)" rx="4"></rect>
          <path id="Border" fill="#E00082" fill-rule="nonzero" d="M4.7 2.84c-1.58 0-2.86 1.28-2.86 2.85v116.57c0 1.57 1.28 2.84 2.85 2.84h116.57c1.57 0 2.84-1.26 2.84-2.83V5.67c0-1.55-1.26-2.83-2.83-2.83H4.67zM4.7 0h116.58c3.14 0 5.68 2.55 5.68 5.7v116.58c0 3.14-2.54 5.68-5.68 5.68H4.68c-3.13 0-5.68-2.54-5.68-5.68V5.68C-1 2.56 1.55 0 4.7 0z"></path>
          <path class="bglIGM" x="64" y="28" fill="#fff" d="M64 36c-4.42 0-8-3.58-8-8s3.58-8 8-8 8 3.58 8 8-3.58 8-8 8"></path>
          <path class="ksxRII" x="95.98500061035156" y="46.510000228881836" fill="#fff" d="M89.04 50.52c-2.2-3.84-.9-8.73 2.94-10.96 3.83-2.2 8.72-.9 10.95 2.94 2.2 3.84.9 8.73-2.94 10.96-3.85 2.2-8.76.9-10.97-2.94"></path>
          <path class="cWrBmb" x="95.97162628173828" y="83.4900016784668" fill="#fff" d="M102.9 87.5c-2.2 3.84-7.1 5.15-10.94 2.94-3.84-2.2-5.14-7.12-2.94-10.96 2.2-3.84 7.12-5.15 10.95-2.94 3.86 2.23 5.16 7.12 2.94 10.96"></path>
          <path class="Wnusb" x="64" y="101.97999572753906" fill="#fff" d="M64 110c-4.43 0-8-3.6-8-8.02 0-4.44 3.57-8.02 8-8.02s8 3.58 8 8.02c0 4.4-3.57 8.02-8 8.02"></path>
          <path class="bfPqf" x="32.03982162475586" y="83.4900016784668" fill="#fff" d="M25.1 87.5c-2.2-3.84-.9-8.73 2.93-10.96 3.83-2.2 8.72-.9 10.95 2.94 2.2 3.84.9 8.73-2.94 10.96-3.85 2.2-8.74.9-10.95-2.94"></path>
          <path class="edRCTN" x="32.033552169799805" y="46.510000228881836" fill="#fff" d="M38.96 50.52c-2.2 3.84-7.12 5.15-10.95 2.94-3.82-2.2-5.12-7.12-2.92-10.96 2.2-3.84 7.12-5.15 10.95-2.94 3.83 2.23 5.14 7.12 2.94 10.96"></path>
          <path class="iEGVWn" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M63.55 27.5l32.9 19-32.9-19z"></path>
          <path class="bsocdx" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M96 46v38-38z"></path>
          <path class="jAZXmP" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M96.45 84.5l-32.9 19 32.9-19z"></path>
          <path class="hSeArx" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M64.45 103.5l-32.9-19 32.9 19z"></path>
          <path class="bVgqGk" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M32 84V46v38z"></path>
          <path class="hEFqBt" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" d="M31.55 46.5l32.9-19-32.9 19z"></path>
          <path class="dzEKCM" id="Triangle-Bottom" stroke="#fff" stroke-width="4" d="M30 84h70" stroke-linecap="round"></path>
          <path class="DYnPx" id="Triangle-Left" stroke="#fff" stroke-width="4" d="M65 26L30 87" stroke-linecap="round"></path>
          <path class="hjPEAQ" id="Triangle-Right" stroke="#fff" stroke-width="4" d="M98 87L63 26" stroke-linecap="round"></path>
        </g>
      </svg>
      <div class="text">Loading <strong>GraphQL Playground</strong></div>
    </div>
    <div id="workspace"></div>
    <script |};
    Csp_nonce.attribute nonce;
    {|>
      window.addEventListener("load", function () {
        var loading = document.getElementById("loading-wrapper");
        if (loading) {
          loading.classList.add("fadeOut");
        }
        var root = document.getElementById("workspace");
        if (!root) {
          return;
        }
        root.classList.add("playgroundIn");
        // The session cookie is HttpOnly, and the server refuses a POST that
        // carries it without the CSRF token of that session. The session route
        // gives the page that token, as it gives it to the dashboard, and the
        // first tab sends it with every request.
        fetch("/auth/session", { credentials: "same-origin", headers: { accept: "application/json" } })
          .then(function (answer) { return answer.ok ? answer.json() : null; })
          .then(
            function (session) {
              return session && typeof session.csrf_token === "string" ? session.csrf_token : "";
            },
            function () { return ""; }
          )
          .then(function (token) {
            var options = {
              endpoint: "/graphql",
              settings: { "request.credentials": "same-origin" }
            };
            if (token !== "") {
              options.tabs = [{ endpoint: "/graphql", query: "", headers: { "|};
    Authz_browser_request.csrf_header;
    {|": token } }];
            }
            GraphQLPlayground.init(root, options);
          });
      });
    </script>
    <script src="/static/js/middleware.js"></script>
  </body>
</html>
|};
  ]

let graphql_csp_header nonce =
  Printf.sprintf
    "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; \
     connect-src 'self'; img-src 'self' data:; \
     script-src 'self' %s 'unsafe-eval'; \
     style-src 'self' 'unsafe-inline'; \
     font-src 'self' data:; \
     worker-src 'self' blob:"
    (Csp_nonce.source nonce)

let asset_content_type name =
  if Filename.check_suffix name ".css" then
    "text/css; charset=utf-8"
  else if Filename.check_suffix name ".js" then
    "application/javascript; charset=utf-8"
  else if Filename.check_suffix name ".html" then
    "text/html; charset=utf-8"
  else if Filename.check_suffix name ".svg" then
    "image/svg+xml"
  else if Filename.check_suffix name ".png" then
    "image/png"
  else if Filename.check_suffix name ".jpg" || Filename.check_suffix name ".jpeg" then
    "image/jpeg"
  else if Filename.check_suffix name ".webp" then
    "image/webp"
  else if Filename.check_suffix name ".json" then
    "application/json"
  else if Filename.check_suffix name ".woff2" then
    "font/woff2"
  else if Filename.check_suffix name ".map" then
    "application/json"
  else
    "application/octet-stream"

(** GraphQL Playground assets, served from the copy built into the binary. *)
let serve_playground_asset name _request reqd =
  match Embedded_playground.read name with
  | Some body ->
      Http.Response.bytes ~content_type:(asset_content_type name) body reqd
  | None ->
      Http.Response.not_found reqd

(* The tag policy lives with the responder that emits it, so the HTML route
   here and the JSON responses share one definition rather than two copies
   that agree until one is edited. *)
let dashboard_etag_hex_chars = Http.Response.etag_hex_chars
let dashboard_etag_of_body = Http.Response.etag_of_body

let dashboard_index_cache_control = "no-store, max-age=0, must-revalidate"

let serve_dashboard_index request reqd =
  match Web_dashboard.load_dashboard_asset "index.html" with
  | Ok { Web_dashboard.body; version = _ } ->
      Http.Response.html_cached
        ~etag:(dashboard_etag_of_body body)
        ~request body reqd
  | Error _ ->
    Http.Response.html
      ~status:`Service_unavailable
      "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Dashboard unavailable</title><body><p>Dashboard assets unavailable. Inspect <code>/health</code> dashboard_surface.recovery with the workspace credential.</p></body></html>"
      reqd

let is_compressible_asset name =
  Filename.check_suffix name ".js"
  || Filename.check_suffix name ".css"
  || Filename.check_suffix name ".svg"
  || Filename.check_suffix name ".html"
  || Filename.check_suffix name ".json"
  || Filename.check_suffix name ".map"

(* What the server keeps of one dashboard asset: the file as read and, once a
   request has asked for it, its zstd and gzip forms. An asset is compressed
   once for each content and encoding instead of once a request, and every
   response of it reads these strings, so a response takes nothing from the
   HTTP/2 response ledger (RFC-0518 D5).

   The file is still read and checked on every request (Installed_dashboard
   [load]). An entry is used only while the bytes just read equal the bytes
   it was made from; the bytes just read are dropped after that comparison.
   Requests of several domains reach the table, so it has a lock, and nothing
   waits while holding it.

   The table holds [dashboard_asset_cache_max_bytes] at most, about four
   times the 66.3 MB of the bundle measured in RFC-0518, and nothing leaves
   it to make room. What does not fit is answered as before this table: a
   body of the request, compressed for it and reserved in the ledger. So the
   bytes responses hold outside the ledger are the table's, under its bound.
   The one exception is a file whose content changed under a running server:
   its entry is replaced, and responses under way keep the earlier bytes
   until they end. An installed release cannot do that, its digests are
   checked on every read. *)
type encoded_asset = Shared_body.t * (string * string) list

type encoding_result =
  | Kept of encoded_asset
  | Not_kept  (** No room in the table, or its entry went away meanwhile. *)
  | Abandoned  (** The request that ran it was cancelled or failed. *)

(* One compression, shared by every request that wants its result. *)
type encoding = encoding_result Eio.Promise.t

type dashboard_asset =
  { identity : Shared_body.t
  ; version : Web_dashboard.asset_version
    (** The version of the read that made the entry. *)
  ; zstd : encoding option
  ; gzip : encoding option
  }

type encoding_slot =
  { get : dashboard_asset -> encoding option
  ; set : dashboard_asset -> encoding option -> dashboard_asset
  ; codec : Http_response_payload.negotiated_encoding
  }

let zstd_slot =
  { get = (fun asset -> asset.zstd)
  ; set = (fun asset zstd -> { asset with zstd })
  ; codec = Http_response_payload.Prefer_zstd
  }
;;

let gzip_slot =
  { get = (fun asset -> asset.gzip)
  ; set = (fun asset gzip -> { asset with gzip })
  ; codec = Http_response_payload.Prefer_gzip
  }
;;

let dashboard_asset_cache_max_bytes = 256 * 1024 * 1024
let dashboard_assets : (string, dashboard_asset) Hashtbl.t = Hashtbl.create 64
let dashboard_assets_lock = Mutex.create ()

let encoding_bytes = function
  | None -> 0
  | Some encoding ->
    (match Eio.Promise.peek encoding with
     | Some (Kept (body, _)) -> Shared_body.length body
     | Some (Not_kept | Abandoned) | None -> 0)
;;

let dashboard_asset_bytes asset =
  Shared_body.length asset.identity + encoding_bytes asset.zstd + encoding_bytes asset.gzip
;;

(* Called with the lock held. *)
let dashboard_assets_have_room ~bytes =
  let held =
    Hashtbl.fold (fun _ asset total -> total + dashboard_asset_bytes asset) dashboard_assets 0
  in
  held + bytes <= dashboard_asset_cache_max_bytes
;;

(* Called with the lock held: the entry of the bytes of this read, made if
   the table has none. [None] when the table has no room for them. An entry
   of other bytes under the name goes first. *)
let dashboard_asset_of name (read : Web_dashboard.loaded_asset) =
  match Hashtbl.find_opt dashboard_assets name with
  | Some asset when Web_dashboard.equal_asset_version asset.version read.Web_dashboard.version ->
    Some asset
  | Some _ | None ->
    Hashtbl.remove dashboard_assets name;
    if dashboard_assets_have_room ~bytes:(String.length read.Web_dashboard.body)
    then (
      let asset =
        { identity = Shared_body.of_string read.Web_dashboard.body
        ; version = read.Web_dashboard.version
        ; zstd = None
        ; gzip = None
        }
      in
      Hashtbl.replace dashboard_assets name asset;
      Some asset)
    else None
;;

type encoding_turn =
  | No_entry
  | Wait_for of encoding
  | Encode of
      { source : Shared_body.t
      ; encoding : encoding
      ; resolver : encoding_result Eio.Promise.u
      }

type dashboard_body =
  | Shared of Shared_body.t
  | Owned of string

(* Called with the lock held, by the request that ran [encoding]: the entry
   while the table still holds that encoding in it. *)
let entry_running name slot encoding =
  match Hashtbl.find_opt dashboard_assets name with
  | None -> None
  | Some asset ->
    (match slot.get asset with
     | Some held when held == encoding -> Some asset
     | Some _ | None -> None)
;;

(* The body of the request itself, as every response was before the table. *)
let owned_dashboard_asset ~accept_encoding body =
  let payload, headers = Http_response_payload.compress_body_on_cpu ~accept_encoding body in
  Owned payload, headers
;;

(* The compression runs on the CPU pool, as it did when every request
   compressed. The first request to ask runs it; the others wait for that
   one result, so no request holds a compressed copy of its own. *)
let rec encoded_dashboard_asset
          name
          ~accept_encoding
          (read : Web_dashboard.loaded_asset)
          slot
  =
  let body = read.Web_dashboard.body in
  let turn =
    Mutex.protect dashboard_assets_lock (fun () ->
      match dashboard_asset_of name read with
      | None -> No_entry
      | Some asset ->
        (match slot.get asset with
         | Some encoding -> Wait_for encoding
         | None ->
           let encoding, resolver = Eio.Promise.create () in
           Hashtbl.replace dashboard_assets name (slot.set asset (Some encoding));
           Encode { source = asset.identity; encoding; resolver }))
  in
  match turn with
  | No_entry -> owned_dashboard_asset ~accept_encoding body
  | Wait_for encoding ->
    (match Eio.Promise.await encoding with
     | Kept (payload, headers) -> Shared payload, headers
     | Not_kept -> owned_dashboard_asset ~accept_encoding body
     | Abandoned -> encoded_dashboard_asset name ~accept_encoding read slot)
  | Encode { source; encoding; resolver } ->
    (match
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         Http_response_payload.compress_encoded_body slot.codec (Shared_body.to_string source))
     with
     | payload, headers ->
       (* A kept result is resolved before the lock is given up:
          [dashboard_assets_have_room] counts an encoding only once it is
          resolved, so the next request to take the lock sees these bytes. *)
       let kept =
         Mutex.protect dashboard_assets_lock (fun () ->
           match entry_running name slot encoding with
           | None -> None
           | Some asset ->
             if dashboard_assets_have_room ~bytes:(String.length payload)
             then (
               let shared = Shared_body.of_string payload in
               Eio.Promise.resolve resolver (Kept (shared, headers));
               Some shared)
             else (
               Hashtbl.replace dashboard_assets name (slot.set asset None);
               None))
       in
       (match kept with
        | Some shared -> Shared shared, headers
        | None ->
          Eio.Promise.resolve resolver Not_kept;
          Owned payload, headers)
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       Mutex.protect dashboard_assets_lock (fun () ->
         match entry_running name slot encoding with
         | Some asset -> Hashtbl.replace dashboard_assets name (slot.set asset None)
         | None -> ());
       Eio.Promise.resolve resolver Abandoned;
       Printexc.raise_with_backtrace exn backtrace)
;;

(* The body and encoding headers of one response, by the rules
   [Http_response_payload.compress_body_on_cpu] gives a body of one request:
   a format that is compressed already goes out as it is, and an asset under
   the codec's minimum size, or a client that takes no encoding, never waits
   for the CPU pool. *)
let dashboard_asset_body name ~accept_encoding (read : Web_dashboard.loaded_asset) =
  let body = read.Web_dashboard.body in
  let identity () =
    match Mutex.protect dashboard_assets_lock (fun () -> dashboard_asset_of name read) with
    | Some asset -> Shared asset.identity
    | None -> Owned body
  in
  if not (is_compressible_asset name)
  then identity (), []
  else (
    let vary = [ Http_response_payload.vary_accept_encoding ] in
    if String.length body < Compression_codec.min_size
    then identity (), vary
    else (
      match Http_response_payload.negotiate_encoding accept_encoding with
      | Http_response_payload.Identity_only -> identity (), vary
      | Http_response_payload.Prefer_zstd ->
        encoded_dashboard_asset name ~accept_encoding read zstd_slot
      | Http_response_payload.Prefer_gzip ->
        encoded_dashboard_asset name ~accept_encoding read gzip_slot))
;;

(* The bytes of the asset as its file is now. A name the table holds is asked
   with the entry's version, so a file that is as it was is not read again:
   the answer is then the entry's own bytes. The entry is held as a value
   across the read, so another request replacing the table's entry meanwhile
   does not change which bytes go with the version just found in the file. *)
let read_dashboard_asset name =
  match Mutex.protect dashboard_assets_lock (fun () -> Hashtbl.find_opt dashboard_assets name) with
  | None -> Web_dashboard.load_dashboard_asset name
  | Some asset ->
    Result.map
      (function
        | Web_dashboard.Unchanged ->
          { Web_dashboard.body = Shared_body.to_string asset.identity; version = asset.version }
        | Web_dashboard.Reloaded read -> read)
      (Web_dashboard.reload_dashboard_asset ~held:asset.version name)
;;

let respond_dashboard_asset ~headers ~unavailable ~content_type ~cache_control name request reqd =
  match read_dashboard_asset name with
  | Ok read ->
      let final_body, encoding_headers =
        dashboard_asset_body
          name
          ~accept_encoding:(Httpun.Headers.get request.Httpun.Request.headers "accept-encoding")
          read
      in
      let headers = (("cache-control", cache_control) :: encoding_headers) @ headers in
      (match final_body with
       | Shared shared -> Http.Response.shared ~headers ~content_type shared reqd
       | Owned owned -> Http.Response.bytes ~headers ~content_type owned reqd)
  | Error error ->
    (match Web_dashboard.asset_error_http_status error with
     | `Not_found -> Http.Response.not_found reqd
     | `Service_unavailable -> unavailable reqd)

let serve_dashboard_asset ~headers ~unavailable name request reqd =
  (* Vite hashed assets are immutable; index.html is not *)
  let cache_control =
    if Filename.check_suffix name ".html" then
      dashboard_index_cache_control
    else
      "public, max-age=31536000, immutable"
  in
  respond_dashboard_asset ~headers ~unavailable ~content_type:(asset_content_type name)
    ~cache_control name request reqd

let dashboard_assets_unavailable reqd =
  Http.Response.text
    ~status:`Service_unavailable
    "Dashboard assets unavailable; inspect /health dashboard_surface.recovery with the workspace credential"
    reqd

let serve_dashboard_static name request reqd =
  serve_dashboard_asset ~headers:[] ~unavailable:dashboard_assets_unavailable name request reqd

(* The files the dashboard keeps at its root under fixed names. Their names
   do not change when their content does, unlike the hashed assets, so a
   cached copy would keep an old worker or manifest: like index.html they are
   never cached. *)
type dashboard_root_file =
  | Service_worker
  | Web_app_manifest

let dashboard_root_file_name = function
  | Service_worker -> "sw.js"
  | Web_app_manifest -> "manifest.webmanifest"

let dashboard_root_file_content_type = function
  | Service_worker -> "application/javascript; charset=utf-8"
  | Web_app_manifest -> "application/manifest+json"

let dashboard_root_file_path file = Dashboard_link.under_root ^ dashboard_root_file_name file

let serve_dashboard_root_file file request reqd =
  respond_dashboard_asset ~headers:[] ~unavailable:dashboard_assets_unavailable
    ~content_type:(dashboard_root_file_content_type file)
    ~cache_control:dashboard_index_cache_control (dashboard_root_file_name file) request reqd

let favicon_svg = {|
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <title>MASC Keeper</title>
  <rect width="64" height="64" rx="15" fill="#35283d"/>
  <path fill="#cf6073" d="M20 39Q7 37 7 20q8 8 16 8zm24 0q13-2 13-19-8 8-16 8z"/>
  <path fill="#f6ad53" d="M33 3c1 8 10 10 9 17-1 5-5 8-11 8-6 0-10-4-9-9 1-6 8-10 11-16z"/>
  <path fill="#ffecaa" d="M33 13c0 4 5 7 3 10-1 2-5 3-7 1-3-4 2-7 4-11z"/>
  <rect x="16" y="27" width="32" height="28" rx="8" fill="#fff0ce"/>
  <path fill="#e4c99f" d="M16 47q4 5 12 5h13q4 0 7-4v2q0 6-8 6H24q-8 0-8-9z"/>
  <g fill="#392c3c">
    <rect x="23" y="36" width="5" height="7" rx="2.5"/>
    <rect x="36" y="36" width="5" height="7" rx="2.5"/>
  </g>
  <path d="M29 46q3 3 6 0" fill="none" stroke="#392c3c" stroke-width="2.5" stroke-linecap="round"/>
  <path fill="#d4a15b" d="M12 54h40q-1 7-20 7t-20-7z"/>
</svg>
|}

let serve_favicon _request reqd =
  Http.Response.bytes ~content_type:"image/svg+xml" favicon_svg reqd

(* The cost window [Query.keeperCosts] reads: the read behind
   GET /api/v1/dashboard/keeper-costs, over a window refused outside its
   range. *)
let read_keeper_costs ~config ~window_minutes =
  Result.bind
    (Dashboard_http_keeper_feeds.keeper_costs_window_of_minutes window_minutes)
    (fun window_minutes ->
      Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes)

(* The probe [Query.runtimeProbe] reads: the value behind
   GET /api/v1/dashboard/runtime-probe. *)
let read_runtime_probe ~force =
  Server_dashboard_http_runtime_info.dashboard_runtime_probe_view ~force ()

(* The series [Query.toolSeries] reads: the value behind
   GET /api/v1/tool-metrics/series. *)
let read_tool_series ~config ~since_hours ~width ?utc_offset_min ?tool_name () =
  Server_dashboard_http_agent_api.tool_series_view ~config ~since_hours ~width
    ?utc_offset_min ?tool_name ()

(* The per-model inference metrics [Query.modelsMetrics] reads: the value behind
   GET /api/v1/models/metrics. *)
let read_models_metrics ~(config : Workspace.config) ~window_minutes
    ~bucket_minutes =
  Server_model_metrics_stream.models_metrics_view
    ~base_path:config.base_path ~window_minutes ~bucket_minutes

let graphql_content_type ~prefers_graphql_response =
  if prefers_graphql_response then graphql_response_content_type
  else graphql_json_content_type

let graphql_effective_status ~prefers_graphql_response
    (response : Graphql_api.http_response) : [ `OK | `Bad_request ] =
  match response.http_status with
  | `Bad_request -> `Bad_request
  | `OK ->
      if prefers_graphql_response && not response.has_data
      then `Bad_request
      else `OK

(** Shared by HTTP/2 gateway handlers that require initialized server state. *)
let get_server_state_result () =
  match current_server_state () with
  | Some s -> Ok s
  | None -> Error "server state not initialized"

(* The nonce lets the playground's boot script run, so
   it comes from the CSPRNG draw every server page uses ({!Csp_nonce}). *)
let handle_get_graphql_playground _request reqd =
  let nonce = Csp_nonce.draw () in
  let headers = Csp_nonce.html_headers ~policy:(graphql_csp_header nonce) in
  let body = graphql_playground_html ~nonce in
  Http.Response.html ~headers body reqd

(* The route is {!Server_route.Ready_read_signed_in}. Its gate refuses a
   request without a credential and binds the admitted caller on the request
   fiber before the handler runs, so the caller is always there. If it is not,
   the request is refused as a missing credential (401), and GraphQL does not
   run without a caller. *)
let with_graphql_caller reqd f =
  match Server_auth_context.current () with
  | Some (ctx : Server_auth_context.caller_context) ->
      (* The judge holds the admitted caller and the authz snapshot of this
         request by value, so it answers for that caller wherever the query
         runs. *)
      let reads_keeper keeper =
        Server_auth_context.can_read_keeper_private ~state:ctx.state ctx.caller
          ~keeper
      in
      let board_reader =
        Server_auth_context.board_reader_of ~state:ctx.state ctx.caller
      in
      let reads_attachment =
        Server_auth_context.may_read_attachment ~state:ctx.state
          ~caller:ctx.caller
      in
      f ctx.caller reads_keeper board_reader reads_attachment ctx.state
  | None ->
      Server_auth_context.respond reqd
        (Server_auth_context.gate_error_answer Auth_gate.Credential_required)

let graphql_inline_encode_max_bytes = 2048
let graphql_compressed_cache_max_entries = 32
let graphql_compressed_cache_max_total_bytes = 8 * 1024 * 1024
let graphql_compressed_cache_max_entry_bytes = 2 * 1024 * 1024
let graphql_compressed_cache_min_body_bytes = graphql_inline_encode_max_bytes + 1

(* Bounded O(budget) upper-bound estimator for serialized JSON byte length.
   Returns [true] only when the conservative estimate stays within [budget].
   Strings are charged 2x raw length + quotes; callers still verify actual
   [String.length body <= graphql_inline_encode_max_bytes] after serialization
   so control-character escaping cannot sneak a large body onto the inline
   compression path. *)
let is_small_graphql_json ?(budget = graphql_inline_encode_max_bytes)
    (json : Yojson.Basic.t) : bool =
  let rec go acc (v : Yojson.Basic.t) =
    if acc > budget then None
    else
      match v with
      | `Null -> Some (acc + 4)
      | `Bool b -> Some (acc + if b then 4 else 5)
      | `Int _ -> Some (acc + 20)
      | `Float _ -> Some (acc + 24)
      | `String s ->
          let slen = String.length s in
          if slen > budget then None
          else
            let n = acc + 2 + (slen * 2) in
            if n > budget then None else Some n
      | `List items -> go_list (acc + 2) items
      | `Assoc fields -> go_assoc (acc + 2) fields
  and go_list acc = function
    | [] -> if acc > budget then None else Some acc
    | item :: rest -> (
        match go acc item with
        | None -> None
        | Some next ->
            let sep = match rest with [] -> 0 | _ :: _ -> 1 in
            go_list (next + sep) rest)
  and go_assoc acc = function
    | [] -> if acc > budget then None else Some acc
    | (k, v) :: rest ->
        let klen = String.length k in
        if klen > budget then None
        else
          let after_key = acc + 3 + (klen * 2) in
          if after_key > budget then None
          else
            match go after_key v with
            | None -> None
            | Some next ->
                let sep = match rest with [] -> 0 | _ :: _ -> 1 in
                go_assoc (next + sep) rest
  in
  match go 0 json with
  | Some n when n <= budget -> true
  | Some _ | None -> false

type graphql_compressed_encoding =
  | Gql_enc_zstd
  | Gql_enc_gzip

let compare_graphql_compressed_encoding a b =
  match (a, b) with
  | Gql_enc_zstd, Gql_enc_zstd | Gql_enc_gzip, Gql_enc_gzip -> 0
  | Gql_enc_zstd, Gql_enc_gzip -> -1
  | Gql_enc_gzip, Gql_enc_zstd -> 1

module Graphql_compressed_cache_key = struct
  type t = {
    gck_digest : Digest.t;
    gck_raw_len : int;
    gck_encoding : graphql_compressed_encoding;
  }

  let compare a b =
    match compare_graphql_compressed_encoding a.gck_encoding b.gck_encoding with
    | 0 -> (
        match Int.compare a.gck_raw_len b.gck_raw_len with
        | 0 -> String.compare a.gck_digest b.gck_digest
        | c -> c)
    | c -> c
end

module GraphqlCompressedCacheMap = Map.Make (Graphql_compressed_cache_key)

type graphql_compressed_cache_entry = {
  gce_last_used : int;
  gce_body : string;
  gce_headers : (string * string) list;
  gce_bytes : int;
}

type graphql_compressed_cache = {
  gcc_mu : Mutex.t;
  gcc_max_entries : int;
  gcc_max_total_bytes : int;
  gcc_max_entry_bytes : int;
  gcc_min_body_bytes : int;
  mutable gcc_next_seq : int;
  mutable gcc_total_bytes : int;
  mutable gcc_entries :
    graphql_compressed_cache_entry GraphqlCompressedCacheMap.t;
}

let create_graphql_compressed_cache ~max_entries ~max_total_bytes
    ~max_entry_bytes ~min_body_bytes () : graphql_compressed_cache =
  {
    gcc_mu = Mutex.create ();
    gcc_max_entries = max_entries;
    gcc_max_total_bytes = max_total_bytes;
    gcc_max_entry_bytes = max_entry_bytes;
    gcc_min_body_bytes = min_body_bytes;
    gcc_next_seq = 0;
    gcc_total_bytes = 0;
    gcc_entries = GraphqlCompressedCacheMap.empty;
  }

let graphql_compressed_cache =
  create_graphql_compressed_cache
    ~max_entries:graphql_compressed_cache_max_entries
    ~max_total_bytes:graphql_compressed_cache_max_total_bytes
    ~max_entry_bytes:graphql_compressed_cache_max_entry_bytes
    ~min_body_bytes:graphql_compressed_cache_min_body_bytes ()

let lookup_compressed_cache (cache : graphql_compressed_cache)
    (key : Graphql_compressed_cache_key.t) :
    (string * (string * string) list) option =
  Mutex.protect cache.gcc_mu (fun () ->
      match GraphqlCompressedCacheMap.find_opt key cache.gcc_entries with
      | None -> None
      | Some entry ->
          let seq = cache.gcc_next_seq in
          cache.gcc_next_seq <- seq + 1;
          cache.gcc_entries <-
            GraphqlCompressedCacheMap.add key
              { entry with gce_last_used = seq }
              cache.gcc_entries;
          Some (entry.gce_body, entry.gce_headers))

let store_compressed_cache (cache : graphql_compressed_cache)
    (key : Graphql_compressed_cache_key.t) (encoded_body : string)
    (encoding_headers : (string * string) list) : unit =
  let entry_bytes = String.length encoded_body in
  if
    cache.gcc_max_entries <= 0
    || cache.gcc_max_total_bytes <= 0
    || entry_bytes > cache.gcc_max_entry_bytes
    || entry_bytes > cache.gcc_max_total_bytes
  then ()
  else
    Mutex.protect cache.gcc_mu (fun () ->
        match GraphqlCompressedCacheMap.find_opt key cache.gcc_entries with
        | Some existing ->
            let seq = cache.gcc_next_seq in
            cache.gcc_next_seq <- seq + 1;
            cache.gcc_entries <-
              GraphqlCompressedCacheMap.add key
                { existing with gce_last_used = seq }
                cache.gcc_entries
        | None ->
            let rec evict_to_fit () =
              if
                GraphqlCompressedCacheMap.cardinal cache.gcc_entries
                >= cache.gcc_max_entries
                || cache.gcc_total_bytes + entry_bytes
                   > cache.gcc_max_total_bytes
              then
                let victim =
                  GraphqlCompressedCacheMap.fold
                    (fun k e best ->
                      match best with
                      | None -> Some (k, e)
                      | Some (_, best_e)
                        when e.gce_last_used < best_e.gce_last_used ->
                          Some (k, e)
                      | Some _ -> best)
                    cache.gcc_entries None
                in
                match victim with
                | None -> ()
                | Some (victim_k, victim_e) ->
                    cache.gcc_entries <-
                      GraphqlCompressedCacheMap.remove victim_k
                        cache.gcc_entries;
                    cache.gcc_total_bytes <-
                      cache.gcc_total_bytes - victim_e.gce_bytes;
                    evict_to_fit ()
            in
            evict_to_fit ();
            let seq = cache.gcc_next_seq in
            cache.gcc_next_seq <- seq + 1;
            let entry =
              {
                gce_last_used = seq;
                gce_body = encoded_body;
                gce_headers = encoding_headers;
                gce_bytes = entry_bytes;
              }
            in
            cache.gcc_entries <-
              GraphqlCompressedCacheMap.add key entry cache.gcc_entries;
            cache.gcc_total_bytes <- cache.gcc_total_bytes + entry_bytes)

let compressed_cache_stats (cache : graphql_compressed_cache) : int * int =
  Mutex.protect cache.gcc_mu (fun () ->
      (GraphqlCompressedCacheMap.cardinal cache.gcc_entries, cache.gcc_total_bytes))

let compressed_encoding_of_negotiated = function
  | Http_response_payload.Identity_only -> None
  | Http_response_payload.Prefer_zstd -> Some Gql_enc_zstd
  | Http_response_payload.Prefer_gzip -> Some Gql_enc_gzip

(* Content-addressed compressed-body lookup & fill. Compression always executes
   outside [cache.gcc_mu]. *)
let compress_graphql_body_with_cache ~(cache : graphql_compressed_cache)
    ~accept_encoding ~compress ~digest body =
  let encoding = Http_response_payload.negotiate_encoding accept_encoding in
  let raw_len = String.length body in
  match compressed_encoding_of_negotiated encoding with
  | None -> (body, [ Http_response_payload.vary_accept_encoding ])
  | Some cache_enc ->
      if raw_len < Compression_codec.min_size then
        (body, [ Http_response_payload.vary_accept_encoding ])
      else if raw_len < cache.gcc_min_body_bytes then compress encoding body
      else
        let key =
          {
            Graphql_compressed_cache_key.gck_digest = digest;
            gck_raw_len = raw_len;
            gck_encoding = cache_enc;
          }
        in
        match lookup_compressed_cache cache key with
        | Some hit -> hit
        | None ->
            let encoded_body, encoding_headers = compress encoding body in
            store_compressed_cache cache key encoded_body encoding_headers;
            (encoded_body, encoding_headers)

let graphql_accept_encoding request =
  Http_response_payload.accept_encoding_fields
    (Httpun.Headers.get_multi request.Httpun.Request.headers "accept-encoding")

let graphql_if_none_match request =
  match Httpun.Headers.get_multi request.Httpun.Request.headers "if-none-match" with
  | [] -> None
  | fields -> Some (String.concat ", " fields)

let compress_no_store_body ~accept_encoding body =
  if String.length body <= graphql_inline_encode_max_bytes then
    Http_response_payload.compress_body ~compress:true ~accept_encoding body
  else
    Http_response_payload.compress_body_on_cpu ~compress:true ~accept_encoding
      body

let respond_graphql_no_store_payload ~prefers_graphql_response request reqd status
    (payload : Graphql_api.http_payload) =
  let accept_encoding = graphql_accept_encoding request in
  let encoded_body, encoding_headers =
    match payload with
    | Graphql_api.Response_error_body body ->
        compress_no_store_body ~accept_encoding body
    | Graphql_api.Response_preencoded { body; _ } ->
        compress_no_store_body ~accept_encoding body
    | Graphql_api.Response_json json ->
        if is_small_graphql_json json then
          let body = Yojson.Basic.to_string json in
          compress_no_store_body ~accept_encoding body
        else
          Domain_pool_ref.submit_cpu_or_inline
            ~name:"Server_routes_http_pages.encode_graphql_no_store" (fun () ->
              let body = Yojson.Basic.to_string json in
              Http_response_payload.compress_body ~compress:true ~accept_encoding
                body)
  in
  let headers =
    ("cache-control", "no-store")
    :: ("vary", "accept")
    :: admitted_cors_headers request
    @ encoding_headers
  in
  Http.Response.bytes ~status ~headers
    ~content_type:(graphql_content_type ~prefers_graphql_response)
    encoded_body reqd

let respond_graphql_no_store ~prefers_graphql_response request reqd status body =
  respond_graphql_no_store_payload ~prefers_graphql_response request reqd status
    (Graphql_api.Response_error_body body)

let prepare_cached_graphql_body ~accept_encoding ~if_none_match ~digest ~etag
    body =
  match if_none_match with
  | Some client_tag
    when Http.Response.client_tag_matches ~etag ~client_tag ->
      `Not_modified etag
  | Some _ | None ->
      let encoded_body, encoding_headers =
        compress_graphql_body_with_cache ~cache:graphql_compressed_cache
          ~accept_encoding
          ~compress:Http_response_payload.compress_encoded_body ~digest body
      in
      `Body (etag, encoded_body, encoding_headers)

let prepare_cached_graphql_string ~accept_encoding ~if_none_match body =
  let digest = Digest.string body in
  let etag = Http.Response.weak_etag_of_digest digest in
  prepare_cached_graphql_body ~accept_encoding ~if_none_match ~digest ~etag body

let respond_graphql_cached ~prefers_graphql_response request reqd
    (payload : Graphql_api.http_payload) =
  let accept_encoding = graphql_accept_encoding request in
  let if_none_match = graphql_if_none_match request in
  let prepared =
    match payload with
    | Graphql_api.Response_preencoded { body; etag; digest } -> (
        match if_none_match with
        | Some client_tag
          when Http.Response.client_tag_matches ~etag ~client_tag ->
            `Not_modified etag
        | Some _ | None -> (
            let encoding =
              Http_response_payload.negotiate_encoding accept_encoding
            in
            let raw_len = String.length body in
            match compressed_encoding_of_negotiated encoding with
            | None ->
                `Body
                  (etag, body, [ Http_response_payload.vary_accept_encoding ])
            | Some cache_enc ->
                if raw_len < Compression_codec.min_size then
                  `Body
                    (etag, body, [ Http_response_payload.vary_accept_encoding ])
                else if raw_len <= graphql_inline_encode_max_bytes then
                  let encoded_body, encoding_headers =
                    Http_response_payload.compress_encoded_body encoding body
                  in
                  `Body (etag, encoded_body, encoding_headers)
                else
                  let key =
                    {
                      Graphql_compressed_cache_key.gck_digest = digest;
                      gck_raw_len = raw_len;
                      gck_encoding = cache_enc;
                    }
                  in
                  match lookup_compressed_cache graphql_compressed_cache key with
                  | Some (encoded_body, encoding_headers) ->
                      `Body (etag, encoded_body, encoding_headers)
                  | None ->
                      Domain_pool_ref.submit_cpu_or_inline
                        ~name:
                          "Server_routes_http_pages.compress_graphql_preencoded"
                        (fun () ->
                          let encoded_body, encoding_headers =
                            Http_response_payload.compress_encoded_body encoding
                              body
                          in
                          store_compressed_cache graphql_compressed_cache key
                            encoded_body encoding_headers;
                          `Body (etag, encoded_body, encoding_headers))))
    | Graphql_api.Response_error_body body ->
        if String.length body <= graphql_inline_encode_max_bytes then
          prepare_cached_graphql_string ~accept_encoding ~if_none_match body
        else
          Domain_pool_ref.submit_cpu_or_inline
            ~name:"Server_routes_http_pages.encode_graphql_cached" (fun () ->
              prepare_cached_graphql_string ~accept_encoding ~if_none_match body)
    | Graphql_api.Response_json json ->
        if is_small_graphql_json json then
          let body = Yojson.Basic.to_string json in
          if String.length body <= graphql_inline_encode_max_bytes then
            prepare_cached_graphql_string ~accept_encoding ~if_none_match body
          else
            Domain_pool_ref.submit_cpu_or_inline
              ~name:"Server_routes_http_pages.encode_graphql_cached" (fun () ->
                prepare_cached_graphql_string ~accept_encoding ~if_none_match
                  body)
        else
          Domain_pool_ref.submit_cpu_or_inline
            ~name:"Server_routes_http_pages.encode_graphql_cached" (fun () ->
              let body = Yojson.Basic.to_string json in
              prepare_cached_graphql_string ~accept_encoding ~if_none_match body)
  in
  match prepared with
  | `Not_modified etag ->
      let headers =
        ("etag", etag)
        :: ("cache-control", Http.Response.json_revalidate_cache_control)
        :: ("vary", "accept")
        :: Http_response_payload.vary_accept_encoding
        :: admitted_cors_headers request
      in
      Http.Response.not_modified ~headers reqd
  | `Body (etag, encoded_body, encoding_headers) ->
      let headers =
        ("etag", etag)
        :: ("cache-control", Http.Response.json_revalidate_cache_control)
        :: ("vary", "accept")
        :: admitted_cors_headers request
        @ encoding_headers
      in
      Http.Response.bytes ~status:`OK ~headers
        ~content_type:(graphql_content_type ~prefers_graphql_response)
        encoded_body reqd

(* RFC the-registry-knows-who-reads-each-field §3.4: the client the request's
   headers name goes into the Hive usage record. *)
let graphql_usage_client request =
  Graphql_api.usage_client_of_headers
    (Httpun.Headers.get request.Httpun.Request.headers)

(* RFC the-registry-knows-who-reads-each-field §3.5 「찾기」 2: the Dashboard
   bundle this server serves answers a document id. *)
let find_graphql_document = Dashboard_graphql_documents.find

let handle_get_graphql state request reqd =
  let prefers_graphql_response = prefers_graphql_response_json request in
  match
    Graphql_api.request_document
      ~query:(Server_utils.query_param request "query")
      ~document_id:(Server_utils.query_param request "documentId")
  with
  | None ->
      if get_without_query_wants_json_error request then
        let body =
          Yojson.Basic.to_string
            (`Assoc
               [
                 ( "errors",
                   `List
                     [
                       `Assoc [ ("message", `String "Missing query parameter") ];
                     ] );
               ])
        in
        respond_graphql_no_store ~prefers_graphql_response request reqd
          `Bad_request body
      else handle_get_graphql_playground request reqd
  | Some (Error response) ->
      respond_graphql_no_store_payload ~prefers_graphql_response request reqd
        `Bad_request response.Graphql_api.http_payload
  | Some (Ok document) ->
      with_graphql_caller reqd @@ fun caller reads_keeper board_reader reads_attachment authz_state ->
      match Graphql_api.document_query ~find_document:find_graphql_document document with
      | Error response ->
          respond_graphql_no_store_payload ~prefers_graphql_response request reqd
            (graphql_effective_status ~prefers_graphql_response response
              :> Httpun.Status.t)
            response.Graphql_api.http_payload
      | Ok query ->
      let operation_name =
        match Server_utils.query_param request "operationName" with
        | None | Some "" -> None
        | Some name -> Some name
      in
      let variables_res =
        match Server_utils.query_param request "variables" with
        | None | Some "" -> Ok None
        | Some raw ->
            (match Safe_ops.parse_json_safe ~context:"graphql_variables" raw with
             | Error msg -> Error msg
             | Ok (`Assoc _ as obj) -> Ok (Some obj)
             | Ok `Null -> Ok None
             | Ok _ -> Error "variables must be a JSON object")
      in
      (match variables_res with
       | Error msg ->
           let body =
             Yojson.Basic.to_string
               (`Assoc
                  [ ("errors", `List [ `Assoc [ ("message", `String msg) ] ]) ])
           in
           respond_graphql_no_store ~prefers_graphql_response request reqd
             `Bad_request body
       | Ok variables_json ->
           let scope = Mcp_server.workspace_scope state in
           let config = scope.Mcp_server.config in
           let observer_instance_id = Server_observer_scope.instance_id scope in
           let response =
             Graphql_api.handle_query_http
               ~config
               ~caller
               ~read_cache_stats:Dashboard_cache.stats_snapshot
               ~keeper_costs:(read_keeper_costs ~config)
               ~runtime_probe:read_runtime_probe
               ~tool_series:(read_tool_series ~config)
               ~models_metrics:(read_models_metrics ~config)
               ~reads_keeper
               ~board_reader
               ~reads_attachment
               ~authz_state
               ~observer_instance_id
               ?usage_client:(graphql_usage_client request)
               ?document_id:(Graphql_api.document_id_of document)
               ~allow_mutations:false
               ?variables_json
               ?operation_name
               ~query
               ()
           in
           let status =
             graphql_effective_status ~prefers_graphql_response response
           in
           (match status with
            | `OK ->
                if response.has_errors then
                  respond_graphql_no_store_payload ~prefers_graphql_response
                    request reqd `OK response.http_payload
                else
                  respond_graphql_cached ~prefers_graphql_response request reqd
                    response.http_payload
            | `Bad_request ->
                respond_graphql_no_store_payload ~prefers_graphql_response
                  request reqd `Bad_request response.http_payload))

let handle_post_graphql state request reqd =
  let prefers_graphql_response = prefers_graphql_response_json request in
  with_graphql_caller reqd
  @@ fun caller reads_keeper board_reader reads_attachment authz_state ->
  let scope = Mcp_server.workspace_scope state in
  let config = scope.Mcp_server.config in
  let observer_instance_id = Server_observer_scope.instance_id scope in
  Http.Request.read_body_async reqd (fun body_str ->
    let response =
      Graphql_api.handle_request_http ~config ~caller
        ~read_cache_stats:Dashboard_cache.stats_snapshot
        ~keeper_costs:(read_keeper_costs ~config)
        ~runtime_probe:read_runtime_probe
        ~tool_series:(read_tool_series ~config)
        ~models_metrics:(read_models_metrics ~config) ~reads_keeper
        ~board_reader ~reads_attachment ~authz_state ~observer_instance_id
        ?usage_client:(graphql_usage_client request)
        ~find_document:find_graphql_document body_str
    in
    let status =
      (graphql_effective_status ~prefers_graphql_response response
        :> Httpun.Status.t)
    in
    respond_graphql_no_store_payload ~prefers_graphql_response request reqd
      status response.http_payload
  )

let handle_graphql state request reqd =
  match Http.Request.method_ request with
  | `GET | `HEAD -> handle_get_graphql state request reqd
  | `POST -> handle_post_graphql state request reqd
  | `PUT | `DELETE | `CONNECT | `OPTIONS | `TRACE | `Other _ ->
    Http.Response.method_not_allowed ~allow:[ `GET; `HEAD; `POST ] reqd

module Graphql_transport_for_testing = struct
  let inline_encode_max_bytes = graphql_inline_encode_max_bytes
  let is_small_graphql_json = is_small_graphql_json

  type compressed_cache = graphql_compressed_cache

  let create_compressed_cache = create_graphql_compressed_cache
  let compress_with_cache = compress_graphql_body_with_cache
  let compressed_cache_stats = compressed_cache_stats
end
