(* RFC the-registry-knows-who-reads-each-field §3.4: both GraphQL routes, GET
   and POST, hand the client a request's headers name to the usage record.
   Each request goes through the route handler behind the read gate the
   router puts it under, so a route that stops passing the client fails
   here. *)

open Masc
module Report = Graphql_hive_usage_report

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_hive_usage_route_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir
;;

let rec remove path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
;;

let percent_encode text =
  let buffer = Buffer.create (String.length text * 3) in
  String.iter
    (fun c ->
       match c with
       | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~' -> Buffer.add_char buffer c
       | c -> Buffer.add_string buffer (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents buffer
;;

(* Hands one raw HTTP/1.1 request to the GraphQL route behind the read gate
   and collects what the connection writes. A write is reported for its full
   length: reporting zero would stall the writer. *)
let exchange request =
  let output = Buffer.create 4096 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Server_auth_gate_wrappers.with_read_auth
        (fun state request reqd -> Server_routes_http_pages.handle_graphql state request reqd)
        (Httpun.Reqd.request reqd)
        (Http_reqd.of_httpun reqd))
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length request) request in
  ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun acc (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
             acc + iov.len)
          0
          iovecs
      in
      Httpun.Server_connection.report_write_result connection (`Ok written);
      drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output
;;

let header_lines headers =
  String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
;;

let get ~headers query =
  exchange
    (Printf.sprintf
       "GET /graphql?query=%s HTTP/1.1\r\nHost: localhost:8935\r\nAccept: application/json\r\n%s\r\n"
       (percent_encode query)
       (header_lines headers))
;;

let post ~headers query =
  let body = Yojson.Safe.to_string (`Assoc [ "query", `String query ]) in
  exchange
    (Printf.sprintf
       "POST /graphql HTTP/1.1\r\nHost: localhost:8935\r\nAccept: application/json\r\nContent-Type: application/json\r\nContent-Length: %d\r\n%s\r\n%s"
       (String.length body)
       (header_lines headers)
       body)
;;

let status_of response =
  match String.split_on_char ' ' response with
  | _ :: code :: _ -> Option.value (int_of_string_opt code) ~default:0
  | _ -> 0
;;

(* The operation's metadata.client in the record the observation makes. *)
let client_of entries observation =
  match Graphql_api.usage_record entries observation with
  | None -> Alcotest.fail "no record"
  | Some record ->
    let open Yojson.Safe.Util in
    (match Yojson.Safe.from_string (Report.body [ record ]) |> member "operations" with
     | `List [ op ] ->
       (match member "metadata" op with
        | `Null -> None
        | metadata ->
          let client = member "client" metadata in
          Some (to_string (member "name" client), to_string (member "version" client)))
     | _ -> Alcotest.fail "one operation")
;;

let client_headers = [ "x-graphql-client-name", "masc-tui"; "x-graphql-client-version", "c0ffee/clean" ]

let test_both_routes_pass_the_client () =
  let dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove dir)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace_utils.default_config dir in
       Eio.Switch.run
       @@ fun sw ->
       Eio_context.with_test_env
         ~net:(Eio.Stdenv.net env)
         ~clock:(Eio.Stdenv.clock env)
         ~mono_clock:(Eio.Stdenv.mono_clock env)
         ~sw
         (fun () ->
            let authority =
              match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
              | Ok authority -> authority
              | Error `Malformed -> Alcotest.fail "test authority must be valid"
            in
            Server_request_authority.with_current authority (fun () ->
              Masc_test_rbac_fixture.with_fixture ~base_path:dir (fun fx ->
                let previous = Server_auth.For_testing.snapshot_server_state () in
                Fun.protect
                  ~finally:(fun () ->
                    Graphql_api.remove_usage_sink ();
                    Server_auth.For_testing.restore_server_state previous)
                  (fun () ->
                     ignore (Workspace.init config ~agent_name:None);
                     let state = Mcp_server_eio.For_testing.create_state ~base_path:dir () in
                     Server_auth.For_testing.restore_server_state (Some state);
                     let observations = ref [] in
                     Graphql_api.install_usage_sink ~client_max_bytes:64 (fun observation ->
                       observations := observation :: !observations);
                     let entries = Graphql_api.usage_entries () in
                     let clients_of response =
                       Alcotest.(check int) "HTTP 200" 200 (status_of response);
                       let taken = List.rev !observations in
                       observations := [];
                       List.map (client_of entries) taken
                     in
                     let pair = Alcotest.(list (option (pair string string))) in
                     let named = [ Some ("masc-tui", "c0ffee/clean") ] in
                     Alcotest.check pair "GET passes the client" named
                       (clients_of
                          (get
                             ~headers:(Masc_test_rbac_fixture.admin_headers fx @ client_headers)
                             "{ __typename }"));
                     Alcotest.check pair "POST passes the client" named
                       (clients_of
                          (post
                             ~headers:
                               (Masc_test_rbac_fixture.admin_headers
                                  ~origin:"http://localhost:8935"
                                  ~unsafe:true
                                  fx
                                @ client_headers)
                             "{ __typename }"));
                     Alcotest.check pair "no headers, no client" [ None ]
                       (clients_of
                          (get ~headers:(Masc_test_rbac_fixture.admin_headers fx) "{ __typename }")))))))
;;

let () =
  Alcotest.run
    "graphql_hive_usage_route"
    [ ( "route"
      , [ Alcotest.test_case "GET and POST pass the client" `Quick test_both_routes_pass_the_client ] )
    ]
;;
