(* The IDE's language server socket outlives the request that opened it. The
   production route judges the upgrade on a loopback connection, and the socket
   closes once the session that opened it has ended: at the client's next
   message, at the next frame the server would send, and on the clock when
   neither comes. The VM terminal takes the same upgrade path and only
   chooses the Keeper after the socket is open. *)

open Alcotest
module F = Masc_test_rbac_fixture
module Frame = Ws_direct_core.Frame

(* Bounds a hang only; no case waits for it. *)
let patience_s = 60.0

(* Longer than any frame these cases read. *)
let max_frame_bytes = 64 * 1024

type heard =
  | Message of Yojson.Safe.t
  | Closed of int option

type service = Language_server | Vm_terminal

let upgrade_request service credentials =
  let header (name, value) = Printf.sprintf "%s: %s\r\n" name value in
  let path = match service with
    | Language_server -> Server_auth.ide_lsp_upgrade_path
    | Vm_terminal -> "/api/v1/infra/sandboxes/workspace-pool/terminal"
  in
  Printf.sprintf "GET %s HTTP/1.1\r\n" path
  ^ String.concat ""
      (List.map header
         ([ "Host", "127.0.0.1"
          ; "Upgrade", "websocket"
          ; "Connection", "Upgrade"
          ; "Sec-WebSocket-Version", "13"
          ; "Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="
          ]
          @ credentials))
  ^ "\r\n"
;;

(* The status line of the answer. The reader is then at the first frame. *)
let read_answer reader =
  let status = Eio.Buf_read.line reader in
  while not (String.equal (Eio.Buf_read.line reader) "") do
    ()
  done;
  status
;;

(* A client has to mask its frames; a mask of zeroes leaves the text as it is. *)
let client_frame text =
  Frame.to_string ~mask:(String.make 4 '\000') (Frame.of_string Frame.Opcode.Text text)
;;

(* A length over 125 is 126 in its one byte, and the two bytes behind it. *)
let next_frame reader =
  let opcode = Eio.Buf_read.uint8 reader land 0x0f in
  let length =
    match Eio.Buf_read.uint8 reader with
    | 126 -> Eio.Buf_read.BE.uint16 reader
    | length -> length
  in
  let payload = Eio.Buf_read.take length reader in
  match Frame.Opcode.of_int opcode with
  | Ok Frame.Opcode.Text -> Message (Yojson.Safe.from_string payload)
  | Ok Frame.Opcode.Close ->
    Closed (if length < 2 then None else Some (String.get_uint16_be payload 0))
  | Ok Frame.Opcode.(Continuation | Binary | Ping | Pong) | Error (_ : int) ->
    failf "the server sent a frame with opcode %#x" opcode
;;

(* The production accept loop and router, with the one route under test, which
   reads the time from [route_clock]. *)
let serve ~service ~clock ~route_clock ~socket =
  let authority =
    match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "the loopback authority is malformed"
  in
  Eio.Switch.run (fun sw ->
    let router = Masc.Http_server_eio.Router.create () in
    let router = match service with
      | Language_server -> Server_ide_lsp_proxy.add_routes ~transport_sw:sw ~clock:route_clock router
      | Vm_terminal ->
        Server_dashboard_http_infra_sandboxes.add_routes ~sw ~transport_sw:sw ~clock:route_clock router
    in
    Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label:"language server socket test"
      ~request_handler:(fun _addr (gluten_reqd : Httpun.Reqd.t Gluten.Reqd.t) ->
        let reqd = Masc.Http_reqd.of_gluten gluten_reqd in
        Server_request_authority.with_current authority (fun () ->
          Masc.Http_server_eio.Router.dispatch router (Masc.Http_reqd.request reqd) reqd)))
;;

(* Opens the socket as the Admin. [say] sends a message on it and [hear] waits
   for the server's next frame. [mock] is the clock of the route, and without
   it the route has the one of the system. *)
let with_socket ?mock ?(service = Language_server) run =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let route_clock =
    match mock with
    | Some (mock : Eio_mock.Clock.t) -> (mock :> float Eio.Time.clock_ty Eio.Resource.t)
    | None -> clock
  in
  let mono_clock = Eio.Stdenv.mono_clock env in
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  F.with_fixture
  @@ fun (fx : F.t) ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env ~net ~clock ~mono_clock ~sw
  @@ fun () ->
  Masc.Board.reset_global_for_test ();
  Masc.Board_dispatch.reset_for_test ();
  Server_auth.publish_server_state
    (Masc.Mcp_server.create_state_eio ~sw ~proc_mgr:(Eio.Stdenv.process_mgr env) ~fs ~clock
       ~mono_clock ~net ~base_path:fx.base_path);
  Fun.protect ~finally:Server_auth.clear_server_state
  @@ fun () ->
  let socket = Eio.Net.listen ~backlog:1 ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  Eio.Time.with_timeout_exn clock patience_s
  @@ fun () ->
  Eio.Fiber.first
    (fun () -> serve ~service ~clock ~route_clock ~socket)
    (fun () ->
       Eio.Switch.run
       @@ fun client_sw ->
       let flow = Eio.Net.connect ~sw:client_sw net (Eio.Net.listening_addr socket) in
       let credentials = match service with
         | Language_server -> F.admin_headers fx
         | Vm_terminal -> F.admin_headers ~origin:"http://127.0.0.1:8935" fx
       in
       Eio.Flow.copy_string (upgrade_request service credentials) flow;
       let reader = Eio.Buf_read.of_flow ~max_size:max_frame_bytes flow in
       check string "the Admin's upgrade" "HTTP/1.1 101 Switching Protocols" (read_answer reader);
       run fx
         ~say:(fun text -> Eio.Flow.copy_string (client_frame text) flow)
         ~hear:(fun () -> next_frame reader))
;;

let sign_out (fx : F.t) ~user_id session =
  match
    Authz_browser_session.sign_out fx.zone ~user_id
      (Authz_browser_session.Cookie.session_id session)
  with
  | Ok () -> ()
  | Error error -> fail (Authz_write.error_to_string error)
;;

let heard_message what = function
  | Message json -> json
  | Closed _ -> failf "%s: the server closed the socket" what
;;

let check_closed what = function
  | Closed _ -> ()
  | Message json -> failf "%s: the server sent %s" what (Yojson.Safe.to_string json)
;;

let status_request id = Printf.sprintf {|{"jsonrpc":"2.0","id":%d,"method":"masc/lspStatus"}|} id
let status_notification = {|{"jsonrpc":"2.0","method":"masc/lspStatus"}|}

let check_answered ~say ~hear what id =
  say (status_request id);
  let answer = heard_message what (hear ()) in
  check int what id Yojson.Safe.Util.(answer |> member "id" |> to_int)
;;

let test_a_message_after_the_sign_out_closes_the_socket () =
  with_socket (fun (fx : F.t) ~say ~hear ->
    check_answered ~say ~hear "the signed-in Admin is answered" 1;
    sign_out fx ~user_id:fx.worker_user_id fx.worker_session;
    check_answered ~say ~hear "another person's sign-out ends nothing" 2;
    sign_out fx ~user_id:fx.admin_user_id fx.admin_session;
    (* A notification gets no answer, so no frame out could close the socket
       here: the message itself has to be judged. *)
    say status_notification;
    check_closed "a message after the sign-out" (hear ()))
;;

(* Answers [initialize]. It holds back the diagnostics of an opened document
   until its own file is gone, so the test decides what has ended by the time
   it speaks. *)
let language_server =
  {|#!/usr/bin/env python3
import json, os, sys, time

def receive():
    length = 0
    for line in iter(sys.stdin.buffer.readline, b"\r\n"):
        if not line:
            sys.exit()
        name, value = line.split(b":", 1)
        if name == b"Content-Length":
            length = int(value)
    return json.loads(sys.stdin.buffer.read(length))

def send(message):
    body = json.dumps(dict(message, jsonrpc="2.0")).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
    sys.stdout.buffer.flush()

while True:
    message = receive()
    if message["method"] == "initialize":
        send({"id": message["id"], "result": {"capabilities": {}}})
    elif message["method"] == "textDocument/didOpen":
        while os.path.exists(sys.argv[0]):
            time.sleep(0.01)
        send({"method": "textDocument/publishDiagnostics", "params": {"diagnostics": []}})
|}
;;

let document_opened =
  {|{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"a.py"}}}|}
;;

(* The client says nothing after the sign-out, so the only frame that can end
   the socket is the one the server is about to send. *)
let test_what_the_language_server_says_after_the_sign_out_is_not_sent () =
  with_socket (fun (fx : F.t) ~say ~hear ->
    let command, (_ : string list) =
      Lsp_process_manager.command_of_language Lsp_process_manager.Python
    in
    let bin = Filename.concat fx.root "bin" in
    let server = Filename.concat bin command in
    Unix.mkdir bin 0o700;
    Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_binary ] 0o700 server (fun out ->
      Out_channel.output_string out language_server);
    Masc_test_deps.with_process_env "PATH"
      (Some (bin ^ ":" ^ Sys.getenv "PATH"))
      (fun () ->
         say document_opened;
         let status = heard_message "the start of the language server" (hear ()) in
         check bool "the language server started" true
           Yojson.Safe.Util.(
             status |> member "params" |> member "langs" |> index 0 |> member "connected" |> to_bool);
         sign_out fx ~user_id:fx.admin_user_id fx.admin_session;
         Sys.remove server;
         check_closed "the diagnostics after the sign-out" (hear ())))
;;

(* Nobody says anything after the sign-out, so only the clock can end the
   socket. The answer to a message shows that the check of the first interval
   left it open and that the next one is being waited for. *)
let test_a_quiet_socket_ends_on_the_clock () =
  let mock = Eio_mock.Clock.make () in
  let interval_s = Server_mcp_transport_http_headers.sse_ping_interval_s in
  with_socket ~mock (fun (fx : F.t) ~say ~hear ->
    check_answered ~say ~hear "the signed-in Admin is answered" 1;
    Eio_mock.Clock.set_time mock interval_s;
    check_answered ~say ~hear "a check while signed in ends nothing" 2;
    sign_out fx ~user_id:fx.admin_user_id fx.admin_session;
    Eio_mock.Clock.set_time mock (2.0 *. interval_s);
    check_closed "the check after the sign-out" (hear ()))
;;

let test_terminal_authority () =
  let verify prepare expected =
    with_socket ~service:Vm_terminal (fun (fx : F.t) ~say ~hear ->
      (* The terminal has already returned 101. It must judge the named
         Keeper against the current session before reading the pool. *)
      prepare fx;
      say {|{"type":"open","worker":"managed","keeper":"pilot","generation":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","revision":"old","confirmed":true}|};
      match hear () with
      | Message _ -> fail "a denied request received data"
      | Closed code -> check (option int) "terminal close status" (Some expected) code)
  in
  let operator fx = F.register_operator_keeper fx "pilot" in
  verify (fun fx ->
    F.create_person_keeper fx ~owner:fx.admin_user_id ~keeper_id:"my-pilot" ~engine_name:"pilot") 4403;
  verify (fun fx ->
    operator fx;
    sign_out fx ~user_id:fx.admin_user_id fx.admin_session) 4403;
  (* An authorized operator reaches the separate check for an up-to-date
     selection. There is deliberately no assigned VM in this workspace. *)
  verify (fun fx ->
    operator fx;
    let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:fx.base_path in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun out -> output_string out "[runtime]\n")) 4409
;;

let () =
  run "ide_lsp_socket_access"
    [ "VM terminal", [test_case "judge the Keeper and session after HTTP 101" `Quick test_terminal_authority]
    ; ( "after the sign-out"
      , [ test_case "a message closes the socket" `Quick
            test_a_message_after_the_sign_out_closes_the_socket
        ; test_case "what the language server says is not sent" `Quick
            test_what_the_language_server_says_after_the_sign_out_is_not_sent
        ; test_case "a quiet socket ends on the clock" `Quick
            test_a_quiet_socket_ends_on_the_clock
        ] )
    ]
;;
