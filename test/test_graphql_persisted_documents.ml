(* RFC the-registry-knows-who-reads-each-field §3.5 (stage 4a): the file of
   persisted documents is taken whole or not at all, a document id finds its
   text by hash whatever its version, and both GraphQL routes run a found text
   like a [query] while an id they cannot answer runs nothing. *)

open Masc
module Documents = Graphql_persisted_documents

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))
let probe = "query Probe {\n  __typename\n}\n"
let other = "query Other {\n  __typename\n}\n"
let file_of entries = Yojson.Safe.to_string (`Assoc (List.map (fun (k, v) -> (k, `String v)) entries))
let good_file = file_of [ (sha256_hex probe, probe); (sha256_hex other, other) ]

let documents_of bytes =
  match Documents.of_file bytes with
  | Ok documents -> documents
  | Error refusal -> Alcotest.failf "refused: %s" (Documents.refusal_to_string refusal)

let refusal_of bytes =
  match Documents.of_file bytes with
  | Ok _ -> Alcotest.fail "a file out of form was taken"
  | Error refusal -> refusal

let id ?(app = Documents.app_name) ?(version = "v1") text = String.concat "~" [ app; version; sha256_hex text ]

let unknown = Alcotest.testable (fun ppf u -> Format.pp_print_string ppf (Documents.unknown_to_string u)) ( = )
let found = Alcotest.(result string unknown)

let test_a_file_in_form_is_taken () =
  let documents = documents_of good_file in
  Alcotest.(check int) "both entries" 2 (Documents.count documents);
  Alcotest.(check string) "the bundle hash is the SHA-256 of the bytes" (sha256_hex good_file)
    (Documents.bundle_hash documents)

let test_one_entry_out_of_form_refuses_the_file () =
  let wrong = sha256_hex "something else" in
  (match refusal_of (file_of [ (sha256_hex probe, probe); (wrong, other) ]) with
   | Documents.Digest_mismatch { hash; digest } ->
       Alcotest.(check string) "the key" wrong hash;
       Alcotest.(check string) "the digest of the text" (sha256_hex other) digest
   | refusal -> Alcotest.failf "refused for another reason: %s" (Documents.refusal_to_string refusal));
  let refused label bytes =
    match Documents.of_file bytes with
    | Ok _ -> Alcotest.failf "%s: taken" label
    | Error (_ : Documents.refusal) -> ()
  in
  refused "an upper-case key" (file_of [ (String.uppercase_ascii (sha256_hex probe), probe) ]);
  refused "a short key" (file_of [ ("abc", probe) ]);
  refused "a key twice"
    (Printf.sprintf {|{%S: %S, %S: %S}|} (sha256_hex probe) probe (sha256_hex probe) probe);
  refused "a text that is not a string" (Printf.sprintf {|{%S: 1}|} (sha256_hex probe));
  refused "an array" "[]";
  refused "not JSON" "{"

let test_an_id_finds_its_text_whatever_the_version () =
  let documents = documents_of good_file in
  Alcotest.check found "the bundle's own version" (Ok probe) (Documents.find documents (id probe));
  Alcotest.check found "another bundle's version" (Ok probe)
    (Documents.find documents (id ~version:"0123abcd.x_y-z" probe));
  Alcotest.check found "another app" (Error Documents.Other_app)
    (Documents.find documents (id ~app:"masc-tui" probe));
  Alcotest.check found "a hash this file lacks" (Error Documents.Not_in_bundle)
    (Documents.find documents (id "query Gone { __typename }"));
  List.iter
    (fun (label, text) ->
       Alcotest.check found label (Error Documents.Id_out_of_form) (Documents.find documents text))
    [ ("two parts", Documents.app_name ^ "~" ^ sha256_hex probe)
    ; ("four parts", id probe ^ "~x")
    ; ("an empty version", Documents.app_name ^ "~~" ^ sha256_hex probe)
    ; ("a slash in the version", id ~version:"a/b" probe)
    ; ("a long app", id ~app:(String.make 65 'a') probe)
    ; ("a dot in the hash", Documents.app_name ^ "~v~" ^ sha256_hex probe ^ ".")
    ]

(* Relay's id of each operation is the SHA-256 of its text (persistConfig
   SHA256 in dashboard/package.json), so the committed file is taken whole and
   holds one text per operation artifact. *)
let generated_dir = "../dashboard/src/__generated__"

let test_the_committed_file_is_taken () =
  let read path = In_channel.with_open_bin path In_channel.input_all in
  let documents = documents_of (read (Filename.concat generated_dir "persisted-documents.json")) in
  let operations =
    Sys.readdir generated_dir |> Array.to_list
    |> List.filter (fun name ->
           Filename.check_suffix name ".graphql.ts"
           && List.exists
                (fun line -> String.starts_with ~prefix:"\"operationKind\"" (String.trim line))
                (String.split_on_char '\n' (read (Filename.concat generated_dir name))))
  in
  Alcotest.(check int) "one text per operation" (List.length operations) (Documents.count documents)

(* --- The server's file, read through Web_dashboard from an unbound tree --- *)

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_persisted_documents_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec remove path =
  if Sys.file_exists path then
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path

(* A new file, renamed into place, so the tree's snapshot of it changes. *)
let install_file ~assets bytes =
  let target =
    Filename.concat (Filename.concat assets "dashboard") Dashboard_graphql_documents.file_name
  in
  let staged = target ^ ".new" in
  Out_channel.with_open_bin staged (fun oc -> Out_channel.output_string oc bytes);
  Unix.rename staged target

let with_assets f =
  let dir = temp_dir () in
  let assets = Filename.concat dir "assets" in
  Unix.mkdir assets 0o755;
  Unix.mkdir (Filename.concat assets "dashboard") 0o755;
  let previous = Sys.getenv_opt "MASC_ASSETS_DIR" in
  Unix.putenv "MASC_ASSETS_DIR" assets;
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "MASC_ASSETS_DIR" (Option.value previous ~default:"");
      remove dir)
    (fun () -> f ~dir ~assets)

let lookup_code = function
  | Ok _ -> "found"
  | Error (Dashboard_graphql_documents.Unknown _) -> "unknown"
  | Error (Dashboard_graphql_documents.Unavailable (Dashboard_graphql_documents.Unreadable _)) ->
      "unreadable"
  | Error (Dashboard_graphql_documents.Unavailable (Dashboard_graphql_documents.Refused _)) -> "refused"

let test_the_server_follows_the_file_of_its_bundle () =
  with_assets @@ fun ~dir:_ ~assets ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let code () = lookup_code (Dashboard_graphql_documents.find (id probe)) in
  (match Dashboard_graphql_documents.find (id probe) with
   | Error
       (Dashboard_graphql_documents.Unavailable
          (Dashboard_graphql_documents.Unreadable Web_dashboard.Asset_not_manifested)) ->
       ()
   | Ok _ -> Alcotest.fail "no file: found"
   | Error error ->
       Alcotest.failf "no file: %s" (Dashboard_graphql_documents.lookup_error_to_string error));
  install_file ~assets good_file;
  Alcotest.check found "a file in form answers"
    (Ok probe)
    (Result.map_error
       (function
         | Dashboard_graphql_documents.Unknown u -> u
         | Dashboard_graphql_documents.Unavailable _ -> Alcotest.fail "unavailable")
       (Dashboard_graphql_documents.find (id probe)));
  install_file ~assets (file_of [ (sha256_hex probe, probe); (sha256_hex "a third", other) ]);
  Alcotest.(check string) "a changed file is read again, and one bad entry refuses it" "refused" (code ());
  install_file ~assets good_file;
  Alcotest.(check string) "a fixed file is taken again" "found" (code ())

(* --- Both routes, behind the read gate the router puts them under --- *)

let percent_encode text =
  let buffer = Buffer.create (String.length text * 3) in
  String.iter
    (fun c ->
       match c with
       | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~' -> Buffer.add_char buffer c
       | c -> Buffer.add_string buffer (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents buffer

(* Hands one raw HTTP/1.1 request to the GraphQL route and collects what the
   connection writes. A write is reported for its full length: reporting zero
   would stall the writer. *)
let exchange request =
  let output = Buffer.create 4096 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
        Server_auth_gate_wrappers.with_read_auth
          (fun state request reqd -> Server_routes_http_pages.handle_graphql state request reqd)
          (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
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
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output

let header_lines headers = String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)

let get ~headers ?(accept = "application/json") params =
  let query = String.concat "&" (List.map (fun (k, v) -> k ^ "=" ^ percent_encode v) params) in
  exchange
    (Printf.sprintf "GET /graphql?%s HTTP/1.1\r\nHost: localhost:8935\r\nAccept: %s\r\n%s\r\n" query accept
       (header_lines headers))

let post ~headers fields =
  let body = Yojson.Safe.to_string (`Assoc (List.map (fun (k, v) -> (k, `String v)) fields)) in
  exchange
    (Printf.sprintf
       "POST /graphql HTTP/1.1\r\nHost: localhost:8935\r\nAccept: application/json\r\nContent-Type: application/json\r\nContent-Length: %d\r\n%s\r\n%s"
       (String.length body) (header_lines headers) body)

let status_of response =
  match String.split_on_char ' ' response with
  | _ :: code :: _ -> Option.value (int_of_string_opt code) ~default:0
  | [] | [ _ ] -> 0

let head_end = "\r\n\r\n"

let body_of response =
  let rec find i =
    if i + String.length head_end > String.length response then Alcotest.failf "no body in %S" response
    else if String.equal (String.sub response i (String.length head_end)) head_end then
      i + String.length head_end
    else find (i + 1)
  in
  let start = find 0 in
  Yojson.Safe.from_string (String.sub response start (String.length response - start))

(* What one answer says: the status, the [__typename] it ran to, and the
   first error's code. *)
let answer response =
  let open Yojson.Safe.Util in
  let body = body_of response in
  let typename =
    match member "data" body with
    | `Assoc _ as data -> to_string_option (member "__typename" data)
    | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> None
  in
  let code =
    match member "errors" body with
    | `List (first :: _) -> (
        match member "extensions" first with
        | `Assoc _ as extensions -> to_string_option (member "code" extensions)
        | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> None)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List [] | `Null | `String _ -> None
  in
  (status_of response, typename, code)

let answered = Alcotest.(triple int (option string) (option string))
let ran = (200, Some "Query", None)
let unknown_document = (400, None, Some "UNKNOWN_DOCUMENT")
let refused_documents = (400, None, Some "DOCUMENTS_UNAVAILABLE")
let both = (400, None, None)

let with_server f =
  with_assets @@ fun ~dir ~assets ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace_utils.default_config dir in
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw (fun () ->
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
                  f ~assets ~fx))))

(* Hive ties a request to the app deployment by [persistedDocumentHash]
   (§3.4): both routes hand the id to the usage record, a text has none. *)
let test_both_routes_pass_the_id_to_the_usage_record () =
  with_server @@ fun ~assets ~fx ->
  install_file ~assets good_file;
  let observations = ref [] in
  Graphql_api.install_usage_sink ~client_max_bytes:64 (fun observation ->
      observations := observation :: !observations);
  let entries = Graphql_api.usage_entries () in
  let id_of response =
    Alcotest.check answered "ran" ran (answer response);
    let taken = !observations in
    observations := [];
    match List.map (Graphql_api.usage_record entries) taken with
    | [ Some record ] -> (
        let open Yojson.Safe.Util in
        match
          member "operations" (Yojson.Safe.from_string (Graphql_hive_usage_report.body [ record ]))
        with
        | `List [ operation ] -> to_string_option (member "persistedDocumentHash" operation)
        | _ -> Alcotest.fail "one operation")
    | _ -> Alcotest.fail "one record"
  in
  let known = id probe in
  let read_headers = Masc_test_rbac_fixture.admin_headers fx in
  let write_headers = Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx in
  let sent = Alcotest.(option string) in
  Alcotest.check sent "GET" (Some known) (id_of (get ~headers:read_headers [ ("documentId", known) ]));
  Alcotest.check sent "POST" (Some known) (id_of (post ~headers:write_headers [ ("documentId", known) ]));
  Alcotest.check sent "a text" None (id_of (get ~headers:read_headers [ ("query", probe) ]))

let test_both_routes_run_a_found_text_and_nothing_else () =
  with_server @@ fun ~assets ~fx ->
  install_file ~assets good_file;
  (* Every request past parsing reaches the usage sink: the count of what ran. *)
  let runs = ref 0 in
  Graphql_api.install_usage_sink ~client_max_bytes:64 (fun _ -> incr runs);
  let read_headers = Masc_test_rbac_fixture.admin_headers fx in
  let write_headers = Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx in
  (* [response] is the answer to a request made before the call, so the
     count is read, then cleared for the next request. *)
  let check label expected ~ran:expected_runs response =
    let counted = !runs in
    runs := 0;
    Alcotest.check answered label expected (answer response);
    Alcotest.(check int) (label ^ ": runs") expected_runs counted
  in
  let known = id probe and missing = id "query Gone { __typename }" in
  check "GET runs a known id" ran ~ran:1 (get ~headers:read_headers [ ("documentId", known) ]);
  check "GET with an id never shows the Playground" ran ~ran:1
    (get ~headers:read_headers ~accept:"text/html" [ ("documentId", known) ]);
  check "GET answers an unknown id" unknown_document ~ran:0
    (get ~headers:read_headers [ ("documentId", missing) ]);
  check "GET refuses query and documentId together" both ~ran:0
    (get ~headers:read_headers [ ("query", "{ __typename }"); ("documentId", known) ]);
  check "GET still runs a query text" ran ~ran:1 (get ~headers:read_headers [ ("query", "{ __typename }") ]);
  check "POST runs a known id" ran ~ran:1 (post ~headers:write_headers [ ("documentId", known) ]);
  check "POST answers an unknown id" unknown_document ~ran:0
    (post ~headers:write_headers [ ("documentId", missing) ]);
  check "POST refuses query and documentId together" both ~ran:0
    (post ~headers:write_headers [ ("query", "{ __typename }"); ("documentId", known) ]);
  (* The Dashboard sends a request answered 400 once more, as text
     (dashboard/src/core/graphql-document.ts), so one that ran must not answer
     400. A worker may not delete a subscription: the operation runs and
     answers no data. *)
  check "a mutation that ran and failed answers 200" (200, None, Some "FORBIDDEN") ~ran:1
    (post
       ~headers:(Masc_test_rbac_fixture.worker_headers ~origin:"http://localhost:8935" ~unsafe:true fx)
       [ ("query", {|mutation { deleteWebPushSubscription(id: "x") }|}) ]);
  install_file ~assets (file_of [ (sha256_hex probe, other) ]);
  check "a refused file answers no id" refused_documents ~ran:0
    (get ~headers:read_headers [ ("documentId", known) ])

let () =
  Alcotest.run "graphql_persisted_documents"
    [ ( "file"
      , [ Alcotest.test_case "a file in form is taken" `Quick test_a_file_in_form_is_taken
        ; Alcotest.test_case "one entry out of form refuses the file" `Quick
            test_one_entry_out_of_form_refuses_the_file
        ; Alcotest.test_case "the committed file is taken" `Quick test_the_committed_file_is_taken
        ] )
    ; ( "id"
      , [ Alcotest.test_case "an id finds its text whatever the version" `Quick
            test_an_id_finds_its_text_whatever_the_version
        ] )
    ; ( "server"
      , [ Alcotest.test_case "the server follows the file of its bundle" `Quick
            test_the_server_follows_the_file_of_its_bundle
        ; Alcotest.test_case "both routes run a found text and nothing else" `Quick
            test_both_routes_run_a_found_text_and_nothing_else
        ; Alcotest.test_case "both routes pass the id to the usage record" `Quick
            test_both_routes_pass_the_id_to_the_usage_record
        ] )
    ]
