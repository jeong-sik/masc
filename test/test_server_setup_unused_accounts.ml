(* The operator's account homes no provider declares. The list names only those,
   each with the account its login file names. Removing one: only an
   unused home goes, never one a login is running on, runtime.toml is not
   written, and the setup registry forgets the home. *)

open Alcotest
open Masc
module U = Server_setup_unused_accounts.For_testing
module L = Runtime_account_home_layout
module Email = Runtime_account_email
module Session = Runtime_setup_login_session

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

let test_only_unused_homes_are_listed () =
  with_workspace @@ fun base_path _config _declared unused ->
  let listed () =
    match U.listed ~base_path with
    | Error (_, message) -> fail message
    | Ok json ->
      Yojson.Safe.Util.(
        member "accounts" json |> to_list
        |> List.map (fun home ->
             ( to_string (member "client" home) ^ "/" ^ to_string (member "account_id" home)
             , Yojson.Safe.to_string (member "account" home) )))
  in
  check (list (pair string string)) "a home with no login file names nobody"
    [ "codex/unused", {|{"state":"not_read"}|} ] (listed ());
  let segment text = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet text in
  let id_token =
    segment {|{"alg":"none"}|} ^ "." ^ segment {|{"email":"unused@example.com"}|} ^ ".signature"
  in
  Out_channel.with_open_bin (Runtime_verification_codex_home.auth_path ~codex_home:unused) (fun oc ->
    Printf.fprintf oc {|{"auth_mode":"chatgpt","tokens":{"id_token":%S}}|} id_token);
  check (list (pair string string)) "its login file names who is signed in"
    [ "codex/unused", {|{"state":"read","email":"unused@example.com"}|} ] (listed ())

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
  let named () =
    Email.read_home L.Claude_home ~account_home:home
    |> Result.map (fun (account : Email.account) -> Email.to_string account.email)
    |> Result.map_error Email.missing_to_string
  in
  check (result string string) "a home with no account file says why"
    (Error (Email.missing_to_string Source_unavailable)) (named ());
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600
    (Filename.concat home ".claude.json") (fun oc ->
      output_string oc {|{"oauthAccount":{"emailAddress":"claude@example.com"}}|});
  let previous = Sys.getenv_opt "ANTHROPIC_API_KEY" in
  Unix.putenv "ANTHROPIC_API_KEY" "fixture-key";
  Fun.protect
    ~finally:(fun () -> Unix.putenv "ANTHROPIC_API_KEY" (Option.value previous ~default:""))
    (fun () ->
       check (result string string) "the account file names the account, whatever key the server holds"
         (Ok "claude@example.com") (named ()))

let () =
  run "server_setup_unused_accounts"
    [ ( "list"
      , [ test_case "only unused homes are listed" `Quick test_only_unused_homes_are_listed ] )
    ; ( "remove"
      , [ test_case "an unused home goes, and its references with it" `Quick
            test_an_unused_home_goes_and_its_references_with_it
        ; test_case "a declared or unknown home stays" `Quick test_a_declared_or_unknown_home_stays
        ; test_case "a home a provider runs on without naming it stays" `Quick
            test_a_home_a_provider_runs_on_without_naming_it_stays
        ; test_case "a home a login runs on stays" `Quick test_a_home_a_login_runs_on_stays
        ] )
    ; ( "account"
      , [ test_case "a Claude Code home names its account" `Quick test_a_claude_home_names_its_account
        ] )
    ]
