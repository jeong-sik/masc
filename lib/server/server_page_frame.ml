(* See the interface. The document and its policy are files, so that the
   browser check (dashboard/e2e/page-frame.mjs) opens what the server answers. *)

module Http = Http_server_eio

let path = Dashboard_link.under_root ^ "page-frame"
let shared_path = "/shared/page-frame"

let policy_of_lines text =
  String.split_on_char '\n' text
  |> List.filter (fun directive -> not (String.equal directive ""))
  |> String.concat "; "
;;

let policy = policy_of_lines Page_frame_source.policy

(* No address, not even by WebRTC, which connect-src does not cover. Chromium
   reads it; a browser that does not know the header ignores it. *)
let connection_allowlist = "connection-allowlist", "()"

let answer ~policy reqd =
  Http.Response.html
    ~headers:
      [ "cache-control", "no-store"
      ; "content-security-policy", policy
      ; connection_allowlist
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ; "x-dns-prefetch-control", "off"
      ]
    Page_frame_source.document reqd
;;

let respond = answer ~policy:(policy ^ "; frame-ancestors 'self'")
let respond_shared = answer ~policy
