(** Tests for the gRPC workspace service's unix-domain socket binding.

    The socket file is created next to the workspace under [.masc/] with
    owner-only permissions, a stale regular file does not block a fresh
    bind, a live socket is refused (EADDRINUSE -> Address_in_use), and the
    file is removed when the switch closes (Eio unlinks it). A raw unix
    connect proves the listener accepts; an h2 client over the socket does
    not exist yet. *)

module TM = Masc.Transport_metrics

let mode_of path =
  let perm = (Unix.stat path).Unix.st_perm in
  perm land 0o777

let mk_ws () =
  let root = Filename.concat (Filename.temp_dir "grpc_uds_" "") "ws" in
  Unix.mkdir root 0o700;
  root

let raw_connect path =
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    Unix.connect fd (Unix.ADDR_UNIX path))

let test_path_layout () =
  Alcotest.(check string) "socket path" "/ws/.masc/grpc.sock"
    (Grpc_uds.path ~base_path:"/ws");
  Alcotest.(check string) "relative base path" "ws/.masc/grpc.sock"
    (Grpc_uds.path ~base_path:"ws")

let test_bind_perms_accept_cleanup () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  Eio.Switch.run @@ fun sw ->
  let _socket = Grpc_uds.bind ~sw ~env ~path in
  Alcotest.(check bool) "socket file exists" true (Sys.file_exists path);
  (* The parent .masc directory is owner-only too. *)
  Alcotest.(check int) "directory perms are owner-only" 0o700
    (mode_of (Filename.dirname path));
  Alcotest.(check int) "socket perms are owner-only" 0o600 (mode_of path);
  (* A raw unix connect proves the listener accepts at the kernel level;
     an h2 client over the socket does not exist yet. *)
  raw_connect path;
  (* The second bind in the same switch is refused while the first lives. *)
  (try
    let _second = Grpc_uds.bind ~sw ~env ~path in
    Alcotest.fail "second bind on a live socket succeeded"
   with Unix.Unix_error (Unix.EADDRINUSE, _, _) -> ());
  Alcotest.(check bool) "socket still there after failed rebind" true
    (Sys.file_exists path)

let test_bind_cleanup_on_close () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  (* The switch closes when the callback returns; Eio unlinks the socket
     file with it. *)
  let () =
    Eio.Switch.run @@ fun sw ->
    let _socket = Grpc_uds.bind ~sw ~env ~path in
    Alcotest.(check bool) "bound inside the switch" true (Sys.file_exists path)
  in
  Alcotest.(check bool) "socket file removed on close" false (Sys.file_exists path)

let test_stale_regular_file_replaced () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  (* Plant a stale regular file where the socket will go. *)
  Unix.mkdir (Filename.concat root ".masc") 0o700;
  let oc = open_out_bin path in
  output_string oc "stale";
  close_out oc;
  Eio.Switch.run @@ fun sw ->
  let _socket = Grpc_uds.bind ~sw ~env ~path in
  Alcotest.(check bool) "stale file replaced by a socket" true
    ((Unix.lstat path).Unix.st_kind = Unix.S_SOCK);
  Alcotest.(check int) "replacement socket perms" 0o600 (mode_of path);
  raw_connect path

let test_dead_socket_replaced () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  (* A dead listener's file: bind a raw socket, listen, then close without
     unlinking — the file remains but refuses connections. *)
  Unix.mkdir (Filename.concat root ".masc") 0o700;
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    Unix.bind fd (Unix.ADDR_UNIX path);
    Unix.listen fd 128);
  Alcotest.(check bool) "stale socket file remains" true
    ((Unix.lstat path).Unix.st_kind = Unix.S_SOCK);
  Eio.Switch.run @@ fun sw ->
  let _socket = Grpc_uds.bind ~sw ~env ~path in
  Alcotest.(check int) "dead socket replaced" 0o600 (mode_of path);
  (* The replacement listener is live: a raw connect succeeds. *)
  raw_connect path

let test_serve_refuses_a_live_socket () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  Eio.Switch.run @@ fun sw ->
  let _live = Grpc_uds.bind ~sw ~env ~path in
  let server = Grpc_eio.Server.create () in
  (match Grpc_uds.serve ~env ~base_path:root server with
  | Error failure ->
      Alcotest.(check bool) "live socket is address-in-use" true
        (failure.kind = TM.Address_in_use)
  | Ok () -> Alcotest.fail "second serve on a live socket succeeded")

let () =
  Alcotest.run "MASC gRPC UDS binding"
    [
      ("layout", [ Alcotest.test_case "path layout" `Quick test_path_layout ]);
      ("binding", [
        Alcotest.test_case "bind, perms, accept, cleanup" `Quick test_bind_perms_accept_cleanup;
        Alcotest.test_case "close removes the socket file" `Quick test_bind_cleanup_on_close;
        Alcotest.test_case "stale regular file is replaced" `Quick test_stale_regular_file_replaced;
        Alcotest.test_case "dead socket is replaced" `Quick test_dead_socket_replaced;
        Alcotest.test_case "serve refuses a live socket" `Quick test_serve_refuses_a_live_socket;
      ]);
    ]
