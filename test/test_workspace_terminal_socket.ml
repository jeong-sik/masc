(* The VM terminal's socket outlives the request that opened it. The production
   route judges the upgrade on a loopback connection, and the terminal chooses
   the Keeper only after the socket is open. *)

open Alcotest
module F = Masc_test_rbac_fixture
module Frame = Ws_direct_core.Frame

(* Bounds a hang only; no case waits for it. *)
let patience_s = 60.0

(* Longer than any frame these cases read. *)
let max_frame_bytes = 64 * 1024

type heard =
  | Message
  | Closed of int option

let upgrade_request credentials =
  let header (name, value) = Printf.sprintf "%s: %s\r\n" name value in
  "GET /api/v1/infra/sandboxes/workspace-pool/terminal HTTP/1.1\r\n"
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
  | Ok Frame.Opcode.Text -> Message
  | Ok Frame.Opcode.Close ->
    Closed (if length < 2 then None else Some (String.get_uint16_be payload 0))
  | Ok Frame.Opcode.(Continuation | Binary | Ping | Pong) | Error (_ : int) ->
    failf "the server sent a frame with opcode %#x" opcode
;;

(* The production accept loop and router, with the one route under test. *)
let serve ~clock ~socket =
  let authority =
    match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "the loopback authority is malformed"
  in
  Eio.Switch.run (fun sw ->
    let router =
      Masc.Http_server_eio.Router.create ()
      |> Server_dashboard_http_infra_sandboxes.add_routes ~sw ~transport_sw:sw ~clock
    in
    Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label:"terminal socket test"
      ~request_handler:(fun _addr (gluten_reqd : Httpun.Reqd.t Gluten.Reqd.t) ->
        let reqd = Masc.Http_reqd.of_gluten gluten_reqd in
        Server_request_authority.with_current authority (fun () ->
          Masc.Http_server_eio.Router.dispatch router (Masc.Http_reqd.request reqd) reqd)))
;;

(* Opens the socket as the Admin. [say] sends a message on it and [hear] waits
   for the server's next frame. *)
let with_socket run =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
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
    (fun () -> serve ~clock ~socket)
    (fun () ->
       Eio.Switch.run
       @@ fun client_sw ->
       let flow = Eio.Net.connect ~sw:client_sw net (Eio.Net.listening_addr socket) in
       let credentials = F.admin_headers ~origin:"http://127.0.0.1:8935" fx in
       Eio.Flow.copy_string (upgrade_request credentials) flow;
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

let test_terminal_authority () =
  let verify prepare expected =
    with_socket (fun (fx : F.t) ~say ~hear ->
      (* The terminal has already returned 101. It must judge the named
         Keeper against the current session before reading the pool. *)
      prepare fx;
      say {|{"type":"open","worker":"managed","keeper":"pilot","generation":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","revision":"old","confirmed":true}|};
      match hear () with
      | Message -> fail "a denied request received data"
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
  run "workspace_terminal_socket"
    [ "VM terminal", [test_case "judge the Keeper and session after HTTP 101" `Quick test_terminal_authority]
    ]
;;
