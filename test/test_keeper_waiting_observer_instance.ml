open Alcotest
open Masc

let with_workspace f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = Masc_test_deps.setup_test_workspace () in
    Fun.protect
      ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path)
      (fun () ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        f state))
;;

let request state headers =
  let output = Buffer.create 1024 in
  let connection = Httpun.Server_connection.create (fun reqd ->
    let req = Httpun.Reqd.request reqd in
    let reqd = Http_reqd.of_httpun reqd in
    Server_dashboard_http_keeper_api.handle_keeper_get_subroutes state req req reqd) in
  let request_headers =
    headers |> List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n")
    |> String.concat "" in
  let wire = "GET /api/v1/keepers/alpha/waiting-inventory HTTP/1.1\r\n"
    ^ "Host: localhost\r\n" ^ request_headers ^ "\r\n" in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
  ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let length = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
        Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
        total + iov.len) 0 iovecs in
      Httpun.Server_connection.report_write_result connection (`Ok length);
      drain ()
    | `Yield | `Close _ -> () in
  drain ();
  let lines = Buffer.contents output |> String.split_on_char '\n' in
  let status = match lines with
    | first :: _ -> (match String.split_on_char ' ' first with
      | _ :: value :: _ -> int_of_string value
      | _ -> fail "invalid status")
    | [] -> fail "missing response" in
  let header name =
    List.find_map (fun line ->
      match String.index_opt line ':' with
      | Some split when String.equal (String.lowercase_ascii (String.sub line 0 split)) name ->
        Some (String.trim (String.sub line (split + 1) (String.length line - split - 1)))
      | Some _ | None -> None) lines in
  status, header
;;

let test_wrong_instance_is_refused () =
  with_workspace (fun state ->
    let status, _ = request state ["x-masc-sse-instance-id", "another-instance"] in
    check int "another run's instance is refused" 409 status)
;;

let test_matching_instance_is_attested () =
  with_workspace (fun state ->
    let instance = Server_observer_instance.id in
    let status, header = request state ["x-masc-sse-instance-id", instance] in
    check int "the matching instance can read" 200 status;
    check (option string) "the answer attests the same instance"
      (Some instance) (header "x-masc-sse-instance-id"))
;;

let test_duplicate_instance_is_refused () =
  with_workspace (fun state ->
    let instance = Server_observer_instance.id in
    let status, _ = request state ["x-masc-sse-instance-id", instance; "X-Masc-Sse-Instance-Id", instance] in
    check int "a repeated instance is refused" 400 status)
;;

let () =
  run "keeper waiting observer instance"
    [ "HTTP read",
      [ test_case "wrong instance" `Quick test_wrong_instance_is_refused
      ; test_case "matching instance" `Quick test_matching_instance_is_attested
      ; test_case "duplicate instance" `Quick test_duplicate_instance_is_refused
      ] ]
;;
