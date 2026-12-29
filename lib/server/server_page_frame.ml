(* See the interface. *)

module Http = Http_server_eio

let path = Dashboard_link.under_root ^ "page-frame"

let policy =
  "sandbox allow-scripts; default-src 'none'; frame-ancestors 'self'; \
   base-uri 'none'; form-action 'none'; connect-src 'none'; frame-src 'none'; \
   script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; \
   media-src data:; webrtc 'block'"
;;

(* No address, not even by WebRTC, which connect-src does not cover. Chromium
   reads it; a browser that does not know the header ignores it. *)
let connection_allowlist = "connection-allowlist", "()"

let document = {|<!doctype html><meta charset="utf-8"><title>페이지 미리보기</title>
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
  parent.postMessage({kind:'masc-page-frame-v1', id:location.hash.slice(1)},
    new URL(location.href).origin, [port2]);
}
</script>|}

let respond reqd =
  Http.Response.html
    ~headers:
      [ "cache-control", "no-store"
      ; "content-security-policy", policy
      ; connection_allowlist
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ; "x-dns-prefetch-control", "off"
      ]
    document reqd
;;
