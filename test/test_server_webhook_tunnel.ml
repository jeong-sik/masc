open Alcotest

module Tunnel = Server_webhook_tunnel
module Authority = Server_request_authority
module Ingress = Server_http_ingress

let test_configured_origin () =
  List.iter
    (fun (value, expected) ->
      Masc_test_deps.with_http_base_url (Some value) (fun () ->
        check (option string) "registration and discovery agree" expected
          (Tunnel.configured_public_https_origin ())))
    [ "https://events.example.org/", Some "https://events.example.org"
    ; "https://intranet", None
    ; "https://127.0.0.1:1234", None
    ; "http://events.example.org", None
    ]
;;

let test_parse_cloudflared_origin () =
  let sample =
    String.concat
      "\n"
      [ "2026-12-14T00:00:00Z INF Thank you for trying Cloudflare Tunnel. See https://developers.cloudflare.com/cloudflare-one/"
      ; "2026-12-14T00:00:01Z INF +------------------------------------------------------------+"
      ; "2026-12-14T00:00:01Z INF |  https://gentle-river-sunset-42.trycloudflare.com          |"
      ; "2026-12-14T00:00:01Z INF +------------------------------------------------------------+"
      ]
  in
  check
    (option string)
    "extracts quick tunnel origin"
    (Some "https://gentle-river-sunset-42.trycloudflare.com")
    (Tunnel.parse_cloudflared_origin sample);
  check
    (option string)
    "rejects spoofed suffix"
    None
    (Tunnel.parse_cloudflared_origin "https://gentle-river.trycloudflare.com.evil.example/path");
  check
    (option string)
    "rejects userinfo"
    None
    (Tunnel.parse_cloudflared_origin "https://user@gentle-river.trycloudflare.com");
  check
    (option string)
    "rejects http"
    None
    (Tunnel.parse_cloudflared_origin "http://gentle-river.trycloudflare.com");
  check
    (option string)
    "rejects percent-encoded suffix"
    None
    (Tunnel.parse_cloudflared_origin "https://gentle-river.trycloudflare.com%2eattacker.com");
  check
    (option string)
    "rejects nested subdomain"
    None
    (Tunnel.parse_cloudflared_origin "https://a.b.trycloudflare.com")
;;

let test_parse_tailscale_funnel_origin () =
  let sample =
    String.concat
      "\n"
      [ "Available on the internet:"
      ; "https://macbook-pro.tail12345.ts.net/"
      ; "|-- proxy http://127.0.0.1:8935"
      ]
  in
  check
    (option string)
    "extracts ts.net origin"
    (Some "https://macbook-pro.tail12345.ts.net")
    (Tunnel.parse_tailscale_funnel_origin sample);
  check
    (option string)
    "preserves non-default funnel port"
    (Some "https://macbook-pro.tail12345.ts.net:8443")
    (Tunnel.parse_tailscale_funnel_origin
       "Available on the internet: https://macbook-pro.tail12345.ts.net:8443/");
  check
    (option string)
    "rejects port 0"
    None
    (Tunnel.parse_tailscale_funnel_origin "https://macbook.tail12345.ts.net:0/");
  check
    (option string)
    "rejects spoofed suffix"
    None
    (Tunnel.parse_tailscale_funnel_origin "https://macbook.tail12345.ts.net.attacker.com")
;;

let test_webhook_tunnel_scope_predicate () =
  let mk meth target = Httpun.Request.create meth target in
  check
    bool
    "allows signed webhook POST"
    true
    (Ingress.is_webhook_tunnel_allowed_request
       (mk `POST "/api/v1/lane-webhooks/webhook/github-events"));
  (* The dashboard writes the same addresses (addon-webhooks.test.ts). *)
  List.iter
    (fun (installation_id, segment) ->
       let address =
         Masc.Lane_webhook_config.endpoint_path ~installation_id ~binding_id:"receive"
       in
       check
         string
         "the address of an installation"
         (Printf.sprintf "/api/v1/lane-webhooks/%s/receive" segment)
         address;
       check
         bool
         ("allows " ^ address)
         true
         (Ingress.is_webhook_tunnel_allowed_request (mk `POST address)))
    [ "kitchen:radio", "kitchen:radio"
    ; "회의봇", "%ED%9A%8C%EC%9D%98%EB%B4%87"
    ; "R&D's 50%?", "R&D's%2050%25%3F"
    ];
  let refused =
    [ `GET, "/"
    ; `GET, "/dashboard"
    ; `POST, "/mcp"
    ; `POST, "/graphql"
    ; `POST, "/api/v1/lane-addons/webhook-tunnel/stop"
    ; `POST, "/api/v1/lane-addons/webhook-poke"
    ; `GET, "/api/v1/lane-webhooks/webhook/github-events"
    ; `OPTIONS, "/api/v1/lane-webhooks/webhook/github-events"
    ; `POST, "/api/v1/lane-webhooks/webhook/github-events?foo=1"
    ; `POST, "/api/v1/lane-webhooks/webhook/github-events#frag"
    ; `POST, "/api/v1/lane-webhooks/webhook/github-events/extra"
    ; `POST, "/api/v1/lane-webhooks/webhook/"
    ; `POST, "/api/v1/lane-webhooks/../secrets"
    ; `POST, "/api/v1/lane-webhooks/webhook/%2e%2e"
    ; `POST, "/api/v1/lane-webhooks/webhook/a%2fb"
    ]
  in
  List.iter
    (fun (meth, target) ->
       check
         bool
         (Printf.sprintf "refuses %s %s" (Httpun.Method.to_string meth) target)
         false
         (Ingress.is_webhook_tunnel_allowed_request (mk meth target)))
    refused
;;

let test_detect_binary_in_path () =
  let root = Filename.temp_dir "webhook-tunnel-path-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let exe_path = Filename.concat root "fake-cloudflared" in
       let non_exe_path = Filename.concat root "not-executable" in
       let subdir = Filename.concat root "dir-bin" in
       Out_channel.with_open_bin exe_path (fun oc -> output_string oc "#!/bin/sh\n");
       Unix.chmod exe_path 0o755;
       Out_channel.with_open_bin non_exe_path (fun oc -> output_string oc "plain");
       Unix.chmod non_exe_path 0o644;
       Unix.mkdir subdir 0o755;
       check
         (option string)
         "finds executable file"
         (Some exe_path)
         (Tunnel.detect_binary_in_path ~path_env:root "fake-cloudflared");
       check
         (option string)
         "skips non-executable file"
         None
         (Tunnel.detect_binary_in_path ~path_env:root "not-executable");
       check
         (option string)
         "skips directory with same name"
         None
         (Tunnel.detect_binary_in_path ~path_env:root "dir-bin");
       check
         (option string)
         "rejects slash in name"
         None
         (Tunnel.detect_binary_in_path ~path_env:root "../fake-cloudflared"))
;;

let read_http_response reader =
  let status_line = Eio.Buf_read.line reader in
  let rec read_headers content_length =
    match Eio.Buf_read.line reader with
    | "" -> content_length
    | line ->
      (match String.index_opt line ':' with
       | Some colon
         when String.lowercase_ascii (String.sub line 0 colon) = "content-length" ->
         let raw = String.sub line (colon + 1) (String.length line - colon - 1) in
         read_headers (int_of_string_opt (String.trim raw))
       | Some _ | None -> read_headers content_length)
  in
  match read_headers None with
  | Some len -> status_line, Eio.Buf_read.take len reader
  | None -> failf "missing content-length after %S" status_line
;;

let send_http1 ~request_handler ~raw_request =
  Eio_main.run (fun _env ->
    Eio.Switch.run (fun sw ->
      let server_fd, client_fd = Unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0 in
      let client_addr : Eio.Net.Sockaddr.stream =
        `Tcp (Eio.Net.Ipaddr.V4.loopback, 55555)
      in
      let error_handler _addr ?request:_ _err _respond = () in
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Eio.Switch.run (fun conn_sw ->
          let flow =
            Eio_unix.Net.import_socket_stream ~sw:conn_sw ~close_unix:true server_fd
          in
          Masc.Http_reqd.with_connection_switch conn_sw (fun () ->
            Httpun_eio.Server.create_connection_handler
              ~sw:conn_sw
              ~request_handler
              ~error_handler
              client_addr
              flow));
        `Stop_daemon);
      let client_flow =
        Eio_unix.Net.import_socket_stream ~sw ~close_unix:true client_fd
      in
      let reader = Eio.Buf_read.of_flow client_flow ~max_size:(1 lsl 16) in
      Eio.Flow.copy_string raw_request client_flow;
      read_http_response reader))
;;

let send_http1_via_ingress ~trust_policy ~routes ~raw_request =
  send_http1 ~request_handler:(Ingress.http1_handler ~trust_policy routes) ~raw_request
;;

let json_string_field key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let start_fixture script =
  let root = Unix.realpath (Filename.temp_dir "webhook-provider-" "") in
  let previous_path = Option.value ~default:"" (Sys.getenv_opt "PATH") in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" previous_path;
      Fs_compat.remove_tree root)
    (fun () ->
       let exe = Filename.concat root "cloudflared" in
       Out_channel.with_open_bin exe (fun oc ->
         output_string oc "#!/bin/sh\n";
         output_string oc script);
       Unix.chmod exe 0o700;
       Unix.putenv "PATH" root;
       Tunnel.start ~provider:Tunnel.Cloudflared ~local_target:"http://127.0.0.1:8935" ())
;;

let test_provider_with_another_domain () =
  let done_ = Atomic.make false in
  let domain =
    Domain.spawn (fun () ->
      while not (Atomic.get done_) do Unix.sleepf 0.01 done)
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set done_ true;
      Domain.join domain;
      Tunnel.stop ())
    (fun () ->
       (match start_fixture "echo 'https://ci-foreground.trycloudflare.com'; exec /bin/sleep 30" with
        | Ok () -> ()
        | Error err -> fail (Tunnel.start_error_to_string err));
       check (option string) "foreground child starts" (Some "running")
         (json_string_field "state" (Tunnel.status_json ()));
       Tunnel.stop ();
       Tunnel.stop ();
       check (option string) "repeated stop is safe" (Some "stopped")
         (json_string_field "state" (Tunnel.status_json ())))
;;

let test_banner_then_immediate_exit () =
  Fun.protect
    ~finally:Tunnel.stop
    (fun () ->
       (match start_fixture "echo 'https://ci-exited.trycloudflare.com' >&2; exit 7" with
        | Error (Tunnel.Start_failed reason) ->
          check bool "reported the child exit" true
            (String.starts_with ~prefix:"Cloudflare Quick Tunnel exited" reason
             || String.starts_with ~prefix:"tunnel process exited" reason)
        | Error ((Tunnel.Already_starting | Different_provider_running _ | Binary_not_found _
                 | Invalid_local_target _ | Cancelled) as err) -> fail (Tunnel.start_error_to_string err)
        | Ok () -> fail "a child that exited after its banner was reported as running");
       check (option string) "exited child is stopped" (Some "stopped")
         (json_string_field "state" (Tunnel.status_json ()));
       check bool "exited child never becomes active" true
         (Option.is_none (Authority.current_webhook_tunnel_origin ())))
;;

let test_supervised_lifecycle_and_ingress_scope () =
  let trust_policy =
    match
      Authority.make_trust_policy
        ~bind_host:"127.0.0.1"
        ~bind_port:8935
        ~https_port:None
        ~explicit_base_url:None
    with
    | Ok policy -> policy
    | Error err -> fail (Authority.trust_policy_error_to_string err)
  in
  let non_webhook_hits = ref 0 in
  let webhook_hits = ref 0 in
  let observed_loopback = ref true in
  let respond_ok body reqd =
    Masc.Http_reqd.respond_with_string
      reqd
      (Httpun.Response.create
         ~headers:
           (Httpun.Headers.of_list
              [ "content-type", "text/plain"
              ; "content-length", string_of_int (String.length body)
              ])
         `OK)
      body
  in
  let receive _req reqd =
    incr webhook_hits;
    observed_loopback := Authority.current_peer_is_loopback ();
    respond_ok "accepted" reqd
  in
  let deliver = send_http1 ~request_handler:(Ingress.webhook_http1_handler ~trust_policy ~receive) in
  let routes =
    Masc.Http_server_eio.Router.create ()
    |> Server_route.get Server_route.Always_public "/dashboard" (fun _req reqd ->
      incr non_webhook_hits;
      respond_ok "dashboard" reqd)
    |> Server_route.post Server_route.Always_public "/mcp" (fun _req reqd ->
      incr non_webhook_hits;
      respond_ok "mcp" reqd)
    |> Server_route.prefix_post
         Server_route.Always_public
         "/api/v1/lane-webhooks/"
         receive
  in
  Fun.protect
    ~finally:(fun () -> Tunnel.stop ())
    (fun () ->
       Tunnel.stop ();
       (match
          start_fixture "echo 'INF | https://ci-live-tunnel.trycloudflare.com |' >&2; exec /bin/sleep 30"
        with
        | Ok () -> ()
        | Error err -> fail (Tunnel.start_error_to_string err));
       let status = Tunnel.status_json () in
       check (option string) "running state" (Some "running")
         (json_string_field "state" status);
       check (option string) "effective origin"
         (Some "https://ci-live-tunnel.trycloudflare.com")
         (json_string_field "effective_public_origin" status);
       check (option string) "effective source" (Some "tunnel")
         (json_string_field "effective_source" status);
       let dash_status, dash_body =
         send_http1_via_ingress
           ~trust_policy
           ~routes
           ~raw_request:
             "GET /dashboard HTTP/1.1\r\nHost: ci-live-tunnel.trycloudflare.com\r\n\r\n"
       in
       check bool "GET /dashboard refused with 403" true
         (String.starts_with ~prefix:"HTTP/1.1 403" dash_status);
       check (option string) "scope refused error code"
         (Some "webhook_tunnel_scope_refused")
         (json_string_field "error_code" (Yojson.Safe.from_string dash_body));
       let mcp_status, _mcp_body =
         send_http1_via_ingress
           ~trust_policy
           ~routes
           ~raw_request:
             "POST /mcp HTTP/1.1\r\nHost: ci-live-tunnel.trycloudflare.com\r\nContent-Length: 0\r\n\r\n"
       in
       check bool "POST /mcp refused with 403" true
         (String.starts_with ~prefix:"HTTP/1.1 403" mcp_status);
       check int "non-webhook handlers never ran" 0 !non_webhook_hits;
       let delivery =
         "POST /api/v1/lane-webhooks/webhook/github-events HTTP/1.1\r\nHost: ci-live-tunnel.trycloudflare.com\r\nContent-Length: 2\r\n\r\n{}"
       in
       let hook_status, hook_body = deliver ~raw_request:delivery in
       check bool "POST /api/v1/lane-webhooks/... admitted" true
         (String.starts_with ~prefix:"HTTP/1.1 200" hook_status);
       check string "webhook handler replied" "accepted" hook_body;
       check int "webhook handler ran once" 1 !webhook_hits;
       check bool "tunneled request is never treated as loopback peer" false
         !observed_loopback;
       Tunnel.stop ();
       check bool "origin cleared on stop" true
         (Option.is_none (Authority.current_webhook_tunnel_origin ()));
       let after_status, after_body = deliver ~raw_request:delivery in
       check int "revoked receiver is not called again" 1 !webhook_hits;
       check bool "host untrusted after stop" true
         (String.starts_with ~prefix:"HTTP/1.1 400" after_status);
       check (option string) "untrusted error code"
         (Some "request_authority_untrusted")
         (json_string_field "error_code" (Yojson.Safe.from_string after_body)))
;;

let test_unexpected_exit_clears_authority () =
  Fun.protect
    ~finally:(fun () -> Tunnel.stop ())
    (fun () ->
       Tunnel.stop ();
       (match
          start_fixture "echo 'https://ci-short-lived.trycloudflare.com' >&2; /bin/sleep 0.25; exit 7"
        with
        | Ok () -> ()
        | Error err -> fail (Tunnel.start_error_to_string err));
       let deadline = Unix.gettimeofday () +. 3.0 in
       let rec wait_stopped () =
         let status = Tunnel.status_json () in
         match json_string_field "state" status with
         | Some "stopped" -> status
         | Some _ | None ->
           if Unix.gettimeofday () >= deadline
           then fail "tunnel reaper did not observe child exit within 3s"
           else (
             Unix.sleepf 0.05;
             wait_stopped ())
       in
       let status = wait_stopped () in
       check bool "authority cleared after crash" true
         (Option.is_none (Authority.current_webhook_tunnel_origin ()));
       check (option string) "last_error records exit code"
         (Some "tunnel process exited with code 7")
         (json_string_field "last_error" status))
;;

let () =
  run
    "server_webhook_tunnel"
    [ ( "origin parsing"
      , [ test_case "cloudflared quick tunnel URL" `Quick test_parse_cloudflared_origin
        ; test_case "configured HTTPS discovery" `Quick test_configured_origin
        ; test_case "tailscale funnel URL" `Quick test_parse_tailscale_funnel_origin
        ] )
    ; ( "scope & binary discovery"
      , [ test_case "webhook-only ingress predicate" `Quick test_webhook_tunnel_scope_predicate
        ; test_case "PATH binary detection" `Quick test_detect_binary_in_path
        ] )
    ; ( "supervised lifecycle"
      , [ test_case
            "start registers scoped host, blocks dashboard/mcp, stop revokes"
            `Quick
            test_supervised_lifecycle_and_ingress_scope
        ; test_case "foreground child with a second domain" `Quick test_provider_with_another_domain
        ; test_case "startup banner followed by immediate exit" `Quick test_banner_then_immediate_exit
        ; test_case
            "unexpected child exit clears authority and records error"
            `Quick
            test_unexpected_exit_clears_authority
        ] )
    ]
;;
