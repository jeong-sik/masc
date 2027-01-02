(** Black-box HTTP/router tests for [Server_ide_http].

    They exercise the public route table and read the actual responses. *)

open Alcotest

module Http = Masc.Http_server_eio
module Json = Yojson.Safe.Util

let () = Masc.Server_startup_state.mark_state_ready ()

let has_route meth path router =
  List.exists
    (fun (route : Http.Router.route) ->
       String.equal route.path path && List.mem meth route.methods)
    (Http.Router.routes router)
;;

let test_read_routes_stay_public () =
  let router = Server_ide_http.add_routes (Http.Router.create ()) in
  check bool "GET /api/v1/ide/file-activity" true
    (has_route `GET "/api/v1/ide/file-activity" router)
;;

(* ── End-to-end request/response harness ─────────────────────────────── *)

let with_temp_workspace f =
  let path = Filename.temp_file "masc-server-ide-http" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  let masc_dir = Filename.concat path Common.masc_dirname in
  Unix.mkdir masc_dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)
;;

let repository_fixture ~id ~url ~local_path : Repo_manager_types.repository =
  { id
  ; name = id
  ; url = Result.get_ok (Repo_manager_types.Git_url.of_string url)
  ; local_path
  ; aliases = []
  ; default_branch = None
  ; keepers = []
  ; status = Repo_manager_types.Active
  ; auto_sync = false
  ; sync_interval = Repo_manager_types.Sync_interval.zero
  ; created_at = Int64.zero
  ; updated_at = Int64.zero
  }
;;

let masc_remote = "https://github.com/jeong-sik/masc.git"

let http_request ~meth ~path ?(body = "") ?(headers = []) () =
  let base_headers =
    [ "host", "localhost:8935"
    ; "content-length", string_of_int (String.length body)
    ]
  in
  let request =
    Httpun.Request.create
      ~headers:(Httpun.Headers.of_list (headers @ base_headers))
      meth
      path
  in
  request, body
;;

let localhost_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "invalid fixture authority"
;;

let dispatch router (request, body) =
  Server_request_authority.with_current (localhost_authority ()) (fun () ->
    let response_buf = Buffer.create 1024 in
    let conn =
      Httpun.Server_connection.create (fun reqd ->
        Http.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
    in
    let feed input =
      let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length input) input in
      let rec loop off =
        let remaining = Bigstringaf.length bytes - off in
        if remaining > 0
        then (
          let consumed = Httpun.Server_connection.read conn bytes ~off ~len:remaining in
          if consumed <= 0 then failf "httpun test feed made no progress";
          loop (off + consumed))
      in
      loop 0
    in
    let feed_eof input =
      let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length input) input in
      let rec loop off =
        let remaining = Bigstringaf.length bytes - off in
        if remaining > 0
        then (
          let consumed = Httpun.Server_connection.read_eof conn bytes ~off ~len:remaining in
          if consumed <= 0 then failf "httpun test EOF feed made no progress";
          loop (off + consumed))
      in
      loop 0
    in
    let request_head =
      Printf.sprintf
        "%s %s HTTP/1.1\r\n%s"
        (Httpun.Method.to_string request.Httpun.Request.meth)
        request.Httpun.Request.target
        (Httpun.Headers.to_string request.Httpun.Request.headers)
    in
    feed request_head;
    if not (String.equal body "") then feed_eof body;
    let rec flush () =
      match Httpun.Server_connection.next_write_operation conn with
      | `Write iovecs ->
        List.iter
          (fun (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string
               response_buf
               (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len))
          iovecs;
        let written =
          List.fold_left
            (fun acc (iov : Bigstringaf.t Httpun.IOVec.t) -> acc + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result conn (`Ok written);
        flush ()
      | `Yield | `Close _ -> ()
    in
    flush ();
    Buffer.contents response_buf)
;;

let status_of_response response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> failf "could not parse status from response: %S" response
;;

let check_status label expected response =
  let actual = status_of_response response in
  if actual <> expected
  then failf "%s: expected status %d, got %d; response=%S" label expected actual response
;;

let response_body response =
  let marker = "\r\n\r\n" in
  let marker_len = String.length marker in
  let response_len = String.length response in
  let rec loop i =
    if i + marker_len > response_len
    then failf "could not find response body separator in: %S" response
    else if String.equal (String.sub response i marker_len) marker
    then
      String.sub
        response
        (i + marker_len)
        (response_len - i - marker_len)
    else loop (i + 1)
  in
  loop 0
;;

let json_string_member label key json =
  match Json.member key json with
  | `String value -> value
  | other -> failf "%s: expected string member %s, got %s" label key (Yojson.Safe.to_string other)
;;

let error_message_of_response response =
  response
  |> response_body
  |> Yojson.Safe.from_string
  |> json_string_member "error response" "error"
;;

let setup_state base_path =
  let state = Masc.Mcp_server.For_testing.create_state ~base_path in
  Server_auth.For_testing.restore_server_state @@ Some state;
  state
;;

let with_ide_server f =
  with_temp_workspace (fun base_path ->
    Eio_main.run (fun env ->
      Process_eio.init
        ~cwd_default:(Eio.Stdenv.cwd env)
        ~proc_mgr:(Eio.Stdenv.process_mgr env)
        ~clock:(Eio.Stdenv.clock env);
      Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
          let saved_state = Server_auth.For_testing.snapshot_server_state () in
          Fun.protect
            ~finally:(fun () -> Server_auth.For_testing.restore_server_state @@ saved_state)
            (fun () ->
               let state = setup_state base_path in
               let router = Server_ide_http.add_routes (Http.Router.create ()) in
               f ~base_path ~state ~router ~fx)))))
;;

(* The rows carry keeper-written file text, so the route needs a signed-in
   caller. *)
let test_file_activity_requires_auth () =
  with_ide_server (fun ~base_path:_ ~state:_ ~router ~fx:_ ->
    let request =
      http_request ~meth:`GET ~path:"/api/v1/ide/file-activity?file_path=lib/a.ml" ()
    in
    let response = dispatch router request in
    check int "GET file-activity without token returns 401" 401 (status_of_response response))
;;

let test_get_file_activity_requires_a_file_path () =
  with_ide_server (fun ~base_path:_ ~state:_ ~router ~fx ->
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let request =
      http_request ~meth:`GET ~path:"/api/v1/ide/file-activity" ~headers:admin ()
    in
    let response = dispatch router request in
    check_status "GET file activity without file path returns 400" 400 response;
    check string "typed missing file path" "file_path is required"
      (error_message_of_response response))
;;

let test_get_file_activity_rejects_invalid_window () =
  with_ide_server (fun ~base_path:_ ~state:_ ~router ~fx ->
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let request =
      http_request ~meth:`GET
        ~path:
          "/api/v1/ide/file-activity?repo_id=masc&file_path=bin/x.ml&window_hours=0"
        ~headers:admin ()
    in
    let response = dispatch router request in
    check_status "GET file activity invalid window returns 400" 400 response;
    check string "typed invalid window"
      "window_hours must be a positive number: 0"
      (error_message_of_response response))
;;

let test_get_file_activity_resolves_the_project_checkout_exactly () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository =
      repository_fixture ~id:"project-masc" ~url:masc_remote
        ~local_path:base_path
    in
    (match Repo_store.save_all ~base_path [ repository ] with
     | Ok () -> ()
     | Error detail -> fail detail);
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let request =
      http_request ~meth:`GET
        ~path:"/api/v1/ide/file-activity?file_path=bin/masc_tui.ml"
        ~headers:admin ()
    in
    let response = dispatch router request in
    check_status "GET project file activity returns 200" 200 response;
    let envelope = response |> response_body |> Yojson.Safe.from_string in
    let data = Json.member "data" envelope in
    check string "server-derived repository id" "project-masc"
      (json_string_member "file activity" "repo_id" data);
    check string "durable projection schema" "masc.ide.file_activity.v1"
      (json_string_member "file activity" "schema" data))
;;

let test_file_activity_windows_keep_exact_query () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository = repository_fixture ~id:"query-masc" ~url:masc_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with
     | Ok () -> () | Error detail -> fail detail);
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    List.iter (fun window ->
      let response = dispatch router (http_request ~meth:`GET ~headers:admin
        ~path:("/api/v1/ide/file-activity?repo_id=query-masc&file_path=bin/x.ml&window_hours=" ^ window) ()) in
      check_status "file activity query succeeds" 200 response;
      let data = response |> response_body |> Yojson.Safe.from_string |> Json.member "data" in
      check (float 1e-12) "file activity retains the exact window"
        (float_of_string window) Json.(data |> member "window_hours" |> to_float))
      ["1.01"; "1.04"; "1.010"])
;;

let test_repository_activity_covers_all_writers () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository = repository_fixture ~id:"masc" ~url:masc_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with Ok () -> () | Error e -> fail e);
    Masc.Keeper_tool_call_log.init ~base_path ();
    let store = match Masc.Keeper_tool_call_log.store () with
      | Some store -> store | None -> fail "tool-call store was not initialized" in
    Fun.protect ~finally:(fun () ->
      Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir:(Dated_jsonl.base_dir store);
      Dated_jsonl.close store;
      Masc.Keeper_tool_call_log.reset_for_testing ()) (fun () ->
    let append ~keeper ~repo ~input = Dated_jsonl.append store
      (`Assoc ["ts", `Float (Unix.gettimeofday ()); "keeper", `String keeper;
        "route_evidence", `Assoc ["descriptor_id", `String "agent.edit_file"];
        "action_radius", `Assoc ["target_path", `String ("repos/" ^ repo ^ "/a.ml")];
        "disposition", `String "completed"; "input", input]) in
    let input = `Assoc ["file_path", `String "a.ml"; "old_string", `String "old";
                        "new_string", `String "new"] in
    (* More writers than the UI roster, none assigned to the repository. *)
    List.init 205 (fun n -> "writer-" ^ string_of_int n)
    |> List.iter (fun keeper -> append ~keeper ~repo:"masc" ~input);
    append ~keeper:"outsider" ~repo:"other" ~input;
    append ~keeper:"incomplete" ~repo:"masc" ~input:(`Assoc []);
    Dated_jsonl.append store (`Assoc ["ts", `Float (Unix.gettimeofday ());
      "keeper", `String "unknown-address";
      "route_evidence", `Assoc ["descriptor_id", `String "agent.edit_file"];
      "disposition", `String "completed"; "input", `Assoc []]);
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let path = "/api/v1/ide/repository-activity?repo_id=masc&window_hours=24" in
    let read () =
      let response = dispatch router (http_request ~meth:`GET ~path ~headers:admin ()) in
      check_status "one fleet request" 200 response;
      response |> response_body |> Yojson.Safe.from_string |> Json.member "data" in
    let snapshot = read () in
    let changes = snapshot |> Json.member "changes" |> Json.to_list in
    check int "all unassigned writers, no other repository" 205 (List.length changes);
    check (list string) "writer identities survive without roster membership"
      (List.init 205 (fun n -> "writer-" ^ string_of_int n) |> List.sort String.compare)
      (List.map (fun row -> row |> Json.member "keeper" |> Json.to_string)
         changes |> List.sort String.compare);
    check int "incomplete addressed write is visible" 1 (snapshot |> Json.member "incomplete" |> Json.to_int);
    check int "unknown-address evidence is not attributed to repo" 1 (snapshot |> Json.member "unattributed" |> Json.to_int);
    append ~keeper:"later-writer" ~repo:"masc" ~input;
    let next = read () in
    check int "incremental fleet read retains old and new writers" 206
      (next |> Json.member "changes" |> Json.to_list |> List.length);
    check_status "exact write content requires authentication" 401
      (dispatch router (http_request ~meth:`GET ~path ()))))
;;

(* A Keeper that cloned its repository into a folder of its own writes under
   that folder; the attribution recorded with the call names the repository
   (#57318). The route places the write by that attribution, at the path it
   measured, and a [repos/<id>/] path the attribution contradicts does not
   place it. *)
let test_repository_activity_reads_the_recorded_attribution () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository = repository_fixture ~id:"masc" ~url:masc_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with Ok () -> () | Error e -> fail e);
    Masc.Keeper_tool_call_log.init ~base_path ();
    let store = match Masc.Keeper_tool_call_log.store () with
      | Some store -> store | None -> fail "tool-call store was not initialized" in
    Fun.protect ~finally:(fun () ->
      Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir:(Dated_jsonl.base_dir store);
      Dated_jsonl.close store;
      Masc.Keeper_tool_call_log.reset_for_testing ()) (fun () ->
    let append ~keeper ~target_path ~codebase =
      Dated_jsonl.append store
        (`Assoc ["ts", `Float (Unix.gettimeofday ()); "keeper", `String keeper;
          "execution_id", `String ("exec-" ^ keeper);
          "route_evidence", `Assoc ["descriptor_id", `String "agent.edit_file"];
          "action_radius", `Assoc ["target_path", `String target_path];
          "disposition", `String "completed";
          "input", `Assoc ["file_path", `String "lib/a.ml"; "old_string", `String "old";
                           "new_string", `String "new"];
          "tool_observation", `Assoc
            ["attribution", `Assoc ["kind", `String "addressed"; "codebase", `String codebase;
                                    "path", `String "lib/a.ml"; "checkout", `Null];
             "turn_ref", `String "trace-1#2"; "declared_progress", `Null]]) in
    append ~keeper:"own-clone" ~target_path:"masc/lib/a.ml" ~codebase:"github.com_jeong-sik_masc";
    append ~keeper:"elsewhere" ~target_path:"repos/masc/lib/a.ml" ~codebase:"github.com_jeong-sik_wkbl";
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let response = dispatch router (http_request ~meth:`GET ~headers:admin
      ~path:"/api/v1/ide/repository-activity?repo_id=masc&window_hours=24" ()) in
    check_status "repository activity" 200 response;
    let changes = response |> response_body |> Yojson.Safe.from_string
                  |> Json.member "data" |> Json.member "changes" |> Json.to_list in
    check (list string) "the write its attribution places here" ["own-clone"]
      (List.map (fun row -> row |> Json.member "keeper" |> Json.to_string) changes);
    let location = List.hd changes |> Json.member "location" in
    check string "located in the repository" "repo" (location |> Json.member "kind" |> Json.to_string);
    check string "at the path the attribution measured" "lib/a.ml"
      (location |> Json.member "path" |> Json.to_string)))
;;

let test_repository_activity_needs_no_canonical_remote () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let local_remote = "/srv/git/local-masc" in
    check bool "precondition: a filesystem remote has no canonical codebase" true
      (Option.is_none (Agent_observation.canonical_url_of_remote local_remote));
    let repository = repository_fixture ~id:"local" ~url:local_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with Ok () -> () | Error e -> fail e);
    Masc.Keeper_tool_call_log.init ~base_path ();
    let store = match Masc.Keeper_tool_call_log.store () with
      | Some store -> store | None -> fail "tool-call store was not initialized" in
    Fun.protect ~finally:(fun () ->
      Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir:(Dated_jsonl.base_dir store);
      Dated_jsonl.close store;
      Masc.Keeper_tool_call_log.reset_for_testing ()) (fun () ->
    Dated_jsonl.append store
      (`Assoc ["ts", `Float (Unix.gettimeofday ()); "keeper", `String "writer";
        "route_evidence", `Assoc ["descriptor_id", `String "agent.edit_file"];
        "action_radius", `Assoc ["target_path", `String "repos/local/a.ml"];
        "disposition", `String "completed";
        "input", `Assoc ["file_path", `String "a.ml"; "old_string", `String "old";
                         "new_string", `String "new"]]);
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let get path = dispatch router (http_request ~meth:`GET ~path ~headers:admin ()) in
    let response = get "/api/v1/ide/repository-activity?repo_id=local&window_hours=24" in
    check_status "repository activity needs only the registered id" 200 response;
    let data = response |> response_body |> Yojson.Safe.from_string |> Json.member "data" in
    let changes = data |> Json.member "changes" |> Json.to_list in
    check (list string) "the write is read by repository id"
      ["writer"]
      (List.map (fun row -> row |> Json.member "keeper" |> Json.to_string) changes);
    check_status "an unknown repository id is still not found" 404
      (get "/api/v1/ide/repository-activity?repo_id=missing&window_hours=24");
    (* A tab opened before [Repository.id] became the global id sends that. *)
    let node_id = Masc.Graphql_node_ref.(encode (Repository "local")) in
    check_status "the repository's GraphQL id is not a repository id" 404
      (get ("/api/v1/ide/repository-activity?window_hours=24&repo_id="
            ^ Uri.pct_encode ~component:`Query_value node_id));
    (* File activity keys rows by codebase too, so it still refuses. *)
    check_status "file activity still needs a canonical codebase" 400
      (get "/api/v1/ide/file-activity?repo_id=local&file_path=a.ml&window_hours=24")))
;;

let test_activity_endpoints_parity_and_turn_ref () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository = repository_fixture ~id:"masc" ~url:masc_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with Ok () -> () | Error e -> fail e);
    Masc.Keeper_tool_call_log.init ~base_path ();
    let store = match Masc.Keeper_tool_call_log.store () with
      | Some store -> store | None -> fail "tool-call store was not initialized" in
    Fun.protect ~finally:(fun () ->
      Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir:(Dated_jsonl.base_dir store);
      Dated_jsonl.close store;
      Masc.Keeper_tool_call_log.reset_for_testing ()) (fun () ->
    let now = Unix.gettimeofday () in
    let masc_codebase = "github.com_jeong-sik_masc" in
    let wkbl_codebase = "github.com_jeong-sik_wkbl" in
    let edit_input =
      `Assoc [ "file_path", `String "lib/a.ml"; "old_string", `String "old"; "new_string", `String "new" ]
    in
    let obs ~codebase ~turn_ref =
      `Assoc
        [ "attribution", `Assoc
            [ "kind", `String "addressed"; "codebase", `String codebase
            ; "path", `String "lib/a.ml"; "checkout", `Null ]
        ; "turn_ref", `String turn_ref
        ; "declared_progress", `Null
        ]
    in
    let rows =
      [ (* 1. producer-addressed In_repo *)
        `Assoc
          [ "ts", `Float (now -. 80.0); "keeper", `String "k-addressed"
          ; "execution_id", `String "exec-http-1"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"; "input", edit_input
          ; "tool_observation", obs ~codebase:masc_codebase ~turn_ref:"trace-http#11"
          ]
      ; (* 2. legacy repos/masc/lib/a.ml with top-level trace_id + keeper_turn_id *)
        `Assoc
          [ "ts", `Float (now -. 70.0); "keeper", `String "k-legacy"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"; "input", edit_input
          ; "trace_id", `String "trace-legacy"; "keeper_turn_id", `Int 22
          ]
      ; (* 3. attribution override repos/masc -> wkbl *)
        `Assoc
          [ "ts", `Float (now -. 60.0); "keeper", `String "k-override"
          ; "execution_id", `String "exec-http-3"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"; "input", edit_input
          ; "tool_observation", obs ~codebase:wkbl_codebase ~turn_ref:"trace-wkbl#33"
          ]
      ; (* 4. In_bundle / At_absolute_path / On_endpoint unreadable -> not unattributed *)
        `Assoc
          [ "ts", `Float (now -. 50.0); "keeper", `String "k-bundle-ur"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "scratch/x.ml" ]
          ; "disposition", `String "completed"; "input", `String "truncated"
          ]
      ; `Assoc
          [ "ts", `Float (now -. 45.0); "keeper", `String "k-abs-ur"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "/tmp/x.ml" ]
          ; "disposition", `String "completed"; "input", `Assoc []
          ]
      ; `Assoc
          [ "ts", `Float (now -. 40.0); "keeper", `String "k-ep-ur"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml"; "endpoint", `String "ep1" ]
          ; "disposition", `String "completed"; "input", `String "truncated"
          ]
      ; (* 5. over_budget ur_location=None ur_address=None *)
        `Assoc
          [ "ts", `Float (now -. 30.0); "keeper", `String "k-unattr"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "disposition", `String "completed"; "input", `String "truncated"
          ]
      ; (* 6. over_budget ur_location=None ur_address=Some *)
        `Assoc
          [ "ts", `Float (now -. 25.0); "keeper", `String "k-addr-noloc"
          ; "execution_id", `String "exec-http-6"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "disposition", `String "completed"; "input", `String "truncated"
          ; "tool_observation", obs ~codebase:masc_codebase ~turn_ref:"trace-http#66"
          ]
      ; (* 7. Unknown_descriptor with & without action_radius *)
        `Assoc
          [ "ts", `Float (now -. 20.0); "keeper", `String "k-unk-loc"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.unknown_v99" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"; "input", edit_input
          ]
      ; `Assoc
          [ "ts", `Float (now -. 15.0); "keeper", `String "k-unk-noloc"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.unknown_v99" ]
          ; "disposition", `String "completed"; "input", edit_input
          ]
      ; (* 8. Malformed Edit missing old_string *)
        `Assoc
          [ "ts", `Float (now -. 10.0); "keeper", `String "k-malformed"
          ; "route_evidence", `Assoc [ "descriptor_id", `String "agent.edit_file" ]
          ; "action_radius", `Assoc [ "target_path", `String "repos/masc/lib/a.ml" ]
          ; "disposition", `String "completed"
          ; "input", `Assoc [ "file_path", `String "lib/a.ml"; "new_string", `String "new" ]
          ]
      ]
    in
    List.iter (Dated_jsonl.append store) rows;
    let tally = Masc.Keeper_tool_call_file_change.classify_all rows in
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let file_resp =
      dispatch router
        (http_request ~meth:`GET ~headers:admin
           ~path:"/api/v1/ide/file-activity?repo_id=masc&file_path=lib/a.ml&window_hours=24" ())
    in
    check_status "file-activity 200" 200 file_resp;
    let file_data = file_resp |> response_body |> Yojson.Safe.from_string |> Json.member "data" in
    check int "calls_in_window matches classify_all"
      (Masc.Keeper_tool_call_file_change.rows_counted tally)
      (file_data |> Json.member "calls_in_window" |> Json.to_int);
    let file_changes = file_data |> Json.member "changes" |> Json.to_list in
    check (list string) "file-activity keepers" [ "k-addressed"; "k-legacy" ]
      (List.map (fun c -> c |> Json.member "keeper" |> Json.to_string) file_changes);
    check (list (option string)) "file-activity turn_ref JSON"
      [ Some "trace-http#11"; Some "trace-legacy#22" ]
      (List.map (fun c -> c |> Json.member "turn_ref" |> Json.to_string_option) file_changes);
    check int "incomplete_over_budget" 1
      (file_data |> Json.member "incomplete_over_budget" |> Json.to_int);
    check int "incomplete_malformed" 2
      (file_data |> Json.member "incomplete_malformed" |> Json.to_int);
    check int "unattributed_over_budget" 2
      (file_data |> Json.member "unattributed_over_budget" |> Json.to_int);
    check int "unattributed_malformed" 1
      (file_data |> Json.member "unattributed_malformed" |> Json.to_int);
    let repo_resp =
      dispatch router
        (http_request ~meth:`GET ~headers:admin
           ~path:"/api/v1/ide/repository-activity?repo_id=masc&window_hours=24" ())
    in
    check_status "repository-activity 200" 200 repo_resp;
    let repo_data = repo_resp |> response_body |> Yojson.Safe.from_string |> Json.member "data" in
    let repo_changes = repo_data |> Json.member "changes" |> Json.to_list in
    check (list (option string)) "repository-activity turn_ref JSON"
      [ Some "trace-http#11"; Some "trace-legacy#22" ]
      (List.map (fun c -> c |> Json.member "turn_ref" |> Json.to_string_option) repo_changes);
    check int "repository-activity incomplete" 3
      (repo_data |> Json.member "incomplete" |> Json.to_int);
    check int "repository-activity unattributed excludes ur_address=Some" 2
      (repo_data |> Json.member "unattributed" |> Json.to_int)))
;;

let test_activity_endpoints_return_503_when_index_unavailable () =
  with_ide_server (fun ~base_path ~state:_ ~router ~fx ->
    let repository = repository_fixture ~id:"masc" ~url:masc_remote ~local_path:base_path in
    (match Repo_store.save_all ~base_path [repository] with Ok () -> () | Error e -> fail e);
    Masc.Keeper_tool_call_log.init ~base_path ();
    let store = match Masc.Keeper_tool_call_log.store () with
      | Some store -> store | None -> fail "tool-call store was not initialized" in
    let ledger_dir = Dated_jsonl.base_dir store in
    Fun.protect ~finally:(fun () ->
      Masc.Keeper_tool_call_index.forget_for_ledger ~ledger_dir;
      Dated_jsonl.close store;
      Masc.Keeper_tool_call_log.reset_for_testing ()) (fun () ->
    let db_path = Masc.Keeper_tool_call_index.database_path ~ledger_dir in
    Fs_compat.mkdir_p ledger_dir;
    Unix.mkdir db_path 0o700;
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    List.iter
      (fun (label, path) ->
        let response = dispatch router (http_request ~meth:`GET ~path ~headers:admin ()) in
        check_status (label ^ " returns 503 on index failure") 503 response;
        let body = response |> response_body |> Yojson.Safe.from_string in
        check bool (label ^ " ok=false") false (body |> Json.member "ok" |> Json.to_bool);
        check string (label ^ " refusal code") "tool_call_store_unavailable"
          (json_string_member label "code" body))
      [ "file-activity", "/api/v1/ide/file-activity?repo_id=masc&file_path=lib/a.ml&window_hours=24"
      ; "repository-activity", "/api/v1/ide/repository-activity?repo_id=masc&window_hours=24"
      ]))
;;

let () =
  run
    "server_ide_http"
    [ ( "route_registration"
      , [ test_case "read routes stay public" `Quick test_read_routes_stay_public
        ] )
    ; ( "activity"
      , [ test_case "repository activity covers all writers in one request" `Quick
            test_repository_activity_covers_all_writers
        ; test_case "repository activity needs no canonical remote" `Quick
            test_repository_activity_needs_no_canonical_remote
        ; test_case "repository activity reads the recorded attribution" `Quick
            test_repository_activity_reads_the_recorded_attribution
        ; test_case "GET file activity requires file path" `Quick
            test_get_file_activity_requires_a_file_path
        ; test_case "GET file activity rejects invalid window" `Quick
            test_get_file_activity_rejects_invalid_window
        ; test_case "GET file activity resolves project checkout" `Quick
            test_get_file_activity_resolves_the_project_checkout_exactly
        ; test_case "file activity cache retains exact windows" `Quick
            test_file_activity_windows_keep_exact_query
        ; test_case "GET file activity without a token returns 401" `Quick
            test_file_activity_requires_auth
        ; test_case "activity endpoints match classify_all across all 8 edge cases and emit turn_ref" `Quick
            test_activity_endpoints_parity_and_turn_ref
        ; test_case "activity endpoints return 503 when tool-call index is unavailable" `Quick
            test_activity_endpoints_return_503_when_index_unavailable
        ] )
    ]
;;
