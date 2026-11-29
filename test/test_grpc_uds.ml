(** Tests for the gRPC workspace service's unix-domain socket binding.

    The socket file is created next to the workspace under [.masc/] with
    owner-only permissions, a stale file does not block a fresh bind, a
    live socket is refused (EADDRINUSE -> Address_in_use), and the file is
    removed when the scope ends. A raw unix connect proves the listener
    accepts; an h2 client over the socket does not exist yet. *)

let mode_of path =
  let perm = (Unix.stat path).Unix.st_perm in
  perm land 0o777

let mk_ws () =
  let root = Filename.concat (Filename.temp_dir "grpc_uds_" "") "ws" in
  Unix.mkdir root 0o700;
  root

let wait_for ~clock cond ~what =
  let rec loop tries =
    if cond () then ()
    else if tries <= 0 then Alcotest.failf "timed out waiting for %s" what
    else (
      Eio.Time.sleep clock 0.01;
      loop (tries - 1))
  in
  loop 200

let test_path_layout () =
  Alcotest.(check string) "socket path" "/ws/.masc/grpc.sock"
    (Grpc_uds.path ~base_path:"/ws");
  Alcotest.(check string) "relative base path" "ws/.masc/grpc.sock"
    (Grpc_uds.path ~base_path:"ws")

let test_serve_binds_perms_connect () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let server = Grpc_eio.Server.create () in
  let fiber =
    Eio.Fiber.fork ~sw (fun () ->
      match Grpc_uds.serve ~env ~base_path:root server with
      | Ok () -> ()
      | Error _ -> ())
  in
  wait_for ~clock (fun () -> Sys.file_exists path) ~what:"socket file";
  (* The parent .masc directory is owner-only too. *)
  Alcotest.(check int) "directory perms are owner-only" 0o700
    (mode_of (Filename.dirname path));
  Alcotest.(check int) "socket perms are owner-only" 0o600 (mode_of path);
  (* A raw unix connect proves the listener accepts at the kernel level;
     an h2 client over the socket does not exist yet. *)
  (let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
   Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
     Unix.connect fd (Unix.ADDR_UNIX path)));
  (* A second server on the same path is refused while the first lives. *)
  (match Grpc_uds.serve ~env ~base_path:root server with
  | Error _ -> ()
  | Ok () -> Alcotest.fail "second bind on a live socket succeeded");
  Eio.Fiber.cancel fiber;
  wait_for ~clock (fun () -> not (Sys.file_exists path)) ~what:"cleanup"

let test_stale_socket_removed () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  let clock = Eio.Stdenv.clock env in
  (* Plant a stale regular file where the socket will go. *)
  Unix.mkdir (Filename.concat root ".masc") 0o700;
  let oc = open_out_bin path in
  output_string oc "stale";
  close_out oc;
  Eio.Switch.run @@ fun sw ->
  let server = Grpc_eio.Server.create () in
  let fiber =
    Eio.Fiber.fork ~sw (fun () ->
      match Grpc_uds.serve ~env ~base_path:root server with
      | Ok () -> ()
      | Error _ -> ())
  in
  wait_for ~clock
    (fun () ->
      Sys.file_exists path
      && (match (Unix.lstat path).Unix.st_kind with
          | Unix.S_SOCK -> true
          | _ -> false))
    ~what:"stale file replaced by a socket";
  Alcotest.(check int) "replacement socket perms" 0o600 (mode_of path);
  Eio.Fiber.cancel fiber

let test_stale_socket_rebind () =
  Eio_main.run @@ fun env ->
  let root = mk_ws () in
  let path = Grpc_uds.path ~base_path:root in
  let clock = Eio.Stdenv.clock env in
  (* Bind once, then cancel — the file must go away with the scope. *)
  Eio.Switch.run @@ fun sw ->
  let server = Grpc_eio.Server.create () in
  let fiber =
    Eio.Fiber.fork ~sw (fun () ->
      match Grpc_uds.serve ~env ~base_path:root server with
      | Ok () -> ()
      | Error _ -> ())
  in
  wait_for ~clock (fun () -> Sys.file_exists path) ~what:"first bind";
  Eio.Fiber.cancel fiber;
  wait_for ~clock (fun () -> not (Sys.file_exists path)) ~what:"cleanup"

let _ =
  Alcotest.run "MASC gRPC UDS binding"
    [
      ("path layout", `Quick, test_path_layout);
      ("bind, perms, connect, cleanup", `Quick, test_serve_binds_perms_connect);
      ("stale regular file is replaced", `Quick, test_stale_socket_removed);
      ("scope exit removes the socket file", `Quick, test_stale_socket_rebind);
    ]
