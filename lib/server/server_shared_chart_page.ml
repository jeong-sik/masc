module Http = Http_server_eio

(* dashboard/dev/shared-charts-plugin.ts writes it under this name. *)
let charts_file = "shared-charts.js"

type drawing = string

let drawing () =
  match Web_dashboard.load_dashboard_asset charts_file with
  | Ok { Web_dashboard.body; version = _ } -> Ok body
  | Error error -> Error (Server_dashboard_bundle_health.unreadable_reason ~file:charts_file error)
;;

let escaped text =
  let buffer = Buffer.create (String.length text) in
  Cmarkit_html.buffer_add_html_escaped_string buffer text;
  Buffer.contents buffer
;;

(* The page takes the place of this document, so the policy admits what the
   shared view of a page without charts does, and the one script. *)
let policy nonce =
  Printf.sprintf
    "sandbox allow-scripts; default-src 'none'; script-src %s; style-src 'unsafe-inline'; \
     img-src data:; font-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    (Csp_nonce.source nonce)
;;

let document ~nonce ~title ~page ~drawing =
  let title = escaped title in
  String.concat ""
    [ {|<!doctype html><html lang="ko"><head><meta charset="utf-8">|}
    ; {|<meta name="viewport" content="width=device-width, initial-scale=1">|}
    ; "<title>"; title; "</title>"
    ; "<style>body{margin:0;height:100dvh;display:flex}iframe{flex:1;border:0;background:white}</style>"
    ; {|</head><body><iframe sandbox="" title="|}; title; {|" srcdoc="|}; escaped page; {|"></iframe>|}
    ; "<script "; Csp_nonce.attribute nonce; ">"; drawing; "\n"; Shared_chart_page_source.script; "</script>"
    ; "</body></html>"
    ]
;;

let respond ~drawing ~title ~page reqd =
  let nonce = Csp_nonce.draw () in
  Http.Response.html
    ~headers:
      ([ "x-content-type-options", "nosniff"; "referrer-policy", "no-referrer" ]
       @ Csp_nonce.html_headers ~policy:(policy nonce))
    (document ~nonce ~title ~page ~drawing) reqd
;;
