module Http = Http_server_eio
module A = Server_request_authority

let escaped text =
  let buffer = Buffer.create (String.length text) in
  Cmarkit_html.buffer_add_html_escaped_string buffer text;
  Buffer.contents buffer
;;

(* 'self' names nothing for a document without an origin, so the policy and the
   button carry the whole address. *)
let frame_url () =
  Option.map
    (fun authority ->
       Printf.sprintf "%s://%s%s"
         (A.scheme_to_string (A.scheme authority)) (A.rendered authority)
         Server_page_frame.shared_path)
    (A.current ())
;;

(* The still frame inherits this policy, so it admits what the page carries. *)
let policy ~nonce frame =
  Printf.sprintf
    "sandbox allow-scripts; default-src 'none'; script-src %s; style-src 'unsafe-inline'; \
     img-src data:; font-src data:; media-src data:; frame-src %s; base-uri 'none'; \
     form-action 'none'; frame-ancestors 'none'"
    (Csp_nonce.source nonce) (Option.value frame ~default:"'none'")
;;

(* The dashboard says the same beside its button (artifact-scripted-page.ts). *)
let controls frame =
  Printf.sprintf
    {|<header><p>이 페이지의 스크립트를 실행합니다. 브라우저에 따라 페이지 내용, 여기에 입력한 글, IP 주소가 밖으로 전송될 수 있습니다.</p><button data-fill hidden>전체 화면</button><button data-frame="%s" hidden>움직이기</button></header>
<p role="alert" hidden></p>|}
    (escaped frame)
;;

let document ~nonce ~title ~page frame =
  let title = escaped title in
  String.concat ""
    [ {|<!doctype html><html lang="ko"><head><meta charset="utf-8">|}
    ; {|<meta name="viewport" content="width=device-width, initial-scale=1">|}
    ; "<title>"; title; "</title><style>"; Shared_scripted_page_source.style; "</style></head><body>"
    ; Option.fold frame ~none:"" ~some:controls
    ; {|<iframe sandbox="" title="|}; title; {|" srcdoc="|}; escaped page; {|"></iframe>|}
    ; (match frame with
       | None -> ""
       | Some (_ : string) ->
         String.concat ""
           [ "<script "; Csp_nonce.attribute nonce; ">"; Shared_scripted_page_source.script; "</script>" ])
    ; "</body></html>"
    ]
;;

let respond ~title ~page reqd =
  let nonce = Csp_nonce.draw () in
  let frame = frame_url () in
  Http.Response.html
    ~headers:
      ([ "x-content-type-options", "nosniff"; "referrer-policy", "no-referrer" ]
       @ Csp_nonce.html_headers ~policy:(policy ~nonce frame))
    (document ~nonce ~title ~page frame) reqd
;;
