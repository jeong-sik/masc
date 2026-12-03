(* A local HTTP/1.1 server for the net tests: it answers each connection
   with the next scripted bytes, records each request, and fails the test
   on a connection past its script. *)

type request = {
  line : string;
  headers : (string * string) list;
  body : string;
}

let read_request flow =
  let reader = Eio.Buf_read.of_flow flow ~max_size:1_000_000 in
  let line = Eio.Buf_read.line reader in
  let rec headers acc =
    match Eio.Buf_read.line reader with
    | "" -> List.rev acc
    | header -> (
      match String.index_opt header ':' with
      | Some colon ->
        let name = String.lowercase_ascii (String.sub header 0 colon) in
        let value = String.trim (String.sub header (colon + 1) (String.length header - colon - 1)) in
        headers ((name, value) :: acc)
      | None -> headers acc)
  in
  let headers = headers [] in
  let length = Option.fold ~none:0 ~some:int_of_string (List.assoc_opt "content-length" headers) in
  { line; headers; body = Eio.Buf_read.take length reader }

let event_stream_head = "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n"

let answer status ?(content_type = "application/json") body =
  Printf.sprintf "HTTP/1.1 %s\r\ncontent-type: %s\r\ncontent-length: %d\r\nconnection: close\r\n\r\n%s"
    status content_type (String.length body) body

(* What the server does on one connection after reading the request. *)
type scripted =
  | Close of string  (** Write these bytes and close. *)
  | Hold of string  (** Write these bytes and wait for the client to close. *)

(* Reads until the client closes its side. *)
let wait_for_client_close flow =
  let buffer = Cstruct.create 4096 in
  let rec loop () =
    match Eio.Flow.single_read flow buffer with
    | _ -> loop ()
    | exception End_of_file -> ()
  in
  loop ()

(* Serves [script] in order, one entry per connection, and hands [test] the
   environment, a server at [/base/] with token "worker-token", the
   requests so far, and how many held connections the client closed. A
   connection past the script fails the test at once, instead of leaving
   the client to wait for its idle limit. *)
let with_server script test =
  Eio_posix.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let socket =
    Eio.Net.listen ~sw ~backlog:8 ~reuse_addr:true (Eio.Stdenv.net env) (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "not a TCP socket"
  in
  let requests = ref [] in
  let closed_by_client = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      List.iter
        (fun scripted ->
          Eio.Net.accept_fork ~sw socket ~on_error:raise (fun flow _ ->
              requests := !requests @ [ read_request flow ];
              match scripted with
              | Close bytes -> Eio.Flow.copy_string bytes flow
              | Hold bytes ->
                Eio.Flow.copy_string bytes flow;
                wait_for_client_close flow;
                incr closed_by_client))
        script;
      let rec unscripted () =
        Eio.Net.accept_fork ~sw socket ~on_error:raise (fun flow _ ->
            Alcotest.failf "a connection past the script: %s" (read_request flow).line);
        unscripted ()
      in
      unscripted ());
  let server : Masc_desktop_net.Http_exchange.server =
    { base_uri = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/base/" port); credential = Bearer "worker-token" }
  in
  test (env :> Eio_unix.Stdenv.base) server (fun () -> !requests) (fun () -> !closed_by_client)

(* An address where nothing listens: a port the system gave out and took
   back. *)
let closed_port env =
  Eio.Switch.run @@ fun sw ->
  let socket =
    Eio.Net.listen ~sw ~backlog:1 ~reuse_addr:true (Eio.Stdenv.net env) (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> port
  | `Unix _ -> Alcotest.fail "not a TCP socket"
