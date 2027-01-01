module Routes = Server_routes_http_routes_office_editor
module Saves = Masc.Office_edit_saves
module Ingress = Server_http_ingress
module Setting = Office_editor_setting
module Client = Server_office_editor_client
module Sockets = Server_office_editor_sockets
module Renderer = Masc.Document_renderer

let edit : Office_editor.edit =
  { document = Agent_core_sha256.digest_string "a workbook"
  ; key = "key-1"
  ; title = "예산.xlsx"
  ; editor_name = "Member"
  }
;;

let described = function
  | Routes.Not_set_up -> "not set up"
  | Routes.Connected { editor; masc; _ } -> editor.text ^ " calls " ^ masc.text
  | Routes.Misconfigured detail -> "misconfigured: " ^ detail
;;

let with_base f =
  let base = Filename.temp_dir "office-edits-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

let key = String.make 32 's'

let secret_file_in ?(perm = 0o600) folder text =
  let path = Filename.concat folder "office-editor-secret" in
  Out_channel.with_open_bin path (fun out -> Out_channel.output_string out text);
  Unix.chmod path perm;
  path
;;

let connection_with ~base_path ?secret_file addresses =
  let path =
    Option.map (fun path -> Setting.secret_file_store_name, path) secret_file
    |> Option.to_list
  in
  Masc_test_deps.with_file_owned_values
    (path @ List.map (fun (which, text) -> Setting.store_name which, text) addresses)
    (fun () -> Routes.connection ~base_path)
;;

let editor_address = Setting.Editor, "http://office.localhost:8080"
let masc_address = Setting.Masc_for_the_editor, "http://host.docker.internal:8935/"

let what_is_wrong name = function
  | Routes.Misconfigured detail -> detail
  | (Routes.Not_set_up | Routes.Connected _) as other -> Alcotest.fail (name ^ ": " ^ described other)
;;

(* What is wrong starts with the key to put right. *)
let blames name toml_key connection =
  let detail = what_is_wrong name connection in
  Alcotest.(check string) name toml_key (List.hd (String.split_on_char ' ' detail))
;;

let an_editor_needs_both_addresses_and_a_secret () =
  with_base (fun base_path ->
    let secret_file = secret_file_in base_path key in
    let same name expected connection =
      Alcotest.(check string) name expected (described connection)
    in
    same "nothing set" "not set up" (connection_with ~base_path []);
    same "no editor" "not set up" (connection_with ~base_path ~secret_file [ masc_address ]);
    same
      "all three"
      "http://office.localhost:8080 calls http://host.docker.internal:8935"
      (connection_with ~base_path ~secret_file [ editor_address; masc_address ]);
    blames
      "no address of masc"
      (Setting.toml_key Setting.Masc_for_the_editor)
      (connection_with ~base_path ~secret_file [ editor_address ]);
    blames
      "no secret"
      Setting.secret_file_toml_key
      (connection_with ~base_path [ editor_address; masc_address ]);
    blames
      "an address with a path"
      (Setting.toml_key Setting.Editor)
      (connection_with
         ~base_path
         ~secret_file
         [ Setting.Editor, "http://office.localhost:8080/web-apps"; masc_address ]))
;;

(* masc reads the file at each request: what is put right there needs no restart. *)
let the_secret_is_a_file_only_its_owner_reads () =
  with_base (fun base_path ->
    let connection secret_file =
      connection_with ~base_path ~secret_file [ editor_address; masc_address ]
    in
    let refused name secret_file =
      let connection = connection secret_file in
      blames name Setting.secret_file_toml_key connection;
      Alcotest.(check bool)
        (name ^ ": members do not read where it is")
        false
        (Astring.String.is_infix ~affix:base_path (what_is_wrong name connection))
    in
    refused "no such file" (Filename.concat base_path "office-editor-secret");
    refused "a short secret" (secret_file_in base_path "short");
    refused "an empty file" (secret_file_in base_path "\n");
    refused "a file others read" (secret_file_in ~perm:0o644 base_path key);
    refused "a path from the working directory" "office-editor-secret";
    let folder name perm =
      let path = Filename.concat base_path name in
      Unix.mkdir path 0o700;
      Unix.chmod path perm;
      path
    in
    refused "a file in a folder others write" (secret_file_in (folder "shared" 0o770) key);
    let link = Filename.concat base_path "link" in
    Unix.symlink (secret_file_in (folder "own" 0o700) key) link;
    refused "a symbolic link" link;
    let projected =
      Filename.concat (Common.masc_dir_from_base_path ~base_path) Common.secrets_dirname
    in
    Fs_compat.mkdir_p projected;
    refused "a file Docker Keepers get" (secret_file_in projected key);
    match connection (secret_file_in base_path (key ^ "\n")) with
    | (Routes.Not_set_up | Routes.Misconfigured _) as other -> Alcotest.fail (described other)
    | Routes.Connected { secret; _ } ->
      let expected = Option.get (Office_editor.Secret.of_string key) in
      Alcotest.(check string)
        "the line break at its end is not part of the secret"
        (Office_editor.ticket ~secret:expected edit)
        (Office_editor.ticket ~secret edit))
;;

(* The server starts without an editor, and the three keys are saved after. *)
let a_save_sets_the_editor_up_without_a_restart () =
  with_base (fun base_path ->
    let toml = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
    Fs_compat.mkdir_p (Filename.dirname toml);
    let write text = Out_channel.with_open_bin toml (fun out -> output_string out text) in
    let loaded = function
      | Ok _ -> ()
      | Error failure -> Alcotest.fail (Keeper_runtime_config.load_failure_to_string failure)
    in
    let says name expected =
      Alcotest.(check string) name expected (described (Routes.connection ~base_path))
    in
    Masc_test_deps.with_file_owned_values [] (fun () ->
      write "";
      loaded (Keeper_runtime_config.load_and_apply ~base_path);
      says "at the start" "not set up";
      let row (key, value) = Printf.sprintf "%s = \"%s\"\n" key value in
      let dashboard_key toml_key = List.nth (String.split_on_char '.' toml_key) 1 in
      let address (which, text) = row (dashboard_key (Setting.toml_key which), text) in
      write
        ("[dashboard]\n"
         ^ address editor_address
         ^ address masc_address
         ^ row (dashboard_key Setting.secret_file_toml_key, secret_file_in base_path key));
      loaded (Keeper_runtime_config.apply_saved ~base_path);
      says "after the save" "http://office.localhost:8080 calls http://host.docker.internal:8935"))
;;

let loopback port = `Tcp (Eio.Net.Ipaddr.V4.loopback, port)

let port_of socket =
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> port
  | `Unix _ -> Alcotest.fail "not a TCP listener"
;;

let listen env ~sw address =
  Eio.Net.listen (Eio.Stdenv.net env) ~sw ~reuse_addr:true ~backlog:4 address
;;

let answer_as name ~sw socket =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Net.run_server socket ~on_error:raise (fun flow (_ : Eio.Net.Sockaddr.stream) ->
      let heard = Eio.Flow.read_all flow in
      Eio.Flow.copy_string (name ^ " heard " ^ heard) flow))
;;

(* masc at [masc_port], with an editor that has no network. *)
let open_sockets env ~sw ~folder ~editor ~masc_port =
  Masc_test_deps.with_file_owned_values
    [ Setting.store_name Setting.Editor, editor; Setting.socket_folder_store_name, folder ]
    (fun () ->
       Sockets.start
         ~sw
         ~net:(Eio.Stdenv.net env)
         ~clock:(Eio.Stdenv.clock env)
         ~address:(Ipaddr.V4 Ipaddr.V4.localhost)
         ~port:masc_port)
;;

let an_editor_without_a_network_has_two_sockets env () =
  with_base (fun folder ->
    Eio.Switch.run (fun sw ->
      let said address =
        Eio.Switch.run (fun sw ->
          let flow = Eio.Net.connect ~sw (Eio.Stdenv.net env) address in
          Eio.Flow.copy_string "hello" flow;
          Eio.Flow.shutdown flow `Send;
          Eio.Flow.read_all flow)
      in
      let socket name = `Unix (Filename.concat folder name) in
      let free = Eio.Switch.run (fun sw -> port_of (listen env ~sw (loopback 0))) in
      let masc = listen env ~sw (loopback 0) in
      answer_as "masc" ~sw masc;
      open_sockets env ~sw ~folder ~masc_port:(port_of masc)
        ~editor:(Printf.sprintf "http://localhost:%d" free);
      let check = Alcotest.(check string) in
      check "from the editor" "masc heard hello" (said (socket "masc.sock"));
      (* The editor starts after masc, and again while masc stays. *)
      List.iter
        (fun name ->
           Eio.Switch.run (fun sw ->
             answer_as name ~sw (listen env ~sw (socket "editor.sock"));
             check "from a browser" (name ^ " heard hello") (said (loopback free))))
        [ "the editor"; "the next editor" ]))
;;

let masc_listens_for_the_editor_on_this_computer_only env () =
  with_base (fun folder ->
    Eio.Switch.run (fun sw ->
      let masc_port = port_of (listen env ~sw (loopback 0)) in
      List.iter
        (fun editor ->
           open_sockets env ~sw ~folder ~editor ~masc_port;
           Alcotest.(check (array string)) editor [||] (Sys.readdir folder))
        [ "http://office.example.com:8080"; "https://localhost:8080"; "http://localhost" ]))
;;

(* Leaving the switch raises nothing, so the server ends as it was asked to. *)
let a_missing_socket_file_does_not_end_the_server env () =
  with_base (fun base ->
    let free () = Eio.Switch.run (fun sw -> port_of (listen env ~sw (loopback 0))) in
    let editor = Printf.sprintf "http://localhost:%d" (free ()) and masc_port = free () in
    Eio.Switch.run (fun sw ->
      open_sockets env ~sw ~folder:(Filename.concat base "not made") ~editor ~masc_port);
    Eio.Switch.run (fun sw ->
      open_sockets env ~sw ~folder:base ~editor ~masc_port;
      Unix.unlink (Filename.concat base "masc.sock")))
;;

let the_editors_host_reaches_two_addresses () =
  let allows meth target =
    Ingress.is_office_editor_allowed_request (Httpun.Request.create meth target)
  in
  let documents = Office_editor.documents_prefix ^ "abc.DEF-1_2" in
  let saves = Office_editor.saves_prefix ^ "abc.DEF-1_2" in
  let check = Alcotest.(check bool) in
  check "it reads a document" true (allows `GET documents);
  check "it reports a save" true (allows `POST saves);
  let trial = Office_editor.Trial.prefix ^ "abc" in
  check "it reads the script of a trial" true (allows `GET (trial ^ ".docbuilder"));
  check "it reads the workbook of a trial" true (allows `GET (trial ^ ".xlsx"));
  List.iter
    (fun (meth, target) ->
       check (Httpun.Method.to_string meth ^ " " ^ target) false (allows meth target))
    [ `GET, "/"
    ; `GET, "/dashboard"
    ; `POST, "/mcp"
    ; `POST, "/api/v1/office-editor/edits/" ^ String.make 64 'a'
    ; `GET, "/api/v1/office-editor"
    ; `GET, saves
    ; `POST, documents
    ; `GET, documents ^ "?download=1"
    ; `GET, documents ^ "/more"
    ; `GET, documents ^ "%2e"
    ; `GET, Office_editor.documents_prefix
    ; `POST, Office_editor.Trial.prefix ^ String.make 64 'a'
    ; `GET, trial
    ; `GET, trial ^ ".zip"
    ; `GET, trial ^ ".xlsx.xlsx"
    ; `GET, Office_editor.Trial.prefix ^ ".xlsx"
    ]
;;

let ok = function
  | Ok value -> value
  | Error detail -> Alcotest.fail detail
;;

let shown ({ being_edited; closings; saves } : Saves.t) =
  let save ({ edited_at; still_open; outcome } : Saves.save) =
    Printf.sprintf
      "%s of %.0f%s"
      (match outcome with
       | Saves.Saved _ -> "a copy"
       | Saves.Failed _ -> "a failure"
       | Saves.Unchanged -> "the original")
      edited_at
      (if still_open then "" else " from closing")
  in
  (if being_edited then "being edited" else Printf.sprintf "closed %d times" closings)
  :: List.map save saves
;;

let recorded ~base_path ~edit = shown (ok (Saves.read ~base_path ~edit))
let same = Alcotest.(check (list string))
let copy = Saves.Saved (Agent_core_sha256.digest_string "the edited workbook")

(* Each event with the time masc heard of it, in the order masc wrote it. *)
let after events =
  with_base (fun base_path ->
    List.iter
      (fun (heard_at, event) -> ok (Saves.append ~base_path ~edit ~heard_at event))
      events;
    same "another edit has its own" [ "closed 0 times" ] (recorded ~base_path ~edit:{ edit with key = "key-2" });
    recorded ~base_path ~edit)
;;

let file ?(still_open = true) edited_at outcome = Saves.File { edited_at; still_open; outcome }

let the_newest_save_is_the_one_edited_last () =
  same "nothing heard yet" [ "closed 0 times" ] (after []);
  same
    "the closing file arrived before a larger one saved earlier"
    [ "closed 1 times"; "a copy of 5"; "a copy of 9 from closing" ]
    (after [ 1., Saves.Opened; 4., file ~still_open:false 9. copy; 3., file 5. copy ]);
  same
    "saving again after a failure changes nothing in the file"
    [ "being edited"; "a failure of 5"; "a copy of 5" ]
    (after [ 1., Saves.Opened; 6., file 5. (Saves.Failed "no file"); 7., file 5. copy ])
;;

let an_edit_opens_again () =
  same
    "the connection was lost before anything was typed"
    [ "being edited"; "a copy of 5" ]
    (after [ 1., Saves.Opened; 2., Saves.Closed; 3., Saves.Opened; 6., file 5. copy ]);
  same
    "it opened again while masc fetched the closing file"
    [ "being edited"; "a copy of 5 from closing" ]
    (after [ 1., Saves.Opened; 7., Saves.Opened; 6., file ~still_open:false 5. copy ]);
  same
    "it closed for good after it had come back"
    [ "closed 2 times"; "a copy of 5 from closing"; "a copy of 9 from closing" ]
    (after
       [ 1., Saves.Opened
       ; 6., file ~still_open:false 5. copy
       ; 7., Saves.Opened
       ; 10., file ~still_open:false 9. copy
       ])
;;

(* A workbook as small as the attachment store takes, told apart by [note]. *)
let workbook note =
  let member archive (path, text) =
    let file = Result.get_ok (Zipc.File.stored_of_binary_string text) in
    Zipc.add (Result.get_ok (Zipc.Member.make ~path (Zipc.Member.File file))) archive
  in
  [ ( "_rels/.rels"
    , {|<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>|}
    )
  ; ( "[Content_Types].xml"
    , {|<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/></Types>|}
    )
  ; "xl/workbook.xml", "<root>" ^ note ^ "</root>"
  ]
  |> List.fold_left member Zipc.empty
  |> Zipc.to_binary_string
  |> Result.get_ok
;;

(* An editor's server that answers a request by its target and body. *)
let with_editor ?clock env respond use =
  Eio.Switch.run (fun sw ->
    let net = Eio.Stdenv.net env in
    let socket =
      Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
    in
    let port =
      match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> Alcotest.fail "the editor listens on TCP"
    in
    let answer flow _ =
      let request = Eio.Buf_read.of_flow ~max_size:65_536 flow in
      let rec body_length known =
        match String.split_on_char ':' (Eio.Buf_read.line request) with
        | [ "" ] -> known
        | [ name; value ] when String.equal (String.lowercase_ascii name) "content-length" ->
          body_length (int_of_string (String.trim value))
        | _ -> body_length known
      in
      (* masc's client first opens a connection only to see that it can. *)
      if not (Eio.Buf_read.at_end_of_input request)
      then (
        let target = List.nth (String.split_on_char ' ' (Eio.Buf_read.line request)) 1 in
        let length = body_length 0 in
        let status, body = respond ~target ~body:(Eio.Buf_read.take length request) in
        Eio.Flow.copy_string
          (Printf.sprintf
             "HTTP/1.1 %d Answer\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
             status
             (String.length body)
             body)
          flow)
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Eio.Net.run_server socket answer ~on_error:(fun error ->
        Alcotest.fail (Printexc.to_string error)));
    Eio_context.with_test_env
      ~sw
      ~net
      ~clock:(Option.value clock ~default:(Eio.Stdenv.clock env))
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      (fun () ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          use (Printf.sprintf "http://127.0.0.1:%d" port))))
;;

(* A request as it comes to a running server: admitted by its Host, then given
   to the table. *)
let dispatch table ~meth ~target ~authorization =
  let written = Buffer.create 256 in
  let trust_policy =
    Result.get_ok
      (Server_request_authority.make_trust_policy
         ~bind_host:"127.0.0.1"
         ~bind_port:8935
         ~https_port:None
         ~explicit_base_url:None)
  in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Ingress.serve_table
        ~table
        ~client_addr:(`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
        (Server_request_authority.classify_http1_request ~trust_policy (Httpun.Reqd.request reqd))
        (Masc.Http_reqd.of_httpun reqd))
  in
  let text =
    Printf.sprintf
      "%s %s HTTP/1.1\r\nHost: masc.internal:8935\r\nAuthorization: %s\r\nContent-Length: 0\r\n\r\n"
      meth
      target
      authorization
  in
  let length = String.length text in
  let input = Bigstringaf.of_string ~off:0 ~len:length text in
  let (_ : int) = Httpun.Server_connection.read_eof connection input ~off:0 ~len:length in
  let rec flush () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write parts ->
      let count =
        List.fold_left
          (fun count (part : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string
               written
               (Bigstringaf.substring part.buffer ~off:part.off ~len:part.len);
             count + part.len)
          0
          parts
      in
      Httpun.Server_connection.report_write_result connection (`Ok count);
      flush ()
    | `Yield | `Close _ -> ()
  in
  flush ();
  match String.split_on_char ' ' (Buffer.contents written) with
  | _ :: status :: _ -> int_of_string status, Buffer.contents written
  | _ -> Alcotest.fail "masc wrote no answer"
;;


(* The way the editor's server signs, without the module under test. *)
let signed payload =
  let encoded = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet in
  let text =
    encoded {|{"alg":"HS256","typ":"JWT"}|}
    ^ "."
    ^ encoded (Yojson.Safe.to_string (`Assoc [ "payload", `Assoc payload ]))
  in
  "Bearer " ^ text ^ "." ^ encoded Digestif.SHA256.(to_raw_string (hmac_string ~key text))
;;

let masc = "http://masc.internal:8935"
let original = workbook "original"

(* One edit of [original], and an editor that masc is set up with. *)
let with_edit_at ?clock env respond use =
  with_base (fun base_path ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Server_auth.publish_server_state (Masc.Mcp_server.For_testing.create_state ~base_path);
    Fun.protect
      ~finally:(fun () ->
        Server_auth.clear_server_state ();
        Fs_compat.clear_fs ())
      (fun () ->
         with_editor ?clock env respond (fun editor ->
           Masc_test_deps.with_file_owned_values
             [ Setting.store_name Setting.Editor, editor
             ; Setting.store_name Setting.Masc_for_the_editor, masc
             ; Setting.secret_file_store_name, secret_file_in base_path key
             ]
             (fun () ->
                let store = Attachment_store.create ~base_path in
                match
                  Attachment_store.put
                    ~filename:edit.title
                    ~origin:Attachment_store.User_upload
                    ~created_by:"Member"
                    ~retention:Attachment_store.Durable
                    store
                    ~bytes:original
                with
                | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
                | Ok (meta : Attachment_store.meta) ->
                  let edit = { edit with document = meta.sha256 } in
                  let secret = Option.get (Office_editor.Secret.of_string key) in
                  let ticket = Office_editor.ticket ~secret edit in
                  let table = Server_account_table.make ~seen:ignore Routes.add_routes in
                  use ~base_path ~store ~edit ~ticket ~table))))
;;

(* The editor answers with [answer] when masc comes for the saved file. *)
let with_edit ?clock ?(on_request = fun () -> ()) env answer use =
  let respond ~target:_ ~body:_ =
    on_request ();
    answer
  in
  with_edit_at ?clock env respond use
;;

let report_a_save ~table ~ticket ~editing status =
  dispatch
    table
    ~meth:"POST"
    ~target:(Office_editor.saves_prefix ^ ticket)
    ~authorization:
      (signed
         [ "key", `String editing.Office_editor.key
         ; "status", `Int status
         ; "url", `String "http://127.0.0.1:1/cache/output.xlsx"
         ; "lastsave", `String "1970-01-01T00:01:00.000Z"
         ])
  |> fst
;;

let the_editor_reads_the_workbook env () =
  with_edit env (200, "") (fun ~base_path:_ ~store:_ ~edit:_ ~ticket ~table ->
    let target = Office_editor.documents_prefix ^ ticket in
    let status, answer =
      dispatch table ~meth:"GET" ~target ~authorization:(signed [ "url", `String (masc ^ target) ])
    in
    Alcotest.(check int) "read" 200 status;
    Alcotest.(check bool) "the same bytes" true (String.ends_with ~suffix:original answer);
    Alcotest.(check int)
      "without the editor's signature"
      403
      (fst (dispatch table ~meth:"GET" ~target ~authorization:"Bearer none"));
    Alcotest.(check int)
      "its host reaches nothing else"
      403
      (fst (dispatch table ~meth:"GET" ~target:"/api/v1/office-editor" ~authorization:"Bearer none")))
;;

let a_save_becomes_a_new_attachment env () =
  let edited = workbook "edited" in
  with_edit env (200, edited) (fun ~base_path ~store ~edit ~ticket ~table ->
    Alcotest.(check int) "heard" 200 (report_a_save ~table ~ticket ~editing:edit 6);
    match (ok (Saves.read ~base_path ~edit)).saves with
    | [ { still_open = true; outcome = Saves.Saved copy; edited_at = _ } ] ->
      let bytes sha256 = Result.get_ok (Attachment_store.get_bytes_by_sha256 store ~sha256) in
      Alcotest.(check (option string)) "the copy" (Some edited) (bytes copy);
      Alcotest.(check (option string)) "the original" (Some original) (bytes edit.document)
    | _ -> Alcotest.fail "one save of an editor that stays open")
;;

let a_save_of_the_original_is_no_copy env () =
  with_edit env (200, original) (fun ~base_path ~store:_ ~edit ~ticket ~table ->
    Alcotest.(check int) "heard" 200 (report_a_save ~table ~ticket ~editing:edit 2);
    same "no copy" [ "closed 1 times"; "the original of 60 from closing" ] (recorded ~base_path ~edit))
;;

let a_file_opens_when_its_copy_has_no_new_readers env () =
  with_edit env (200, "") (fun ~base_path:_ ~store ~edit:_ ~ticket:_ ~table:_ ->
    let opens name expected ~retention ~filename bytes =
      match
        Attachment_store.put
          ~filename
          ~origin:Attachment_store.User_upload
          ~created_by:"Member"
          ~retention
          store
          ~bytes
      with
      | Error error -> Alcotest.fail (Attachment_store.put_error_to_string error)
      | Ok meta ->
        Alcotest.(check int)
          name
          expected
          (match Routes.opens_for_editing meta with
           | Ok () -> 200
           | Error (status, (_ : string)) -> Httpun.Status.to_code status)
    in
    let few = Attachment_store.Ephemeral { keeper = "writer" } in
    opens "a workbook a few members read" 403 ~retention:few ~filename:"few.xlsx" (workbook "few");
    opens
      "the same workbook once it was uploaded for all"
      200
      ~retention:Attachment_store.Durable
      ~filename:"few.xlsx"
      (workbook "few");
    opens
      "a file that is no workbook"
      415
      ~retention:Attachment_store.Durable
      ~filename:"notes.txt"
      "notes")
;;

let a_file_that_did_not_come_is_asked_for_again env () =
  let requests = ref 0 in
  with_edit ~on_request:(fun () -> incr requests) env (500, "")
    (fun ~base_path ~store:_ ~edit ~ticket ~table ->
    Alcotest.(check int)
      "a server error, so the editor sends it again"
      503
      (report_a_save ~table ~ticket ~editing:edit 2);
    Alcotest.(check bool) "the mock editor received the download" true (!requests > 0);
    same "on record" [ "closed 1 times"; "a failure of 60 from closing" ] (recorded ~base_path ~edit))
;;

let an_editor_that_never_answers_is_given_up env () =
  let clock = Eio_mock.Clock.make () in
  let on_request () =
    Eio_mock.Clock.set_time clock Masc_http_client.default_request_timeout_sec;
    Eio.Fiber.await_cancel ()
  in
  with_edit
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~on_request
    env
    (200, workbook "edited")
    (fun ~base_path ~store:_ ~edit ~ticket ~table ->
       Alcotest.(check int)
         "a server error, so the editor sends it again"
         503
         (report_a_save ~table ~ticket ~editing:edit 2);
       same "on record" [ "closed 1 times"; "a failure of 60 from closing" ] (recorded ~base_path ~edit))
;;

(* What the editor's server sends when a connection is lost and comes back
   before anything is typed, and when it can write the file only the second
   time. *)
let an_edit_goes_on_after_a_lost_connection env () =
  with_edit env (200, workbook "edited") (fun ~base_path ~store:_ ~edit ~ticket ~table ->
    let report status =
      Alcotest.(check int)
        (Printf.sprintf "status %d is heard" status)
        200
        (report_a_save ~table ~ticket ~editing:edit status)
    in
    List.iter report [ 1; 4 ];
    same "nobody is there" [ "closed 1 times" ] (recorded ~base_path ~edit);
    List.iter report [ 1; 7; 6 ];
    same
      "back, and saved at the second try"
      [ "being edited"; "a failure of 60"; "a copy of 60" ]
      (recorded ~base_path ~edit))
;;

let renderer : Renderer.renderer =
  { runtime = Masc.Lane_addon_types.Docker
  ; image_digest = "sha256:" ^ String.make 64 'd'
  ; revision = "1"
  }
;;

let entries tar =
  Masc.Document_renderer_tar.extract_closed
    ~allowed:(fun (_ : string) -> true)
    ~max_bytes:(String.length tar)
    tar
  |> Result.get_ok
;;

(* Says that one name is lost, of the two workbooks it was given. *)
let comparing given : Renderer.runner =
  { resolve_renderer = (fun () -> Ok renderer)
  ; run =
      (fun ~renderer:_ ~base_path:_ ~op ~stdin ->
        Alcotest.(check (list string))
          "it is asked to compare"
          (Renderer.worker_command Renderer.Workbook_losses)
          (Renderer.worker_command op);
        given := entries stdin;
        let manifest =
          {|{"features":[{"feature":"names","had":2,"lost":1,"examples":[["Titles"]]}],"gone":[]}|}
        in
        Renderer.Reply_tar
          { stdout =
              Result.get_ok (Masc.Document_renderer_tar.create_tar [ "manifest.json", manifest ])
          ; stderr = ""
          })
  ; sweep_orphans = (fun ~base_path:_ -> Ok 0)
  }
;;

let lost = function
  | Ok ({ features; gone = _ } : Renderer.workbook_losses) ->
    List.map
      (fun ({ feature; lost; had; examples = _ } : Renderer.workbook_loss) ->
         Printf.sprintf "%d of %d %s" lost had (Masc.Workbook_feature.to_string feature))
      features
  | Error (Client.Not_saved detail) -> [ "not saved: " ^ detail ]
  | Error (Client.Not_compared _) -> [ "not compared" ]
;;

(* The address an order gives, read the way the editor's server reads it. *)
let ordered body =
  let field name = function
    | `Assoc fields -> List.assoc name fields
    | _ -> Alcotest.fail "the order is an object"
  in
  match field "token" (Yojson.Safe.from_string body) with
  | `String token ->
    let claims = List.nth (String.split_on_char '.' token) 1 in
    let claims =
      Base64.decode_exn ~pad:false ~alphabet:Base64.uri_safe_alphabet claims
      |> Yojson.Safe.from_string
    in
    (match field "url" claims with
     | `String url -> url
     | _ -> Alcotest.fail "the order names a script")
  | _ -> Alcotest.fail "the order is signed"
;;

let path address = Uri.path (Uri.of_string address)

let tried given ~base_path ~(edit : Office_editor.edit) =
  match Routes.connection ~base_path with
  | Routes.Connected { editor; masc; secret } ->
    Client.losses
      ~runner:(comparing given)
      ~secret
      ~editor
      ~masc
      ~base_path
      ~document:edit.document
      ~before:original
      ()
  | Routes.Not_set_up | Routes.Misconfigured _ -> Alcotest.fail "an editor is set up"
;;

let a_trial_saves_the_workbook_unchanged env () =
  let saved = workbook "saved" in
  let given = ref [] in
  let workbook_address = ref "" in
  let table = Server_account_table.make ~seen:ignore Routes.add_routes in
  let get ?(authorization = "Bearer none") address =
    dispatch table ~meth:"GET" ~target:(path address) ~authorization
  in
  let respond ~target ~body =
    match path target with
    | "/docbuilder" ->
      let script = ordered body in
      Alcotest.(check int) "the script needs the signature" 403 (fst (get script));
      let status, answer = get ~authorization:(signed [ "url", `String script ]) script in
      Alcotest.(check int) "the script" 200 status;
      let line =
        String.split_on_char '\n' answer
        |> List.find (String.starts_with ~prefix:"builder.OpenFile")
      in
      workbook_address := Scanf.sscanf line "builder.OpenFile(%S" Fun.id;
      (* The script opens it, and no signature comes with that. *)
      let status, answer = get !workbook_address in
      Alcotest.(check int) "the workbook" 200 status;
      Alcotest.(check bool) "its bytes" true (String.ends_with ~suffix:original answer);
      200, {|{"key":"k","urls":{"saved.xlsx":"http://inside/cache/saved.xlsx?md5=1"},"end":true}|}
    | "/cache/saved.xlsx" -> 200, saved
    | _ -> 404, ""
  in
  with_edit_at env respond (fun ~base_path ~store:_ ~edit ~ticket:_ ~table:_ ->
    same "what a save loses" [ "1 of 2 names" ] (lost (tried given ~base_path ~edit));
    Alcotest.(check (list (pair string string)))
      "the original and the saved one"
      [ "after.xlsx", saved; "before.xlsx", original ]
      (List.sort compare !given);
    Alcotest.(check int)
      "the address leads nowhere once the trial is over"
      404
      (fst (get !workbook_address)))
;;

let a_trial_that_fails_says_so env () =
  let given = ref [] in
  let says name expected respond =
    with_edit_at env respond (fun ~base_path ~store:_ ~edit ~ticket:_ ~table:_ ->
      same name [ "not saved: " ^ expected ] (lost (tried given ~base_path ~edit)))
  in
  says "the editor could not" "the editor could not save the file (error -8)" (fun ~target:_ ~body:_ ->
    200, {|{"error":-8}|});
  says
    "the editor is out of order"
    "the editor answered 502 when asked to save the file"
    (fun ~target:_ ~body:_ -> 502, "<html/>");
  says "the file is not there" "the editor answered 404 for the saved file" (fun ~target ~body:_ ->
    if String.equal target "/docbuilder"
    then 200, {|{"urls":{"saved.xlsx":"http://inside/cache/saved.xlsx"},"end":true}|}
    else 404, "");
  Alcotest.(check int) "nothing was compared" 0 (List.length !given)
;;

let a_trial_does_not_wait_for_ever env () =
  let clock = Eio_mock.Clock.make () in
  let respond ~target:_ ~body:_ =
    Eio_mock.Clock.set_time clock Client.trial_timeout_sec;
    Eio.Fiber.await_cancel ()
  in
  with_edit_at
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    env
    respond
    (fun ~base_path ~store:_ ~edit ~ticket:_ ~table:_ ->
       match tried (ref []) ~base_path ~edit with
       | Error (Client.Not_saved _) -> ()
       | Ok _ | Error (Client.Not_compared _) -> Alcotest.fail "the editor saved nothing")
;;

let () =
  Eio_main.run (fun env ->
    let case name run = Alcotest.test_case name `Quick run in
    Alcotest.run
      "office_editor_server"
      [ ( "settings"
        , [ case
              "an editor needs both addresses and a secret"
              an_editor_needs_both_addresses_and_a_secret
          ; case
              "the secret is a file only its owner reads"
              the_secret_is_a_file_only_its_owner_reads
          ; case
              "a save sets the editor up without a restart"
              a_save_sets_the_editor_up_without_a_restart
          ] )
      ; ( "sockets"
        , [ case
              "an editor without a network has two sockets"
              (an_editor_without_a_network_has_two_sockets env)
          ; case
              "masc listens for the editor on this computer only"
              (masc_listens_for_the_editor_on_this_computer_only env)
          ; case
              "a missing socket file does not end the server"
              (a_missing_socket_file_does_not_end_the_server env)
          ] )
      ; ( "ingress"
        , [ case "the editor's host reaches two addresses" the_editors_host_reaches_two_addresses ]
        )
      ; ( "saves"
        , [ case "the newest save is the one edited last" the_newest_save_is_the_one_edited_last
          ; case "an edit opens again" an_edit_opens_again
          ] )
      ; ( "routes"
        , [ case "the editor reads the workbook" (the_editor_reads_the_workbook env)
          ; case "a save becomes a new attachment" (a_save_becomes_a_new_attachment env)
          ; case "a save of the original is no copy" (a_save_of_the_original_is_no_copy env)
          ; case
              "a file opens when its copy has no new readers"
              (a_file_opens_when_its_copy_has_no_new_readers env)
          ; case
              "a file that did not come is asked for again"
              (a_file_that_did_not_come_is_asked_for_again env)
          ; case
              "an editor that never answers is given up"
              (an_editor_that_never_answers_is_given_up env)
          ; case
              "an edit goes on after a lost connection"
              (an_edit_goes_on_after_a_lost_connection env)
          ] )
      ; ( "trials"
        , [ case
              "a trial saves the workbook unchanged"
              (a_trial_saves_the_workbook_unchanged env)
          ; case "a trial that fails says so" (a_trial_that_fails_says_so env)
          ; case "a trial does not wait for ever" (a_trial_does_not_wait_for_ever env)
          ] )
      ])
;;
