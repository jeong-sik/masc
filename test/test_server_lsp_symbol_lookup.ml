(** Unit and HTTP route tests for [GET /api/v1/lsp/symbol-lookup]
    ({!Server_lsp_symbol_lookup}).

    Covers:
    - Strict query validation ([keeper], [symbol], [path], [cwd], [repo_id], [endpoint])
    - Structured JSON encoding and confidential-path filtering
    - Safe failure projection (no raw stderr or host paths echoed)
    - Route access ([Token_permission CanAdmin])
    - Private cache headers ([cache-control: private, no-store], [vary: Cookie, Authorization])
    - Stopped microVM guest -> HTTP 503 [workspace_sandbox_not_running] with ZERO boots
    - Unreachable runtime -> HTTP 503 [workspace_sandbox_not_read] *)

open Alcotest

module Lookup = Masc.Keeper_sandbox_code_lookup
module Read = Masc.Keeper_sandbox_tree_read
module Answer = Masc.Keeper_code_lookup
module Route = Server_lsp_symbol_lookup
module W = Server_routes_http_routes_workspace

let json_testable = testable Yojson.Safe.pp Yojson.Safe.equal

let uri_of params =
  Uri.make
    ~path:"/api/v1/lsp/symbol-lookup"
    ~query:(List.map (fun (k, v) -> k, [ v ]) params)
    ()
;;

let contains ~sub text = String_util.contains_substring text sub

(* --- Query validation --------------------------------------------------- *)

let test_query_validation_accepts_valid_shapes () =
  let ok label params =
    match Route.query_of_uri (uri_of params) with
    | Ok q -> q
    | Error msg -> failf "%s: expected Ok, got Error %S" label msg
  in
  let q1 = ok "keeper + symbol" [ "keeper", "ocaml-dev"; "symbol", "run_lookup" ] in
  check string "keeper trimmed" "ocaml-dev" q1.keeper;
  check string "symbol trimmed" "run_lookup" q1.symbol;
  check (option string) "omitted path is None" None q1.path;
  let q2 =
    ok
      "cwd + path combined and slashes normalized"
      [ "keeper", " ocaml-dev "
      ; "symbol", " Foo.bar "
      ; "cwd", "repos/masc/"
      ; "path", "lib/server/"
      ]
  in
  check string "keeper" "ocaml-dev" q2.keeper;
  check string "symbol" "Foo.bar" q2.symbol;
  check (option string) "combined path" (Some "repos/masc/lib/server") q2.path;
  let q3 = ok "cwd only" [ "keeper", "k"; "symbol", "x"; "cwd", "src" ] in
  check (option string) "cwd alone" (Some "src") q3.path;
  let q4 = ok "path only" [ "keeper", "k"; "symbol", "x"; "path", "src/a.ml" ] in
  check (option string) "path alone" (Some "src/a.ml") q4.path
;;

let test_query_validation_refuses_invalid_inputs () =
  let cases =
    [ "missing keeper", [ "symbol", "alpha" ]
    ; "repo_id alone", [ "repo_id", "masc"; "symbol", "alpha" ]
    ; "repo_id with keeper", [ "keeper", "k"; "repo_id", "masc"; "symbol", "alpha" ]
    ; "endpoint rejected", [ "keeper", "k"; "symbol", "alpha"; "endpoint", "remote" ]
    ; "blank keeper", [ "keeper", "   "; "symbol", "alpha" ]
    ; "keeper with slash", [ "keeper", "a/b"; "symbol", "alpha" ]
    ; "keeper traversal", [ "keeper", "../etc"; "symbol", "alpha" ]
    ; "keeper dot", [ "keeper", "."; "symbol", "alpha" ]
    ; "keeper leading dot", [ "keeper", ".hidden"; "symbol", "alpha" ]
    ; "keeper control char", [ "keeper", "k\n"; "symbol", "alpha" ]
    ; "keeper NUL", [ "keeper", "k\000x"; "symbol", "alpha" ]
    ; "missing symbol", [ "keeper", "k" ]
    ; "blank symbol", [ "keeper", "k"; "symbol", " \t " ]
    ; "symbol newline", [ "keeper", "k"; "symbol", "a\nb" ]
    ; "symbol CR", [ "keeper", "k"; "symbol", "a\rb" ]
    ; "symbol NUL", [ "keeper", "k"; "symbol", "a\000b" ]
    ; "symbol too long", [ "keeper", "k"; "symbol", String.make 201 'a' ]
    ; "symbol invalid utf8", [ "keeper", "k"; "symbol", "\xff\xfe" ]
    ; "blank path", [ "keeper", "k"; "symbol", "alpha"; "path", " " ]
    ; "absolute path", [ "keeper", "k"; "symbol", "alpha"; "path", "/etc/passwd" ]
    ; "path parent traversal", [ "keeper", "k"; "symbol", "alpha"; "path", "../secret" ]
    ; "path nested traversal", [ "keeper", "k"; "symbol", "alpha"; "path", "a/../../b" ]
    ; "path dot segment", [ "keeper", "k"; "symbol", "alpha"; "path", "./a.ml" ]
    ; "path backslash", [ "keeper", "k"; "symbol", "alpha"; "path", "a\\b" ]
    ; "path confidential .env", [ "keeper", "k"; "symbol", "alpha"; "path", "repo/.env" ]
    ; "path confidential .git", [ "keeper", "k"; "symbol", "alpha"; "path", "repo/.git/config" ]
    ; "path confidential credentials"
    , [ "keeper", "k"; "symbol", "alpha"; "path", "config/db_credentials.json" ]
    ; "blank cwd", [ "keeper", "k"; "symbol", "alpha"; "cwd", "  " ]
    ; "absolute cwd", [ "keeper", "k"; "symbol", "alpha"; "cwd", "/outside" ]
    ; "cwd traversal", [ "keeper", "k"; "symbol", "alpha"; "cwd", "../other" ]
    ; "cwd confidential .ssh", [ "keeper", "k"; "symbol", "alpha"; "cwd", ".ssh" ]
    ]
  in
  List.iter
    (fun (label, params) ->
       match Route.query_of_uri (uri_of params) with
       | Error _ -> ()
       | Ok _ -> failf "%s: expected 400 validation refusal" label)
    cases
;;

(* --- Structured JSON encoding & confidential filtering ------------------ *)

let test_lookup_json_shape_and_confidential_filtering () =
  let root = "/keeper" in
  let repo = root ^ "/repo" in
  let folder = repo ^ "\000d\000" in
  let finished output = Ok (Lookup.exit_of_ending Lookup.Finished, output) in
  let found hits =
    folder
    ^ String.concat
        ""
        (List.map (fun (file, line) -> Printf.sprintf "./%s\000%d:alpha\n" file line) hits)
  in
  let read_file definitions =
    String.concat
      ""
      ({|{"_type": "tag", "name": "file", "line": 1, "extras": "inputFile"}|}
       :: List.map
            (fun (name, line) ->
               Printf.sprintf {|%s{"_type": "tag", "name": "%s", "line": %d}|} "\n" name line)
            definitions)
    ^ "\n=\n"
  in
  let window lines = String.concat "\n" lines ^ "\n\000" in
  (* Confidential files (even > files_told_apart of them) are dropped BEFORE
     Ctags classification, excerpt reads, counts, notes, and truncation, so
     Ctags only sees [lib/a.mli] and [lib/a.ml] and notes stay empty. *)
  let secret_hits =
    List.init (Answer.files_told_apart + 3) (fun i ->
      Printf.sprintf "config/db_credentials_%03d.json" i, 1)
  in
  let answers =
    ref
      [ finished
          (found
             (secret_hits
              @ [ "lib/a.mli", 1
                ; "lib/a.ml", 2
                ; "lib/a.ml", 5
                ; "prod.env", 9
                ]))
      ; finished (folder ^ read_file [ "alpha", 1 ] ^ read_file [ "alpha", 2 ])
      ; finished
          (folder
           ^ window [ "val alpha : int -> string"; "(** Formats alpha. *)" ]
           ^ window [ "(* top *)"; "let alpha n = string_of_int n" ])
      ]
  in
  let asked_scripts = ref [] in
  let run ~timeout_sec:_ argv =
    asked_scripts := argv :: !asked_scripts;
    match !answers with
    | [] -> fail "unexpected sandbox call"
    | hd :: tl ->
      answers := tl;
      hd
  in
  let query : Route.query = { keeper = "k"; symbol = "alpha"; path = Some "repo" } in
  (match Route.lookup ~run ~budget_sec:15.0 ~root ~sandbox_path:repo ~query with
   | Error err -> failf "expected Ok JSON, got %d: %s" (Httpun.Status.to_code err.status) err.message
   | Ok json ->
     let expected =
       `Assoc
         [ "symbol", `String "alpha"
         ; "path", `String "repo"
         ; ( "definitions"
           , `List
               [ `Assoc
                   [ "path", `String "repo/lib/a.mli"
                   ; "line", `Int 1
                   ; "declaration", `String "val alpha : int -> string"
                   ; "comment", `String "Formats alpha."
                   ]
               ; `Assoc
                   [ "path", `String "repo/lib/a.ml"
                   ; "line", `Int 2
                   ; "declaration", `String "let alpha n = string_of_int n"
                   ; "comment", `Null
                   ]
               ] )
         ; ( "other_places"
           , `List [ `Assoc [ "path", `String "repo/lib/a.ml"; "lines", `List [ `Int 5 ] ] ] )
         ; "truncated", `Bool false
         ; "definitions_complete", `Bool true
         ; "notes", `List []
         ]
     in
     check json_testable "exact JSON shape with confidential files excluded pre-ctags" expected json);
  (* Verify the Ctags invocation received ONLY allowed files (no confidential paths). *)
  (match List.rev !asked_scripts with
   | [ search_argv; tags_argv; _windows_argv ] ->
     check
       bool
       "rg command includes confidential --iglob exclusions"
       true
       (contains ~sub:"*credentials*" (List.nth search_argv 2));
     check
       (list string)
       "ctags operands contain only allowed files"
       [ "./lib/a.mli"; "./lib/a.ml" ]
       (List.drop 7 tags_argv)
   | _ -> fail "expected search, tags, and windows sandbox calls");
  (* Missing Ctags must mark truncated=true and definitions_complete=false,
     distinct from a normal complete lookup with zero definitions. *)
  let complete_zero_answers =
    ref [ finished (found [ "lib/a.ml", 5 ]); finished (folder ^ read_file []) ]
  in
  let run_zero ~timeout_sec:_ _argv =
    match !complete_zero_answers with
    | [] -> fail "unexpected call"
    | hd :: tl ->
      complete_zero_answers := tl;
      hd
  in
  (match Route.lookup ~run:run_zero ~budget_sec:15.0 ~root ~sandbox_path:repo ~query with
   | Error err -> fail err.message
   | Ok json ->
     check bool "normal zero-def truncated=false" false Yojson.Safe.Util.(member "truncated" json |> to_bool);
     check
       bool
       "normal zero-def definitions_complete=true"
       true
       Yojson.Safe.Util.(member "definitions_complete" json |> to_bool));
  let no_ctags_answers =
    ref
      [ finished (found [ "lib/a.ml", 5 ])
      ; Ok (Lookup.exit_of_refusal Lookup.Ctags_missing, "")
      ]
  in
  let run_no_ctags ~timeout_sec:_ _argv =
    match !no_ctags_answers with
    | [] -> fail "unexpected call"
    | hd :: tl ->
      no_ctags_answers := tl;
      hd
  in
  (match Route.lookup ~run:run_no_ctags ~budget_sec:15.0 ~root ~sandbox_path:repo ~query with
   | Error err -> fail err.message
   | Ok json ->
     check bool "missing ctags truncated=true" true Yojson.Safe.Util.(member "truncated" json |> to_bool);
     check
       bool
       "missing ctags definitions_complete=false"
       false
       Yojson.Safe.Util.(member "definitions_complete" json |> to_bool));
  (* TOCTOU target swap between search and windows returns 409 workspace_file_changed. *)
  let swapped = root ^ "/elsewhere\000d\000" in
  let swap_answers =
    ref
      [ finished (found [ "lib/a.ml", 1 ])
      ; finished (folder ^ read_file [ "alpha", 1 ])
      ; finished (swapped ^ window [ "let alpha = 1" ])
      ]
  in
  let run_swap ~timeout_sec:_ _argv =
    match !swap_answers with
    | [] -> fail "unexpected call"
    | hd :: tl ->
      swap_answers := tl;
      hd
  in
  match Route.lookup ~run:run_swap ~budget_sec:15.0 ~root ~sandbox_path:repo ~query with
  | Ok _ -> fail "expected TOCTOU refusal"
  | Error err ->
    check int "TOCTOU swap returns 409" 409 (Httpun.Status.to_code err.status);
    check
      (option string)
      "TOCTOU swap code"
      (Some "workspace_file_changed")
      (Option.map Server_refusal.Code.to_string err.code)
;;

(* --- Safe error projection (no raw stderr / host paths) ----------------- *)

let test_error_of_failure_redacts_internal_details () =
  let secret_host_path = "/var/private-host/operator/.masc/stderr-token" in
  let check_err label failure expected_status expected_code =
    let err = Route.error_of_failure failure in
    check int (label ^ " status") expected_status (Httpun.Status.to_code err.status);
    check
      (option string)
      (label ^ " code")
      expected_code
      (Option.map Server_refusal.Code.to_string err.code);
    check
      bool
      (label ^ " never echoes host path/stderr")
      false
      (contains ~sub:secret_host_path err.message)
  in
  check_err
    "stopped sandbox"
    (Answer.Lane (Read.Not_running secret_host_path))
    503
    (Some "workspace_sandbox_not_running");
  check_err
    "unreadable sandbox"
    (Answer.Lane (Read.Unreadable secret_host_path))
    503
    (Some "workspace_sandbox_not_read");
  check_err
    "missing path"
    (Answer.Lane (Read.Refused Lookup.Path_missing))
    404
    (Some "workspace_file_unavailable");
  check_err
    "outside root"
    (Answer.Lane (Read.Refused Lookup.Outside_root))
    400
    (Some "invalid_path");
  check_err
    "confidential resolved target"
    (Answer.Lane (Read.Refused Lookup.Confidential_path))
    400
    (Some "invalid_path");
  check_err
    "TOCTOU place changed"
    (Answer.Lane (Read.Refused Lookup.Place_changed))
    409
    (Some "workspace_file_changed");
  check_err
    "rg missing"
    (Answer.Lane (Read.Refused Lookup.Rg_missing))
    503
    (Some "workspace_sandbox_not_read");
  check_err "rg search failed" Answer.Search_failed 502 None
;;

(* --- HTTP route, auth, private cache headers, and 0 stopped-VM boots ---- *)

let write_file path content =
  let rec mkdir_p dir =
    if not (Sys.file_exists dir)
    then (
      mkdir_p (Filename.dirname dir);
      Unix.mkdir dir 0o700)
  in
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let with_temp_dir f =
  let dir = Filename.temp_dir "masc-symbol-lookup-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let localhost_authority () =
  match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "localhost authority"
;;

let http_exchange ?(headers = []) ~router target =
  Server_request_authority.with_current (localhost_authority ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Masc.Http_server_eio.Router.dispatch
          router
          (Httpun.Reqd.request reqd)
          (Masc.Http_reqd.of_httpun reqd))
    in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let raw =
      Printf.sprintf
        "GET %s HTTP/1.0\r\nHost: localhost:8935\r\n%s\r\n"
        target
        extra_headers
    in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
    ignore
      (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string
                 output
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield when Buffer.length output = 0 ->
        let ready, resolve = Eio.Promise.create () in
        Httpun.Server_connection.yield_writer connection (fun () ->
          Eio.Promise.resolve resolve ());
        Eio.Promise.await ready;
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let raw_resp = Buffer.contents output in
    let boundary = Str.search_forward (Str.regexp_string "\r\n\r\n") raw_resp 0 in
    let header_block = String.sub raw_resp 0 boundary in
    let body_text = String.sub raw_resp (boundary + 4) (String.length raw_resp - boundary - 4) in
    let header_lines = Str.split (Str.regexp_string "\r\n") header_block in
    let status, rest_headers =
      match header_lines with
      | status_line :: rest ->
        (match String.split_on_char ' ' status_line with
         | _ :: code :: _ -> int_of_string code, rest
         | [] | [ _ ] -> fail ("malformed status line: " ^ status_line))
      | [] -> fail "empty HTTP response"
    in
    let resp_headers =
      List.filter_map
        (fun line ->
           match String.index_opt line ':' with
           | None -> None
           | Some idx ->
             let k = String.lowercase_ascii (String.trim (String.sub line 0 idx)) in
             let v = String.trim (String.sub line (idx + 1) (String.length line - idx - 1)) in
             Some (k, v))
        rest_headers
    in
    status, resp_headers, Yojson.Safe.from_string body_text)
;;

let check_private_headers label headers =
  check
    (option string)
    (label ^ ": cache-control is private, no-store")
    (Some "private, no-store")
    (List.assoc_opt "cache-control" headers);
  check
    (option string)
    (label ^ ": vary includes Cookie, Authorization")
    (Some "Cookie, Authorization")
    (List.assoc_opt "vary" headers)
;;

let with_router_fixture f =
  let old_state = Server_auth.For_testing.snapshot_server_state () in
  let old_startup = Masc.Server_startup_state.snapshot () in
  let old_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state old_state;
      Masc.Server_startup_state.For_testing.restore old_startup;
      match old_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio_context.with_test_env
         ~net:(Eio.Stdenv.net env)
         ~clock:(Eio.Stdenv.clock env)
         ~mono_clock:(Eio.Stdenv.mono_clock env)
         ~sw
         (fun () ->
            with_temp_dir (fun base_path ->
              Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
                Masc.Board.reset_global_for_test ();
                Masc.Board_dispatch.reset_for_test ();
                let state =
                  Masc.Mcp_server.create_state_eio
                    ~sw
                    ~proc_mgr:(Eio.Stdenv.process_mgr env)
                    ~fs:(Eio.Stdenv.fs env)
                    ~clock:(Eio.Stdenv.clock env)
                    ~mono_clock:(Eio.Stdenv.mono_clock env)
                    ~net:(Eio.Stdenv.net env)
                    ~base_path
                in
                let config = Masc.Mcp_server.workspace_config state in
                ignore (Masc.Workspace.init config ~agent_name:None);
                Masc.Mcp_server.For_testing.await_publication_recovery_initialization state;
                Server_auth.For_testing.restore_server_state (Some state);
                Masc.Server_startup_state.mark_state_ready ();
                let router = W.add_routes (Masc.Http_server_eio.Router.create ()) in
                let encode = Uri.pct_encode ~component:`Query_value in
                let binding =
                  "expected_base_path="
                  ^ encode (Unix.realpath base_path)
                  ^ "&expected_masc_root="
                  ^ encode (Unix.realpath (Masc.Workspace.masc_dir config))
                in
                let get ~headers params =
                  let qs =
                    binding
                    ^ String.concat
                        ""
                        (List.map (fun (k, v) -> "&" ^ k ^ "=" ^ encode v) params)
                  in
                  http_exchange ~headers ~router ("/api/v1/lsp/symbol-lookup?" ^ qs)
                in
                f ~fx ~state ~router ~get))))
;;

let test_route_requires_admin_session () =
  with_router_fixture (fun ~fx ~state:_ ~router ~get ->
    (match
       Masc.Http_server_eio.Router.resolve
         router
         (Httpun.Request.create `GET "/api/v1/lsp/symbol-lookup")
     with
     | `Matched route ->
       check
         bool
         "registered with Token_permission CanAdmin"
         true
         (route.Masc.Http_server_eio.Router.access
          = Masc.Route_access.Token_permission Masc_domain.CanAdmin)
     | `Method_not_allowed | `Not_found -> fail "GET /api/v1/lsp/symbol-lookup not registered");
    let query = [ "keeper", "ghost"; "symbol", "alpha" ] in
    let status_anon, _, _ = get ~headers:[] query in
    check int "unauthenticated gets 401" 401 status_anon;
    let status_member, _, _ = get ~headers:(Masc_test_rbac_fixture.worker_headers fx) query in
    check int "member session gets 403" 403 status_member;
    let status_pat, _, _ = get ~headers:(Masc_test_rbac_fixture.pat_headers fx.admin_pat) query in
    check int "admin PAT gets 403" 403 status_pat;
    let status_admin, headers_admin, body_admin =
      get ~headers:(Masc_test_rbac_fixture.admin_headers fx) query
    in
    check int "admin session reaches handler (404 unknown keeper)" 404 status_admin;
    check_private_headers "404 response" headers_admin;
    check bool "ok is false" false Yojson.Safe.Util.(member "ok" body_admin |> to_bool))
;;

let test_route_refuses_bad_query_before_keeper_lookup () =
  with_router_fixture (fun ~fx ~state:_ ~router:_ ~get ->
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    List.iter
      (fun (label, params) ->
         let status, headers, body = get ~headers:admin params in
         check int (label ^ " status 400") 400 status;
         check_private_headers label headers;
         check bool (label ^ " ok=false") false Yojson.Safe.Util.(member "ok" body |> to_bool))
      [ "missing keeper", [ "symbol", "alpha" ]
      ; "repo_id refused", [ "repo_id", "masc"; "symbol", "alpha" ]
      ; "missing symbol", [ "keeper", "ghost" ]
      ; "traversal path", [ "keeper", "ghost"; "symbol", "alpha"; "path", "../etc" ]
      ; "confidential path", [ "keeper", "ghost"; "symbol", "alpha"; "path", ".env" ]
      ])
;;

let test_stopped_microvm_returns_503_without_booting () =
  with_router_fixture (fun ~fx ~state ~router:_ ~get ->
    match state.proc_mgr, state.fs, state.clock with
    | None, _, _ | _, None, _ | _, _, None -> fail "fixture state has Eio handles"
    | Some proc_mgr, Some fs, Some clock ->
      let config = Masc.Mcp_server.workspace_config state in
      Process_eio.init ~cwd_default:Eio.Path.(fs / config.base_path) ~proc_mgr ~clock;
      Fun.protect ~finally:Process_eio.reset_for_testing
      @@ fun () ->
      let name = "stopped-vm-keeper" in
      Masc_test_rbac_fixture.register_operator_keeper fx name;
      write_file
        (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path name)
        {|[keeper]
instructions = "Symbol lookup stopped VM fixture"
sandbox_profile = "microvm"
microvm_backend = "apple_container"
sandbox_image = "base"
|};
      let meta =
        match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
        | Ok m -> m
        | Error detail -> fail detail
      in
      (match Masc.Keeper_meta_store.replace_snapshot config meta with
       | Ok () -> ()
       | Error detail -> fail detail);
      (match Masc.Keeper_meta_store.read_effective_meta config name with
       | Ok (Some effective) ->
         let host_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config effective in
         let rec mkdir_p dir =
           if not (Sys.file_exists dir)
           then (
             mkdir_p (Filename.dirname dir);
             Unix.mkdir dir 0o700)
         in
         mkdir_p host_root
       | Ok None -> fail "fixture Keeper metadata is unavailable"
       | Error detail -> failf "fixture Keeper configuration: %s" detail);
      with_temp_dir (fun bin ->
        let runtime_answers = Filename.concat bin "runtime-answers" in
        let boot_marker = Filename.concat bin "booted" in
        let cli = Filename.concat bin "container" in
        write_file
          cli
          (Printf.sprintf
             "#!/bin/sh\n\
              case \"$1\" in\n\
                run|start|create) touch %s; exit 99 ;;\n\
                list) if [ -e %s ]; then echo '[]'; exit 0; fi ;;\n\
              esac\n\
              echo 'secret-stderr-path %s' >&2\n\
              exit 1\n"
             (Filename.quote boot_marker)
             (Filename.quote runtime_answers)
             (Filename.quote config.base_path));
        Unix.chmod cli 0o755;
        let search_path = bin ^ ":" ^ Option.value ~default:"" (Sys.getenv_opt "PATH") in
        Masc_test_deps.with_process_env "PATH" (Some search_path) (fun () ->
          let admin = Masc_test_rbac_fixture.admin_headers fx in
          let status_down, headers_down, body_down =
            get ~headers:admin [ "keeper", name; "symbol", "alpha" ]
          in
          check int "unreachable runtime answers 503" 503 status_down;
          check_private_headers "503 unreadable" headers_down;
          check
            string
            "unreachable runtime code"
            "workspace_sandbox_not_read"
            Yojson.Safe.Util.(member "code" body_down |> to_string);
          check
            bool
            "unreadable response never leaks host path or stderr"
            false
            (contains ~sub:config.base_path (Yojson.Safe.to_string body_down)
             || contains ~sub:"secret-stderr-path" (Yojson.Safe.to_string body_down));
          check bool "zero VM boots when runtime fails" false (Sys.file_exists boot_marker);
          write_file runtime_answers "";
          let status_stopped, headers_stopped, body_stopped =
            get ~headers:admin [ "keeper", name; "symbol", "alpha" ]
          in
          check int "stopped microVM answers 503" 503 status_stopped;
          check_private_headers "503 stopped" headers_stopped;
          check
            string
            "stopped microVM code"
            "workspace_sandbox_not_running"
            Yojson.Safe.Util.(member "code" body_stopped |> to_string);
          check
            bool
            "stopped microVM response never leaks host path"
            false
            (contains ~sub:config.base_path (Yojson.Safe.to_string body_stopped));
          check bool "ZERO stopped-VM boots triggered" false (Sys.file_exists boot_marker))))
;;

let () =
  run
    "server_lsp_symbol_lookup"
    [ ( "query"
      , [ test_case "valid query shapes" `Quick test_query_validation_accepts_valid_shapes
        ; test_case "refuses invalid and traversal inputs" `Quick
            test_query_validation_refuses_invalid_inputs
        ] )
    ; ( "projection"
      , [ test_case "structured JSON shape and confidential filtering" `Quick
            test_lookup_json_shape_and_confidential_filtering
        ; test_case "error projection redacts internal details" `Quick
            test_error_of_failure_redacts_internal_details
        ] )
    ; ( "http_route"
      , [ test_case "requires CanAdmin session and sets private cache headers" `Quick
            test_route_requires_admin_session
        ; test_case "refuses malformed queries before keeper lookup" `Quick
            test_route_refuses_bad_query_before_keeper_lookup
        ; test_case "stopped microVM answers 503 workspace_sandbox_not_running with 0 boots"
            `Quick test_stopped_microvm_returns_503_without_booting
        ] )
    ]
;;
