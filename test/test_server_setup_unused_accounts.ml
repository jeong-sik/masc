(* The operator's account homes no provider declares. Removing one: only an
   unused home goes, never one a login is running on, runtime.toml is not
   written, and the setup registry forgets the home. Its routes answer the
   operator only, and an addition lands only while its home is on disk. *)

open Alcotest
open Masc
module U = Server_setup_unused_accounts.For_testing
module A = Server_setup_account_addition.For_testing
module L = Runtime_account_home_layout
module Session = Runtime_setup_login_session
module Actions = Server_runtime_setup_actions

let runtime_toml ~declared =
  Printf.sprintf
    {|[providers.codex_acct1]
display-name = "Codex one"
protocol = "codex-app-server"
command = "codex"
account-home = "%s"

[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-5.6", accounts = ["codex_acct1"] }]

[runtime.services.codex.models."gpt-5.6"]
max-context = 272000
|}
    declared

let read path = In_channel.with_open_bin path In_channel.input_all

(* A workspace with a declared Codex home and an unused one, and a setup
   registry of its own, so the operator's registry is never read. *)
let with_workspace f =
  let previous = Sys.getenv_opt "XDG_CONFIG_HOME" in
  let config_home = Unix.realpath (Filename.temp_dir "unused-accounts-config" "") in
  let base_path = Unix.realpath (Filename.temp_dir "unused-accounts" "") in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "XDG_CONFIG_HOME" (Option.value previous ~default:"");
      Fs_compat.remove_tree config_home;
      Fs_compat.remove_tree base_path)
    (fun () ->
       Unix.putenv "XDG_CONFIG_HOME" config_home;
       let runtime_root = Common.masc_dir_from_base_path ~base_path in
       Unix.mkdir runtime_root 0o700;
       Unix.mkdir (Filename.concat runtime_root "config") 0o700;
       let home account_id =
         match Runtime_account_home_folder.make ~runtime_root ~account_id ~client:L.Codex_home with
         | Ok home -> home
         | Error detail -> failf "the home %s was not made: %s" account_id detail
       in
       let declared = home "declared" in
       let unused = home "unused" in
       let config = Server_runtime_setup_actions.config_path ~base_path in
       Out_channel.with_open_bin config (fun oc -> output_string oc (runtime_toml ~declared));
       Eio_main.run (fun (_ : Eio_unix.Stdenv.base) -> f base_path config declared unused))

let remove ~base_path account_id =
  match U.remove_home ~base_path ~actor:"operator" L.Codex_home ~account_id with
  | Ok () -> "removed"
  | Error (status, (_ : string)) -> Httpun.Status.to_string status

let test_an_unused_home_goes_and_its_references_with_it () =
  with_workspace @@ fun base_path config declared unused ->
  let before = read config in
  let register account_home =
    match
      Runtime_setup_accounts.register_home ~workspace:base_path ~integration_id:"codex"
        ~cli_path:"codex" ~account_home
    with
    | Ok reference -> reference
    | Error error -> failf "the home was not registered: %s" (Runtime_setup_accounts.error_message error)
  in
  let registered = register unused in
  let kept = register declared in
  let resolves reference =
    Result.is_ok
      (Runtime_setup_accounts.resolve ~workspace:base_path ~integration_id:"codex" ~cli_path:"codex"
         reference)
  in
  check string "the unused home" "removed" (remove ~base_path "unused");
  check bool "is gone" false (Sys.file_exists unused);
  check bool "the declared home stays" true (Sys.file_exists declared);
  check string "runtime.toml is not written" before (read config);
  check bool "the registry no longer resolves it" false (resolves registered);
  check bool "the registry still resolves another home" true (resolves kept)

let test_a_declared_or_unknown_home_stays () =
  with_workspace @@ fun base_path (_ : string) declared (_ : string) ->
  check string "a declared home" "409" (remove ~base_path "declared");
  check bool "stays" true (Sys.file_exists declared);
  check string "no such home" "404" (remove ~base_path "missing");
  check string "a path" "404" (remove ~base_path "../codex/declared")

(* A Codex provider with no account-home runs on the inherited CODEX_HOME;
   the home that names is in use, though no provider spells it. *)
let test_a_home_a_provider_runs_on_without_naming_it_stays () =
  with_workspace @@ fun base_path config (_ : string) unused ->
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 config (fun oc ->
    output_string oc
      {|
[providers.codex_inherited]
display-name = "Codex inherited"
protocol = "codex-app-server"
command = "codex"

[runtime.orders.inherited]
steps = [{ service = "codex", model = "gpt-5.6", accounts = ["codex_inherited"] }]
|});
  let previous = Sys.getenv_opt "CODEX_HOME" in
  Fun.protect ~finally:(fun () -> Unix.putenv "CODEX_HOME" (Option.value previous ~default:""))
  @@ fun () ->
  Unix.putenv "CODEX_HOME" unused;
  check string "the home CODEX_HOME names" "409" (remove ~base_path "unused");
  check bool "stays" true (Sys.file_exists unused)

let test_a_home_a_login_runs_on_stays () =
  with_workspace @@ fun base_path (_ : string) (_ : string) unused ->
  let refused =
    Session.with_session ~workspace:base_path ~actor:(Session.Agent "operator")
      ~account_key:(Unix.realpath unused)
      (fun (_ : Session.t) -> Ok (remove ~base_path "unused"))
  in
  check (result string reject) "refused while the login runs" (Ok "409") refused;
  check bool "stays" true (Sys.file_exists unused);
  check string "and goes once it ended" "removed" (remove ~base_path "unused")

(* What a request answers: its status and its body. *)
let request router ~headers ~method_ ~path ~body =
  let authority =
    match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
    | Ok authority -> authority
    | Error `Malformed -> fail "invalid fixture authority"
  in
  Server_request_authority.with_current authority (fun () ->
    let output = Buffer.create 512 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let wire =
      Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n%s"
        method_ path extra_headers (String.length body) body
    in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes =
          List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let response = Buffer.contents output in
    let code =
      match String.split_on_char ' ' response with
      | _ :: code :: _ -> code
      | _ -> fail "missing HTTP status"
    in
    let separator = "\r\n\r\n" in
    let rec body_from at =
      if at + String.length separator > String.length response then ""
      else if String.equal (String.sub response at (String.length separator)) separator then
        let start = at + String.length separator in
        String.sub response start (String.length response - start)
      else body_from (at + 1)
    in
    let body = body_from 0 in
    code, body)

let unused_path = "/api/v1/setup/host-accounts/unused"
let check_path = unused_path ^ "/check"
let add_path = unused_path ^ "/add"
let remove_path = unused_path ^ "/remove"

let home_body ?(models = []) account_id =
  Yojson.Safe.to_string
    (`Assoc
       ([ "client", `String "codex"; "account_id", `String account_id ]
        @ match models with
        | [] -> []
        | models -> [ "models", `List (List.map (fun id -> `String id) models) ]))

let test_the_routes_answer_the_operator () =
  let previous = Sys.getenv_opt "XDG_CONFIG_HOME" in
  let config_home = Unix.realpath (Filename.temp_dir "unused-routes-config" "") in
  let base = Unix.realpath (Filename.temp_dir "unused-routes" "") in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "XDG_CONFIG_HOME" (Option.value previous ~default:"");
      Fs_compat.remove_tree config_home;
      Fs_compat.remove_tree base)
    (fun () ->
       Unix.putenv "XDG_CONFIG_HOME" config_home;
       Eio_main.run (fun env ->
         Masc_test_rbac_fixture.with_fixture ~base_path:base (fun fx ->
           Eio.Switch.run (fun sw ->
             let state = Mcp_server.For_testing.create_state ~base_path:base in
             let admin_get = Masc_test_rbac_fixture.admin_headers fx in
             let admin_post =
               Masc_test_rbac_fixture.admin_headers ~origin:"http://localhost:8935" ~unsafe:true fx
             in
             let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
             let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
             let previous_state = Server_auth.For_testing.snapshot_server_state () in
             Eio.Switch.on_release sw (fun () ->
               Server_auth.For_testing.restore_server_state previous_state);
             Server_auth.publish_server_state state;
             let router =
               Server_routes_http_routes_dashboard.add_routes ~sw ~clock:(Eio.Stdenv.clock env)
                 (Http_server_eio.Router.create ())
             in
             let runtime_root = Common.masc_dir_from_base_path ~base_path:base in
             Fs_compat.mkdir_p (Filename.concat runtime_root "config");
             let home account_id =
               match Runtime_account_home_folder.make ~runtime_root ~account_id ~client:L.Codex_home with
               | Ok home -> home
               | Error detail -> failf "the home %s was not made: %s" account_id detail
             in
             let declared = home "declared" in
             let unused = home "unused" in
             Out_channel.with_open_bin (Actions.config_path ~base_path:base) (fun oc ->
               output_string oc (runtime_toml ~declared));
             let status ~headers method_ path body =
               fst (request router ~headers ~method_ ~path ~body)
             in
             List.iter
               (fun (method_, path) ->
                  check string ("anonymous " ^ path) "401" (status ~headers:[] method_ path "{}");
                  check string ("worker " ^ path) "403" (status ~headers:worker method_ path "{}");
                  check string ("admin PAT " ^ path) "403" (status ~headers:admin_pat method_ path "{}"))
               [ "GET", unused_path; "POST", check_path; "POST", add_path; "POST", remove_path ];
             let code, body = request router ~headers:admin_get ~method_:"GET" ~path:unused_path ~body:"" in
             check string "the list answers" "200" code;
             let accounts =
               Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "accounts" |> to_list)
             in
             check (list string) "only the unused home is listed" [ "codex/unused" ]
               (List.map
                  (fun account ->
                     Yojson.Safe.Util.(
                       to_string (member "client" account) ^ "/" ^ to_string (member "account_id" account)))
                  accounts);
             let account_line accounts =
               match accounts with
               | [ listed ] ->
                 let line = Yojson.Safe.Util.member "account" listed in
                 Yojson.Safe.Util.(to_string (member "state" line)),
                 Yojson.Safe.Util.(
                   match member "email" line, member "cause" line with
                   | `String email, _ -> email
                   | _, `String cause -> cause
                   | _ -> fail "the account line names neither an email nor a cause")
               | _ -> fail "one unused home is listed"
             in
             check (pair string string) "a home with no login file says why"
               ("not_read", "source_unavailable") (account_line accounts);
             let claims = {|{"email":"unused@example.com"}|} in
             let segment text = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet text in
             let id_token = segment {|{"alg":"none"}|} ^ "." ^ segment claims ^ ".fixture-signature" in
             Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600
               (Runtime_verification_codex_home.auth_path ~codex_home:unused) (fun oc ->
                 Printf.fprintf oc {|{"auth_mode":"chatgpt","tokens":{"id_token":%S}}|} id_token);
             let relisted =
               let code, body = request router ~headers:admin_get ~method_:"GET" ~path:unused_path ~body:"" in
               check string "the list answers again" "200" code;
               Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "accounts" |> to_list)
             in
             check (pair string string) "a home's login file names its account"
               ("read", "unused@example.com") (account_line relisted);
             let integration_id =
               match accounts with
               | [ account ] ->
                 (match Yojson.Safe.Util.member "integration_id" account with
                  | `String id -> id
                  | _ -> fail "the unused home names no row its models come from")
               | _ -> fail "one unused home is listed"
             in
             let catalog_model =
               let code, body =
                 request router ~headers:admin_get ~method_:"GET"
                   ~path:("/api/v1/setup/host-accounts/models/" ^ integration_id) ~body:""
               in
               check string "the row's models answer" "200" code;
               match Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "models" |> to_list) with
               | model :: (_ : Yojson.Safe.t list) -> Yojson.Safe.Util.(member "id" model |> to_string)
               | [] -> fail "the catalog suggests no model for the row"
             in
             let post = status ~headers:admin_post "POST" in
             List.iter
               (fun (path, models) ->
                  check string ("a declared home at " ^ path) "409" (post path (home_body ~models "declared"));
                  check string ("no such home at " ^ path) "404" (post path (home_body ~models "missing"));
                  check string ("a body without its fields at " ^ path) "400"
                    (post path {|{"client":"codex"}|}))
               [ check_path, []; add_path, [ catalog_model ]; remove_path, [] ];
             (* The unused home gets past every check of the request and stops
                where its client would be asked: this process has no
                environment to start it in. *)
             check bool "no environment to start a client in" true
               (Option.is_none (Eio_context.get_env_opt ()));
             let answer path body =
               let code, body = request router ~headers:admin_post ~method_:"POST" ~path ~body in
               code, Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "code" |> to_string_option)
             in
             (* A refused addition wrote nothing, so it says so whatever its
                status; a check writes nothing at all and says nothing. *)
             let not_written = Some "runtime_config_not_written" in
             check (pair string (option string)) "checking the unused home" ("503", None)
               (answer check_path (home_body "unused"));
             check (pair string (option string))
               "a model the catalog does not suggest, before the client is asked" ("400", not_written)
               (answer add_path (home_body ~models:[ "no-such-model" ] "unused"));
             check (pair string (option string)) "adding the unused home" ("503", not_written)
               (answer add_path (home_body ~models:[ catalog_model ] "unused"));
             check (pair string (option string)) "a login's addition without its models" ("400", not_written)
               (answer "/api/v1/setup/host-accounts/add" {|{"login_id":"no-such-login"}|});
             check bool "the declared home stays" true (Sys.file_exists declared);
             check bool "the unused home stays" true (Sys.file_exists unused)))))

(* An unused home is added only when its client confirms an account signed
   in there, and a model list the catalog refuses never starts the client. *)
let test_an_unused_home_is_added_only_when_its_client_confirms () =
  with_workspace @@ fun base_path (_ : string) (_ : string) unused ->
  let catalog_model =
    match Llm_provider.Model_catalog.load_default () with
    | Error detail -> failf "the model catalog was not read: %s" detail
    | Ok catalog ->
      (match Runtime_client_models.models Runtime_client_models.Codex catalog with
       | model :: (_ : Runtime_client_models.model list) -> model.Runtime_client_models.id
       | [] -> fail "the catalog suggests no Codex model")
  in
  let asked = ref [] in
  let prepare ?(models = [ catalog_model ]) answer =
    match
      U.prepare_addition ~base_path ~actor:"operator" (home_body ~models "unused")
        ~ask:(fun client ~home ->
          asked := (L.client_dir client, home) :: !asked;
          answer)
    with
    | Ok (home, (_ : Runtime_account_addition.t)) -> "added " ^ home
    | Error (status, (_ : string)) -> Httpun.Status.to_string status
  in
  check string "a model the catalog does not suggest" "400"
    (prepare ~models:[ "no-such-model" ] (Ok true));
  check (list (pair string string)) "is refused before the client is asked" [] !asked;
  check string "the client confirms an account" ("added " ^ unused) (prepare (Ok true));
  check (list (pair string string)) "the client of the home is asked about it"
    [ "codex", unused ] !asked;
  check string "the client confirms none" "409" (prepare (Ok false));
  check string "the client could not be started" "503"
    (prepare (Error (`Service_unavailable, "no environment")))

(* A Claude Code home names its account from the account file in it. The
   server's own API key is never given to a named home, so that file is the
   account the home runs on whatever key the server holds. *)
let test_a_claude_home_names_its_account () =
  with_workspace @@ fun base_path _config _declared _unused ->
  let runtime_root = Common.masc_dir_from_base_path ~base_path in
  let home =
    match Runtime_account_home_folder.make ~runtime_root ~account_id:"claude-unused" ~client:L.Claude_home with
    | Ok home -> home
    | Error detail -> failf "the Claude home was not made: %s" detail
  in
  let line () =
    Yojson.Safe.to_string
      (Runtime_account_email.account_json (Runtime_account_email.read_home L.Claude_home ~account_home:home))
  in
  check string "a home with no account file says why"
    {|{"state":"not_read","cause":"source_unavailable"}|} (line ());
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600
    (Filename.concat home ".claude.json") (fun oc ->
      output_string oc {|{"oauthAccount":{"emailAddress":"claude@example.com"}}|});
  let previous = Sys.getenv_opt "ANTHROPIC_API_KEY" in
  Unix.putenv "ANTHROPIC_API_KEY" "fixture-key";
  Fun.protect
    ~finally:(fun () -> Unix.putenv "ANTHROPIC_API_KEY" (Option.value previous ~default:""))
    (fun () ->
       check string "the account file names the account, whatever key the server holds"
         {|{"state":"read","email":"claude@example.com","plan":[]}|} (line ()))

let test_a_new_account_signs_in_through_an_undeclared_row () =
  Eio_main.run @@ fun (_ : Eio_unix.Stdenv.base) ->
  let config =
    match Runtime_toml.parse_string (runtime_toml ~declared:"/srv/accounts/codex-1") with
    | Ok config -> config
    | Error (_ : Runtime_toml.parse_error list) -> fail "the fixture does not parse"
  in
  List.iter
    (fun (native, expected, name) ->
       match Actions.client_row_of_config config native with
       | None -> failf "no row for %s" name
       | Some integration_id ->
         check bool (name ^ ": not a declared provider") false (String.equal integration_id "codex_acct1");
         (match Actions.login_declaration_of_config config ~integration_id with
          | Ok (client, (_ : string)) -> check bool (name ^ ": its client") true (client = expected)
          | Error error -> failf "%s: %s" name (Actions.error_message error)))
    [ L.Codex_home, Runtime_setup_login_client.Codex, "Codex"
    ; L.Claude_home, Runtime_setup_login_client.Claude, "Claude Code"
    ]

let test_a_home_removed_before_the_lock_is_not_added () =
  let home = Unix.realpath (Filename.temp_dir "unused-account-home" "") in
  Fun.protect ~finally:(fun () -> if Sys.file_exists home then Fs_compat.remove_tree home)
  @@ fun () ->
  let addition =
    match
      Runtime_account_addition.make ~client:Runtime_client_models.Codex ~account_home:home
        ~catalog:[ { Runtime_client_models.id = "gpt-6"
                   ; api_name = "gpt-6"
                   ; reasoning_effort = None
                   ; max_context = 400_000
                   ; supports_image_input = None
                   } ]
        [ "gpt-6" ]
    with
    | Ok addition -> addition
    | Error error -> fail (Runtime_account_addition.error_message error)
  in
  let text = runtime_toml ~declared:"/srv/accounts/codex-1" in
  let answer () =
    match A.append_present ~account_home:home addition text with
    | Ok (_ : string) -> "appended"
    | Error (status, (_ : string)) -> Httpun.Status.to_string status
  in
  check string "a home on disk" "appended" (answer ());
  Fs_compat.remove_tree home;
  check string "a home removed meanwhile" "409" (answer ())

let () =
  run "server_setup_unused_accounts"
    [ ( "remove"
      , [ test_case "an unused home goes, and its references with it" `Quick
            test_an_unused_home_goes_and_its_references_with_it
        ; test_case "a declared or unknown home stays" `Quick test_a_declared_or_unknown_home_stays
        ; test_case "a home a provider runs on without naming it stays" `Quick
            test_a_home_a_provider_runs_on_without_naming_it_stays
        ; test_case "a home a login runs on stays" `Quick test_a_home_a_login_runs_on_stays
        ] )
    ; ( "routes"
      , [ test_case "the routes answer the operator" `Quick test_the_routes_answer_the_operator
        ; test_case "a Claude Code home names its account" `Quick test_a_claude_home_names_its_account
        ; test_case "a new account signs in through an undeclared row" `Quick
            test_a_new_account_signs_in_through_an_undeclared_row
        ] )
    ; ( "sign-in"
      , [ test_case "an unused home is added only when its client confirms" `Quick
            test_an_unused_home_is_added_only_when_its_client_confirms
        ] )
    ; ( "add"
      , [ test_case "a home removed before the lock is not added" `Quick
            test_a_home_removed_before_the_lock_is_not_added
        ] )
    ]
