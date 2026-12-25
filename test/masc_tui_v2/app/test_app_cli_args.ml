open Masc_tui_core
open Masc_tui_net
open Masc_tui_app
open Test_app_fixture

let test_cli_info_flags () =
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "deadbeef1234")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "version with embedded commit"
        "1.2.3 (deadbeef)" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_version");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "abc")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "version with short commit" "1.2.3 (abc)" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_version for short commit");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:None ~env:empty_env
       ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "bare version without commit" "1.2.3" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected bare Print_version when build_commit = None");
  (match
     Cli_args.parse ~version:"1.2.3" ~build_commit:(Some "   ") ~env:empty_env
       ~cwd:"/tmp/ws" [ "--version" ]
   with
  | Cli_args.Info (Cli_args.Print_version v) ->
      Alcotest.(check string) "bare version on blank commit" "1.2.3" v
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected bare Print_version when build_commit is blank");
  (match
     Cli_args.parse ~version:"1.2.3"
       ~build_commit:(Some "0123456789abcdef0123456789abcdef01234567")
       ~env:empty_env ~cwd:"/tmp/ws" [ "--build-commit" ]
   with
  | Cli_args.Info (Cli_args.Print_build_commit (Some sha)) ->
      Alcotest.(check string) "commit sha"
        "0123456789abcdef0123456789abcdef01234567" sha
  | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected Print_build_commit");
  List.iter
    (fun flag ->
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/ws" [ flag ] with
      | Cli_args.Info (Cli_args.Print_help text) ->
          List.iter
            (fun required ->
              Alcotest.(check bool)
                ("help contains " ^ required)
                true
                (contains_substring ~needle:required text))
            [
              "--port";
              "--base-path";
              "--url";
              "--theme";
              "--themes-dir";
              "muted_graphite";
              "solarized_dark";
              "catppuccin_mocha";
              "--lang";
              "--no-auto-start";
              "--version";
              "--build-commit";
            ]
      | Cli_args.Run _ | Cli_args.Info _ | Cli_args.Parse_error _ ->
          Alcotest.fail ("expected Print_help for " ^ flag))
    [ "--help"; "-h" ]

(* A configured cwd beats any recorded default inherited by this test. *)
let test_cli_workspace_ignores_the_environment () =
  let env = function
    | "HOME" | "MASC_HOST" | "MASC_HTTP_PORT" -> None
    | _ -> Some "/decoy/from-the-environment"
  in
  let cwd = Filename.temp_dir "tui-session-" "" |> Unix.realpath in
  let state = Filename.concat cwd ".masc" in
  let config = Filename.concat state "config" in
  Unix.mkdir state 0o700;
  Unix.mkdir config 0o700;
  let connection = Filename.concat config "connection.toml" in
  Out_channel.with_open_bin connection (fun oc ->
      output_string oc "[server]\nhttp_port = 9000\n");
  Fun.protect
    ~finally:(fun () ->
      Sys.remove connection; Unix.rmdir config; Unix.rmdir state; Unix.rmdir cwd)
    (fun () ->
       match Cli_args.parse ~env ~cwd [] with
       | Cli_args.Run cfg ->
         Alcotest.(check (option string)) "the current workspace names the session"
           (Some cwd) (Result.to_option cfg.base_path);
         Alcotest.(check int) "the port saved for the workspace" 9000 cfg.port;
         Alcotest.(check string) "workspace" (Filename.basename cwd) cfg.workspace
       | Cli_args.Info _ | Cli_args.Parse_error _ ->
         Alcotest.fail "expected valid Run config")

let test_cli_named_workspace_root () =
  let cwd = Unix.realpath (Filename.get_temp_dir_name ()) in
  match Cli_args.parse ~env:empty_env ~cwd [ "--base-path"; "./.masc" ] with
  | Cli_args.Run cfg ->
      Alcotest.(check (option string)) "workspace root above .masc" (Some cwd)
        (Result.to_option cfg.base_path);
      Alcotest.(check bool) "named workspace" true cfg.base_path_explicit
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid Run config"

let test_cli_flags_and_urls () =
  let env = function
    | "HOME" -> Some "/tmp/fake-home"
    | _ -> None
  in
  (match
     Cli_args.parse ~env ~cwd:"/tmp/cwd"
       [
         "--port";
         "9123";
         "--base-path";
         "~/my-workspace";
         "--theme";
         "arcade";
         "--lang";
         "en";
         "--no-auto-start";
       ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check string) "scheme" "http" cfg.scheme;
      Alcotest.(check string) "host" "127.0.0.1" cfg.host;
      Alcotest.(check int) "port" 9123 cfg.port;
      Alcotest.(check (option string)) "base_path"
        (Some (Filename.concat (Unix.realpath "/tmp") "fake-home/my-workspace"))
        (Result.to_option cfg.base_path);
      Alcotest.(check string) "workspace" "my-workspace" cfg.workspace;
      Alcotest.(check bool) "theme" true
        (Theme.equal_preset cfg.theme Theme.Arcade_hi);
      Alcotest.(check bool) "lang" true (Say.equal_lang cfg.lang Say.Lang_en);
      Alcotest.(check bool) "theme_explicit set" true cfg.theme_explicit;
      Alcotest.(check bool) "lang_explicit set" true cfg.lang_explicit;
      Alcotest.(check bool) "auto_start disabled" false cfg.auto_start
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid Run config");
  (match
     Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd"
       [ "--url=https://masc.example.internal:8443"; "--theme=paper"; "--lang=ko" ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check string) "https scheme" "https" cfg.scheme;
      Alcotest.(check string) "url host" "masc.example.internal" cfg.host;
      Alcotest.(check int) "url port" 8443 cfg.port;
      Alcotest.(check bool) "paper theme" true
        (Theme.equal_preset cfg.theme Theme.Paper_light);
      Alcotest.(check bool) "ko lang" true (Say.equal_lang cfg.lang Say.Lang_ko);
      Alcotest.(check bool) "auto_start default true" true cfg.auto_start
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected valid URL Run config");
  List.iter
    (fun preset ->
      let name = Theme.preset_name preset in
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd" [ "--theme"; name ] with
      | Cli_args.Run cfg ->
          Alcotest.(check bool) ("--theme " ^ name) true
            (Theme.equal_preset cfg.theme preset);
          Alcotest.(check bool) ("--theme " ^ name ^ " sets theme_explicit") true
            cfg.theme_explicit
      | Cli_args.Info _ | Cli_args.Parse_error _ ->
          Alcotest.fail ("expected valid Run config for --theme " ^ name))
    Theme.all_presets;
  (match
     Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd"
       [ "--url"; "https://masc.example.internal" ]
   with
  | Cli_args.Run cfg ->
      Alcotest.(check int) "https default port" 443 cfg.port;
      Alcotest.(check bool) "theme_explicit false when omitted" false
        cfg.theme_explicit;
      Alcotest.(check bool) "lang_explicit false when omitted" false
        cfg.lang_explicit
  | Cli_args.Info _ | Cli_args.Parse_error _ ->
      Alcotest.fail "expected https default port 443")

let test_cli_rejects_invalid_inputs () =
  let bad_cases =
    [
      [ "--port"; "0" ];
      [ "--port"; "-5" ];
      [ "--port"; "65536" ];
      [ "--port"; "not-a-number" ];
      [ "--port" ];
      [ "--theme"; "neon-cyber" ];
      [ "--lang"; "fr" ];
      [ "--url"; "ftp://127.0.0.1:8935" ];
      [ "--url"; "http://127.0.0.1:8935/extra/path" ];
      [ "--url"; "http://127.0.0.1:0" ];
      [ "--host"; "localhost:9000" ];
      [ "--host"; "http://localhost" ];
      [ "--unknown-flag" ];
    ]
  in
  List.iter
    (fun argv ->
      match Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd" argv with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail
            ("expected Parse_error for: " ^ String.concat " " argv))
    bad_cases;
  List.iter
    (fun raw ->
      let env = function "MASC_HOST" -> Some raw | _ -> None in
      match Cli_args.parse ~env ~cwd:"/tmp/cwd" [] with
      | Cli_args.Parse_error _ -> ()
      | Cli_args.Run _ | Cli_args.Info _ ->
          Alcotest.fail ("expected Parse_error for MASC_HOST=" ^ raw))
    [ "localhost:9000"; "http://localhost" ]

(* [--host] and [MASC_HOST] say what a server listens on. The server answers no
   request sent to a wildcard, so the client calls it on this computer. *)
let test_cli_calls_a_server_where_it_answers () =
  let from_flag host =
    Cli_args.parse ~env:empty_env ~cwd:"/tmp/cwd" [ "--port"; "9123"; "--host"; host ]
  in
  let from_env host =
    let env = function "MASC_HOST" -> Some host | _ -> None in
    Cli_args.parse ~env ~cwd:"/tmp/cwd" [ "--port"; "9123" ]
  in
  List.iter
    (fun (host, listens_on, url, is_here) ->
      List.iter
        (fun (door, parse) ->
          let says what = Printf.sprintf "%s %s: %s" door host what in
          match parse host with
          | Cli_args.Info _ | Cli_args.Parse_error _ ->
              Alcotest.fail (says "expected valid Run config")
          | Cli_args.Run cfg ->
              Alcotest.(check string) (says "a server started here listens on it")
                listens_on cfg.host;
              Alcotest.(check string) (says "requests go where it answers") url
                (Http_client.build_url
                   (Local_operator_login.endpoint_of_cli
                      ~credential:Http_client.No_credential cfg)
                   ~path:"/health");
              Alcotest.(check bool) (says "the local sign-in is for this computer")
                is_here
                (Local_operator_login.allow_local_credential_discovery cfg))
        [ ("--host", from_flag); ("MASC_HOST", from_env) ])
    [
      ("0.0.0.0", "0.0.0.0", "http://127.0.0.1:9123/health", true);
      ("::", "::", "http://[::1]:9123/health", true);
      ("::1", "::1", "http://[::1]:9123/health", true);
      ("[::1]", "::1", "http://[::1]:9123/health", true);
      ("LOCALHOST", "localhost", "http://localhost:9123/health", true);
      ("127.0.0.2", "127.0.0.2", "http://127.0.0.2:9123/health", true);
      ("192.168.1.20", "192.168.1.20", "http://192.168.1.20:9123/health", false);
      ("masc.example", "masc.example", "http://masc.example:9123/health", false);
    ]

let test_cli_non_tty_detection () =
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:false ~stdout_is_tty:true
       ~term_env:(Some "xterm-256color")
   with
  | Cli_args.Non_tty { exit_code; reason } ->
      Alcotest.(check int) "non-tty stdin exit 2" 2 exit_code;
      Alcotest.(check bool) "non-empty reason" true (String.length reason > 0)
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for non-tty stdin");
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:false
       ~term_env:(Some "xterm-256color")
   with
  | Cli_args.Non_tty { exit_code; _ } ->
      Alcotest.(check int) "non-tty stdout exit 2" 2 exit_code
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for non-tty stdout");
  (match
     Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:true
       ~term_env:(Some "dumb")
   with
  | Cli_args.Non_tty { exit_code; _ } ->
      Alcotest.(check int) "TERM=dumb exit 2" 2 exit_code
  | Cli_args.Tty_ok -> Alcotest.fail "expected Non_tty for TERM=dumb");
  match
    Cli_args.check_tty_pure ~stdin_is_tty:true ~stdout_is_tty:true
      ~term_env:(Some "xterm-256color")
  with
  | Cli_args.Tty_ok -> ()
  | Cli_args.Non_tty _ -> Alcotest.fail "expected Tty_ok for interactive TTY"

let suites =
  [ ( "cli_args"
    , [ Alcotest.test_case "info flags (--version, --build-commit, --help)"
            `Quick test_cli_info_flags
      ; Alcotest.test_case "flags, URLs, themes, languages" `Quick
            test_cli_flags_and_urls
      ; Alcotest.test_case "canonical named workspace"
            `Quick test_cli_named_workspace_root
      ; Alcotest.test_case "workspace is not read from the environment" `Quick
            test_cli_workspace_ignores_the_environment
      ; Alcotest.test_case "invalid ports, themes, langs, URLs rejected"
            `Quick test_cli_rejects_invalid_inputs
      ; Alcotest.test_case "requests go where the named server answers" `Quick
            test_cli_calls_a_server_where_it_answers
      ; Alcotest.test_case "non-TTY exit code 2 detection" `Quick
            test_cli_non_tty_detection
      ] )
  ]
