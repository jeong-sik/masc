open Alcotest
open Masc
module Accounts = Runtime_setup_accounts

let get = function Ok value -> value | Error error -> fail (Accounts.error_message error)
let write path contents = Auth.save_private_text_file path contents
let fixture f =
  let directory = Filename.temp_file "setup-account-reference" "" in
  Unix.unlink directory; Unix.mkdir directory 0o700;
  let previous = Sys.getenv_opt "XDG_CONFIG_HOME" in
  Fun.protect ~finally:(fun () ->
    Unix.putenv "XDG_CONFIG_HOME" (Option.value previous ~default:"");
    Fs_compat.remove_tree directory) (fun () ->
      Unix.putenv "XDG_CONFIG_HOME" directory;
      let workspace = Filename.concat directory "workspace" in
      Unix.mkdir workspace 0o700;
      Eio_main.run (fun _ -> f directory workspace))

let native_home_scope () = fixture (fun directory workspace ->
  let account_home = Filename.concat directory "selected-home" in
  Unix.mkdir account_home 0o700;
  let reference = Accounts.register_home ~workspace ~integration_id:"claude-code"
    ~cli_path:"claude" ~account_home |> get in
  let retried = Accounts.register_home ~workspace ~integration_id:"claude-code"
    ~cli_path:"claude" ~account_home |> get in
  check string "refresh and abandoned retry reuse one reference"
    (Accounts.reference_to_string reference) (Accounts.reference_to_string retried);
  (match Accounts.resolve ~workspace ~integration_id:"claude-code" ~cli_path:"claude" reference |> get with
   | Native_home selected -> check string "explicit selected home retained" account_home selected.account_home);
  (match Accounts.resolve ~workspace ~integration_id:"codex" ~cli_path:"claude" reference with
   | Error Scope_mismatch -> () | _ -> fail "cross-client home reference accepted");
  check (list string) "reference does not write authentication or settings" []
    (Sys.readdir account_home |> Array.to_list);
  let other = Accounts.register_home ~workspace ~integration_id:"codex"
    ~cli_path:"codex" ~account_home |> get in
  check bool "different scopes retain independent references" false
    (Accounts.reference_to_string reference = Accounts.reference_to_string other);
  check bool "another selection leaves the original usable" true
    (Result.is_ok (Accounts.resolve ~workspace ~integration_id:"claude-code" ~cli_path:"claude" reference));
  check bool "registration preserves the selected account" true (Sys.is_directory account_home))

let native_home_revalidated () = fixture (fun directory workspace ->
  let account_home = Filename.concat directory "selected-home" in
  Unix.mkdir account_home 0o700;
  let reference = Accounts.register_home ~workspace ~integration_id:"claude-code"
    ~cli_path:"claude" ~account_home |> get in
  let resolve () = Accounts.resolve ~workspace ~integration_id:"claude-code"
    ~cli_path:"claude" reference in
  Unix.rmdir account_home;
  check bool "deleted account cannot resolve" true (Result.is_error (resolve ()));
  write account_home "replacement file";
  check bool "file replacement cannot resolve" true (Result.is_error (resolve ()));
  Unix.unlink account_home;
  Unix.symlink "/" account_home;
  if (Unix.stat "/").st_uid <> Unix.geteuid () then
    check bool "foreign-owned symlink target cannot resolve" true (Result.is_error (resolve ()));
  Unix.unlink account_home;
  Unix.mkdir account_home 0o700;
  check bool "owned directory remains usable" true (Result.is_ok (resolve ())))

module Email = Runtime_account_email

let email_of = function
  | Ok email -> Email.to_string email
  | Error missing -> fail (Email.missing_to_string missing)
let missing = function
  | Ok email -> fail ("unexpected email " ^ Email.to_string email)
  | Error missing -> missing
let id_token claims =
  let segment text = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet text in
  segment {|{"alg":"none"}|} ^ "." ^ segment claims ^ ".fixture-signature"

let account_email read = Result.map (fun (account : Email.account) -> account.email) read
let read_email source = account_email (Email.read_account source)

(* Each client's own login file shape, written as the client writes it.
   Synthetic values only. *)
let client_login_files () = fixture (fun directory _ ->
  let in_home client file bytes =
    let account_home = Filename.temp_dir ~temp_dir:directory "login" "" in
    write (Filename.concat account_home file) bytes;
    account_email (Email.read_home client ~account_home) in
  let codex_auth = in_home Runtime_account_home_layout.Codex_home "auth.json" in
  let claude_account = in_home Runtime_account_home_layout.Claude_home ".claude.json" in
  check string "Codex auth.json OpenID email" "codex@example.com"
    (email_of (codex_auth (Printf.sprintf {|{"auth_mode":"chatgpt","tokens":{"id_token":%S,"access_token":"a"}}|}
       (id_token {|{"sub":"s","email":"codex@example.com"}|}))));
  check bool "Codex API-key login reports no email" true
    (missing (codex_auth {|{"auth_mode":"apikey","OPENAI_API_KEY":"k","tokens":null}|}) = Email.Not_reported);
  check string "Claude Code account file email" "claude@example.com"
    (email_of (claude_account {|{"userID":"u","oauthAccount":{"accountUuid":"a","emailAddress":"claude@example.com"}}|}));
  check bool "Claude Code without an OAuth account reports no email" true
    (missing (claude_account {|{"userID":"u"}|}) = Email.Not_reported);
  check string "Antigravity OAuth OpenID email" "google@example.com"
    (email_of (Email.of_google_oauth (Printf.sprintf {|{"token":{"access_token":"a"},"auth_method":"oauth","id_token":%S}|}
       (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"google@example.com"}|}))));
  check string "Antigravity agy 1.5 recorded email" "google@example.com"
    (email_of (Email.of_google_oauth
       {|{"auth_method":"consumer","id_token_email":"google@example.com","token":{"access_token":"a"}}|}));
  check bool "an Antigravity file in both shapes is not guessed" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token_email":"a@example.com","id_token":%S}|}
       (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"b@example.com"}|})))
     = Email.Source_unrecognized);
  check bool "an Antigravity login that selects no account shows no email" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token":%S}|}
       (id_token {|{"iss":"https://unknown.invalid","sub":"s","email":"google@example.com"}|})))
     = Email.Source_unrecognized);
  check bool "an Antigravity login naming no account reports no email" true
    (missing (Email.of_google_oauth {|{"auth_method":"consumer","token":{"access_token":"a"}}|})
     = Email.Not_reported);
  check bool "an agy 1.2 login without an email claim reports none" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token":%S}|}
       (id_token {|{"iss":"https://accounts.google.com","sub":"s"}|})))
     = Email.Not_reported);
  check bool "an agy 1.2 email claim given twice is not guessed" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token":%S}|}
       (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"a@example.com","email":"b@example.com"}|})))
     = Email.Source_unrecognized);
  check bool "an agy 1.2 email claim that is not email text" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token":%S}|}
       (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"a b@example.com"}|})))
     = Email.Invalid_email);
  check bool "an agy 1.5 recorded email that is not email text" true
    (missing (Email.of_google_oauth {|{"id_token_email":"a b@example.com"}|}) = Email.Invalid_email);
  check bool "an agy 1.5 recorded email that is not a string" true
    (missing (Email.of_google_oauth {|{"id_token_email":1}|}) = Email.Source_unrecognized);
  check bool "an Antigravity login that is not a JSON object is unrecognized" true
    (missing (Email.of_google_oauth "[]") = Email.Source_unrecognized);
  check bool "an Antigravity account key given twice is not guessed" true
    (missing (Email.of_google_oauth {|{"id_token_email":"a@example.com","id_token_email":"b@example.com"}|})
     = Email.Source_unrecognized);
  check bool "an agy 1.2 token whose claims are not base64url is unrecognized" true
    (missing (Email.of_google_oauth {|{"id_token":"h.!!!.s"}|}) = Email.Source_unrecognized);
  check bool "an agy 1.2 token whose claims are not an object is unrecognized" true
    (missing (Email.of_google_oauth (Printf.sprintf {|{"id_token":%S}|} (id_token "[]")))
     = Email.Source_unrecognized);
  check bool "a key given twice is not guessed" true
    (missing (claude_account {|{"oauthAccount":{"emailAddress":"a@example.com","emailAddress":"b@example.com"}}|})
     = Email.Source_unrecognized);
  check bool "control characters are not displayable email" true
    (missing (claude_account "{\"oauthAccount\":{\"emailAddress\":\"a@example.com\\u001b[2J\"}}") = Email.Invalid_email);
  check bool "a token that is not three segments is unrecognized" true
    (missing (Email.of_google_oauth {|{"id_token":"not-a-token"}|}) = Email.Source_unrecognized);
  check bool "unparseable bytes are unrecognized" true (missing (claude_account "{") = Email.Source_unrecognized))

(* Two homes can hold one login, and then they spend one limit. The ids of the
   login say so. An email does not: a person has it in each workspace. *)
let one_login_in_two_homes () = fixture (fun directory _ ->
  let login client name file contents =
    let account_home = Filename.concat directory name in
    Unix.mkdir account_home 0o700;
    write (Filename.concat account_home file) contents;
    match Email.read_home client ~account_home with
    | Ok { login; _ } -> login
    | Error missing -> fail (name ^ ": " ^ Email.missing_to_string missing) in
  let codex name ids =
    login Runtime_account_home_layout.Codex_home name "auth.json"
      (Printf.sprintf {|{"auth_mode":"chatgpt","tokens":{"id_token":%S}}|}
         (id_token (Printf.sprintf
            {|{"email":"one@example.com","https://api.openai.com/auth":{%s}}|} ids))) in
  let claude name ids =
    login Runtime_account_home_layout.Claude_home name ".claude.json"
      (Printf.sprintf {|{"oauthAccount":{"emailAddress":"one@example.com",%s}}|} ids) in
  let same left right = match left, right with
    | Some left, Some right -> Email.same_login left right
    | None, _ | _, None -> false in
  let work = codex "codex-work" {|"chatgpt_account_id":"w","chatgpt_user_id":"u"|} in
  check bool "one person of one workspace, signed in twice" true
    (same work (codex "codex-copy" {|"chatgpt_account_id":"w","chatgpt_user_id":"u"|}));
  check bool "the same person in another workspace" false
    (same work (codex "codex-home" {|"chatgpt_account_id":"h","chatgpt_user_id":"u"|}));
  check bool "another person of the workspace" false
    (same work (codex "codex-other" {|"chatgpt_account_id":"w","chatgpt_user_id":"v"|}));
  check bool "a login that names half of it tells nothing" true
    (Option.is_none (codex "codex-half" {|"chatgpt_account_id":"w"|}));
  let person = claude "claude-one" {|"organizationUuid":"w","accountUuid":"u"|} in
  check bool "Claude Code signed in twice" true
    (same person (claude "claude-two" {|"organizationUuid":"w","accountUuid":"u"|}));
  check bool "ids of two clients are never one login" false (same work person))

let inventory_config ~account_home ~oauth_file =
  match Runtime_toml.parse_string (Printf.sprintf {|
[runtime]
default = "main"

[providers.stub-http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.claude-selected]
protocol = "claude-code"
command = "/usr/bin/true"
account-home = %S

[providers.claude-inherited]
protocol = "claude-code"
command = "/usr/bin/true"

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
args = ["acp"]
credentials = { type = "file", path = %S }

[runtime.orders.main]
steps = [{ service = "stub-http", model = "gpt-5.4" }]

[runtime.orders.claude-selected]
steps = [{ service = "claude-code", model = "claude-sonnet-5", accounts = ["claude-selected"] }]

[runtime.orders.claude-inherited]
steps = [{ service = "claude-code", model = "claude-sonnet-5", accounts = ["claude-inherited"] }]

[runtime.orders.gemini]
steps = [{ service = "antigravity", model = "gemini" }]

[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = false

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.antigravity.models.gemini]
max-context = 128000
|} account_home oauth_file) with
  | Ok config -> config
  | Error errors ->
    fail (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))

let inventory_rows config =
  match Email.inventory_json config with
  | `List rows -> List.map (fun row -> match row with
      | `Assoc fields -> (match List.assoc_opt "integration_id" fields with
        | Some (`String id) -> id, Yojson.Safe.to_string row
        | _ -> fail "row without integration_id")
      | _ -> fail "row is not an object") rows |> List.sort compare
  | _ -> fail "account emails are not a list"

let with_env bindings f =
  let set name = function Some value -> Unix.putenv name value | None -> Unix.unsetenv name in
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  Fun.protect ~finally:(fun () -> List.iter (fun (name, value) -> set name value) previous)
    (fun () -> List.iter (fun (name, value) -> set name value) bindings; f ())

(* Each account's email is read from its client's login file when the
   inventory is built, inherited homes included, so a sign-in made after setup
   shows at once. Synthetic values only. A test executable may not write under
   HOME, so every file is written while the real HOME is set, and the fixture
   HOME is set only around the reads. *)
let live_login_emails () = fixture (fun directory _ ->
  let home = Filename.concat directory "home" in
  let account_home = Filename.concat directory "claude-home" in
  let elsewhere = Filename.concat directory "elsewhere" in
  List.iter (fun path -> Unix.mkdir path 0o700) [home; account_home; elsewhere];
  let oauth_file = Filename.concat directory "agy-oauth.json" in
  let config = inventory_config ~account_home ~oauth_file in
  let inherited id api_format = match Runtime_schema.provider_of_id config "claude-inherited" with
    | Some provider -> { provider with Runtime_schema.id; api_format }
    | None -> fail "claude-inherited is declared" in
  let config = { config with Runtime_schema.providers = config.providers @
    [ inherited "codex-inherited" Runtime_schema.Codex_app_server_runtime ] } in
  let write_in parent relative contents =
    let path = List.fold_left Filename.concat parent relative in
    Fs_compat.mkdir_p (Filename.dirname path);
    write path contents in
  let claude address = Printf.sprintf {|{"oauthAccount":{"emailAddress":%S}}|} address in
  let codex address = Printf.sprintf {|{"auth_mode":"chatgpt","tokens":{"id_token":%S}}|}
      (id_token (Printf.sprintf {|{"sub":"s","email":%S}|} address)) in
  let row id state = id, Printf.sprintf {|{"integration_id":%S,%s}|} id state in
  (* A read row carries the plan labels beside the email. No login file here
     names a plan, so every read row carries an empty list. *)
  let read id address = row id (Printf.sprintf {|"state":"read","email":%S,"plan":[]|} address) in
  let unavailable id = row id {|"state":"not_read","cause":"source_unavailable"|} in
  (* The environment around every read holds none of the credentials Claude
     Code uses before its /login account, unless a check names one. *)
  let rows_under env =
    let unset =
      List.filter_map
        (fun name -> if List.mem_assoc name env then None else Some (name, None))
        Runtime_claude_code.environment_credential_names in
    with_env (env @ unset) (fun () -> inventory_rows config) in
  let inherited_env = ["HOME", Some home; "CODEX_HOME", None; "CLAUDE_CONFIG_DIR", None] in
  check (list (pair string string)) "a missing login file says so for every account, HTTP providers have none"
    [ unavailable "agy"; unavailable "claude-inherited"; unavailable "claude-selected";
      unavailable "codex-inherited" ]
    (rows_under inherited_env);
  write oauth_file (Printf.sprintf {|{"token":{"access_token":"a"},"id_token":%S}|}
    (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"google@example.com"}|}));
  write_in account_home [".claude.json"] (claude "selected@example.com");
  (* Claude Code keeps the inherited account in HOME/.claude.json. The
     HOME/.claude directory is its config directory, and a .claude.json there
     is not it. *)
  write_in home [".claude.json"] (claude "inherited@example.com");
  write_in home [".claude"; ".claude.json"] (claude "config-dir@example.com");
  write_in home [".codex"; "auth.json"] (codex "codex-default@example.com");
  check (list (pair string string)) "each account's own login file names it"
    [ read "agy" "google@example.com"; read "claude-inherited" "inherited@example.com";
      read "claude-selected" "selected@example.com"; read "codex-inherited" "codex-default@example.com" ]
    (rows_under inherited_env);
  write_in account_home [".claude.json"] (claude "relogin@example.com");
  check (option string) "a sign-in made outside setup shows at once"
    (Some (snd (read "claude-selected" "relogin@example.com")))
    (List.assoc_opt "claude-selected" (rows_under inherited_env));
  let environment_credential = snd (row "claude-inherited" {|"state":"not_read","cause":"environment_credential"|}) in
  check (list (option string)) "an inherited API key is not the login file's account; a selected home never gets it"
    [ Some environment_credential; Some (snd (read "claude-selected" "relogin@example.com")) ]
    (let rows = rows_under (inherited_env @ ["ANTHROPIC_API_KEY", Some "fixture-key"]) in
     [ List.assoc_opt "claude-inherited" rows; List.assoc_opt "claude-selected" rows ]);
  (* Claude Code reads a provider switch as on only for 1, true, yes or on. *)
  List.iter (fun (name, extra, expected) ->
    check (option string) name (Some expected)
      (List.assoc_opt "claude-inherited" (rows_under (inherited_env @ extra))))
    [ "a switch set to 0 is off", ["CLAUDE_CODE_USE_BEDROCK", Some "0"], snd (read "claude-inherited" "inherited@example.com");
      "a switch set to True is on", ["CLAUDE_CODE_USE_VERTEX", Some " True "], environment_credential;
      "an empty API key is no credential", ["ANTHROPIC_API_KEY", Some ""], snd (read "claude-inherited" "inherited@example.com") ];
  (* A FIFO where the login file should be is not opened: opening it would
     block the reading thread until something wrote to it. *)
  let selected_file = Filename.concat account_home ".claude.json" in
  Unix.unlink selected_file;
  Unix.mkfifo selected_file 0o600;
  check (option string) "a login file that is not a regular file is unavailable"
    (Some (snd (unavailable "claude-selected")))
    (List.assoc_opt "claude-selected" (rows_under inherited_env));
  Unix.unlink selected_file;
  write_in elsewhere [".claude.json"] (claude "claude-dir@example.com");
  write_in elsewhere ["auth.json"] (codex "codex-dir@example.com");
  let rows = rows_under ["HOME", Some home; "CODEX_HOME", Some elsewhere; "CLAUDE_CONFIG_DIR", Some elsewhere] in
  check (list (option string)) "an inherited CLAUDE_CONFIG_DIR or CODEX_HOME is where the client looks"
    [ Some (snd (read "claude-inherited" "claude-dir@example.com"));
      Some (snd (read "codex-inherited" "codex-dir@example.com")) ]
    [ List.assoc_opt "claude-inherited" rows; List.assoc_opt "codex-inherited" rows ];
  (* Claude Code reads the legacy .config.json in its config directory while it
     exists. *)
  write_in elsewhere [".config.json"] (claude "legacy@example.com");
  check (option string) "a legacy config file comes first"
    (Some (snd (read "claude-inherited" "legacy@example.com")))
    (List.assoc_opt "claude-inherited"
       (rows_under ["HOME", Some home; "CODEX_HOME", None; "CLAUDE_CONFIG_DIR", Some elsewhere]));
  let rows = rows_under ["HOME", Some home; "CODEX_HOME", None; "CLAUDE_CONFIG_DIR", Some "";
                         "XDG_CONFIG_HOME", None] in
  check (list (option string)) "an empty CLAUDE_CONFIG_DIR is unset"
    [ Some (snd (read "claude-inherited" "inherited@example.com")) ]
    [ List.assoc_opt "claude-inherited" rows ])

let email_batch_provider ~home id =
  let config = inventory_config ~account_home:home ~oauth_file:(Filename.concat home "oauth.json") in
  match Runtime_schema.provider_of_id config "claude-selected" with
  | Some provider -> {provider with Runtime_schema.id}
  | None -> fail "selected account missing"

let email_batch_addresses observations =
  List.map (fun (observation : _ Email.observation) -> observation.integration_id, email_of observation.email) observations

let plan_labels_ride_with_the_email () = fixture (fun directory _ ->
  let claude_home = Filename.concat directory "claude-plan" in
  let codex_home = Filename.concat directory "codex-plan" in
  List.iter (fun home -> Unix.mkdir home 0o700) [claude_home;codex_home];
  let claude_path = Filename.concat claude_home ".claude.json" in
  let write_codex_claims claims =
    write (Runtime_verification_codex_home.auth_path ~codex_home)
      (Printf.sprintf {|{"tokens":{"id_token":%S}}|} (id_token claims)) in
  write claude_path
    {|{"oauthAccount":{"emailAddress":"claude@example.com","organizationType":"claude_team","organizationRateLimitTier":"org_tier","userRateLimitTier":"user_tier"}}|};
  write_codex_claims {|{"email":"codex@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"team"}}|};
  let claude = email_batch_provider ~home:claude_home "claude" in
  let codex = {(email_batch_provider ~home:codex_home "codex") with Runtime_schema.api_format=Codex_app_server_runtime} in
  let account_of = function
    | `Assoc fields ->
      (match List.assoc_opt "state" fields, List.assoc_opt "email" fields, List.assoc_opt "plan" fields with
       | Some (`String "read"), Some (`String email), Some (`List labels) ->
         email, List.map (function `String label -> label | _ -> fail "plan label is not text") labels
       | _ -> fail "expected a read account with an email and plan list")
    | _ -> fail "row is not an object" in
  let check_accounts claude_plan codex_plan =
    match Email.providers_json [claude;codex] with
    | `List [claude_row;codex_row] ->
      check (pair string (list string)) "Claude account"
        ("claude@example.com", claude_plan) (account_of claude_row);
      check (pair string (list string)) "Codex account"
        ("codex@example.com", codex_plan) (account_of codex_row)
    | _ -> fail "expected two account rows" in
  check_accounts ["claude_team";"org_tier";"user_tier"] ["team"];
  write claude_path
    {|{"oauthAccount":{"emailAddress":"claude@example.com","organizationType":false,"organizationRateLimitTier":"org_tier"}}|};
  write_codex_claims {|{"email":"codex@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":17}}|};
  check_accounts ["org_tier"] [])

let shared_login_observation_and_rotation () = fixture (fun directory _ ->
  let home = Filename.concat directory "shared-login" in
  Unix.mkdir home 0o700;
  let path = Filename.concat home ".claude.json" in
  let login email = Printf.sprintf {|{"oauthAccount":{"emailAddress":%S}}|} email in
  write path (login "before@example.com");
  let providers = List.map (email_batch_provider ~home) ["first";"second"] in
  let calls = ref 0 in
  let read source =
    incr calls;
    let observed = read_email source in
    write path (login "after@example.com");
    observed in
  let observations = Email.observe_providers ~read providers in
  check int "one selected login read in a shared response" 1 !calls;
  check (list (pair string string)) "aliases keep separate rows from the same observation"
    ["first","before@example.com";"second","before@example.com"] (email_batch_addresses observations);
  let observations = Email.observe_providers ~read providers in
  check int "next response rereads the selected source" 2 !calls;
  check (list (pair string string)) "rotation is visible on the next observation"
    ["first","after@example.com";"second","after@example.com"] (email_batch_addresses observations);
  match Email.providers_json providers with
  | `List rows -> check int "public inventory keeps both integration rows" 2 (List.length rows)
  | _ -> fail "public inventory is not a row list")

let failed_login_sharing_and_independent_sources () = fixture (fun directory _ ->
  let home = Filename.concat directory "malformed-login" in
  let other = Filename.concat directory "unavailable-login" in
  List.iter (fun path -> Unix.mkdir path 0o700) [home;other];
  write (Filename.concat home ".claude.json") "{";
  let first = email_batch_provider ~home "first" in
  let second = {first with Runtime_schema.id="second"} in
  let unavailable = {first with Runtime_schema.id="unavailable"; account_home=Some other} in
  let inherited = {first with Runtime_schema.id="inherited"; account_home=None} in
  let http = {first with Runtime_schema.id="http"; api_format=Messages_api; credentials=None} in
  with_env ["ANTHROPIC_API_KEY",Some "synthetic-env-credential"] (fun () ->
    let calls = ref 0 in
    let read source = incr calls; read_email source in
    let observations = Email.observe_providers ~read [first;second;unavailable;inherited;http] in
    let gap id = match List.find_opt (fun (row : _ Email.observation) -> row.integration_id=id) observations with
      | Some row -> missing row.email | None -> fail (id ^ " missing from observations") in
    check int "failed shared file and another file remain two observations" 2 !calls;
    check int "environment refusal remains a row, HTTP has no account row" 4 (List.length observations);
    check bool "malformed shared source remains unavailable for both aliases" true
      (gap "first" = Email.Source_unrecognized && gap "second" = Email.Source_unrecognized);
    check bool "another unavailable source does not become the shared error" true
      (gap "unavailable" = Email.Source_unavailable);
    check bool "environment credential bypasses login-file reader" true
      (gap "inherited" = Email.Environment_credential);
    write (Filename.concat home ".claude.json") {|{"oauthAccount":{"emailAddress":"recovered@example.com"}}|};
    let recovered = Email.observe_providers ~read [first;second] in
    check int "failed observation is not sticky across responses" 3 !calls;
    check (list (pair string string)) "both aliases observe the repaired source"
      ["first","recovered@example.com";"second","recovered@example.com"] (email_batch_addresses recovered)))

let same_path_client_interpretations_remain_separate () = fixture (fun directory _ ->
  let home = Filename.concat directory "dual-format-login" in
  Unix.mkdir home 0o700;
  let path = Runtime_verification_codex_home.auth_path ~codex_home:home in
  write path (Printf.sprintf {|{"tokens":{"id_token":%S},"id_token":%S}|}
    (id_token {|{"email":"codex@example.com"}|})
    (id_token {|{"iss":"https://accounts.google.com","sub":"s","email":"google@example.com"}|}));
  let base = email_batch_provider ~home "codex" in
  let codex = {base with Runtime_schema.api_format=Codex_app_server_runtime} in
  let google = {base with Runtime_schema.id="google"; api_format=Acp_runtime;
    credentials=Some (File path); account_home=None} in
  let calls = ref 0 in
  let observations = Email.observe_providers ~read:(fun source -> incr calls; read_email source) [codex;google] in
  check int "equal path with different client formats has two source observations" 2 !calls;
  check (list (pair string string)) "each client interprets its own declared login format"
    ["codex","codex@example.com";"google","google@example.com"] (email_batch_addresses observations))

let inherited_login_selection_is_frozen_before_reads () = fixture (fun directory _ ->
  let first_home = Filename.concat directory "first-codex" in
  let next_home = Filename.concat directory "next-codex" in
  List.iter (fun home -> Unix.mkdir home 0o700) [first_home;next_home];
  let login home email = write (Runtime_verification_codex_home.auth_path ~codex_home:home)
    (Printf.sprintf {|{"tokens":{"id_token":%S}}|} (id_token (Printf.sprintf {|{"email":%S}|} email))) in
  login first_home "first@example.com"; login next_home "next@example.com";
  let base = email_batch_provider ~home:first_home "first" in
  let first = {base with Runtime_schema.api_format=Codex_app_server_runtime; account_home=None} in
  let second = {first with Runtime_schema.id="second"} in
  with_env ["CODEX_HOME",Some first_home] (fun () ->
    let calls = ref 0 in
    let read source = incr calls; let result = read_email source in
      Unix.putenv "CODEX_HOME" next_home; result in
    let observations = Email.observe_providers ~read [first;second] in
    check int "source selections are frozen before the first read effect" 1 !calls;
    check (list (pair string string)) "one response cannot switch an alias midway"
      ["first","first@example.com";"second","first@example.com"] (email_batch_addresses observations);
    let next = Email.observe_providers ~read [first;second] in
    check int "new response resolves the new inherited home" 2 !calls;
    check (list (pair string string)) "new selection is not cached process-wide"
      ["first","next@example.com";"second","next@example.com"] (email_batch_addresses next)))

let cancelled_login_observation_never_retries () = fixture (fun directory _ ->
  let provider = email_batch_provider ~home:directory "first" in
  let alias = {provider with Runtime_schema.id="second"} in
  let calls = ref 0 in
  let exception Observation_cancelled in
  (match Email.observe_providers ~read:(fun _ -> incr calls;
      raise (Eio.Cancel.Cancelled Observation_cancelled)) [provider;alias] with
   | _ -> fail "cancelled source became inventory rows"
   | exception Eio.Cancel.Cancelled Observation_cancelled -> ());
  check int "cancellation cannot retry the reader for an alias" 1 !calls)

let settled_login_cache_hit_and_invalidation () = fixture (fun directory _ ->
  let home = Filename.concat directory "settled-login" in
  Unix.mkdir home 0o700;
  let path = Filename.concat home ".claude.json" in
  let claude address = Printf.sprintf {|{"oauthAccount":{"emailAddress":%S}}|} address in
  write path (claude "settled@example.com");
  let provider = email_batch_provider ~home "claude-settled" in
  Unix.sleepf 0.07;
  let read_single_account () =
    match Email.observe_providers ~read:Email.read_account [ provider ] with
    | [ obs ] -> obs.email
    | rows -> fail (Printf.sprintf "expected one observation, got %d" (List.length rows))
  in
  let a1 =
    match read_single_account () with
    | Ok acct -> acct
    | Error m -> fail ("first settled read failed: " ^ Email.missing_to_string m)
  in
  let a2 =
    match read_single_account () with
    | Ok acct -> acct
    | Error m -> fail ("second settled read failed: " ^ Email.missing_to_string m)
  in
  check bool "settled read_account reuses cached account record" true (a1 == a2);
  check string "cached email preserved" "settled@example.com" (Email.to_string a1.email);
  write path (claude "rotated@example.com");
  (match read_single_account () with
   | Ok acct ->
     check bool "rotation invalidates cached account" false (a1 == acct);
     check string "rotated email visible immediately" "rotated@example.com"
       (Email.to_string acct.email)
   | Error m -> fail ("read after rotation failed: " ^ Email.missing_to_string m));
  Unix.sleepf 0.07;
  ignore (read_single_account ());
  write path "{";
  check bool "malformed file invalidates settled cache" true
    (match read_single_account () with
     | Error Email.Source_unrecognized -> true
     | Ok _ | Error (Email.Source_unavailable | Email.Not_reported | Email.Invalid_email | Email.Environment_credential) -> false);
  write path (claude "repaired@example.com");
  (match read_single_account () with
   | Ok acct ->
     check string "repaired file is not hidden by prior error" "repaired@example.com"
       (Email.to_string acct.email)
   | Error m -> fail ("read after repair failed: " ^ Email.missing_to_string m)))

let () = run "setup account references" ["private account",[
  test_case "plan labels ride with the email" `Quick plan_labels_ride_with_the_email;
  test_case "shared login observation and later rotation" `Quick shared_login_observation_and_rotation;
  test_case "failed source sharing keeps independent sources" `Quick failed_login_sharing_and_independent_sources;
  test_case "same path keeps client interpretations separate" `Quick same_path_client_interpretations_remain_separate;
  test_case "inherited login sources freeze before read effects" `Quick inherited_login_selection_is_frozen_before_reads;
  test_case "cancelled source observation never retries an alias" `Quick cancelled_login_observation_never_retries;
  test_case "native home revalidated on resolution" `Quick native_home_revalidated;
  test_case "native home scoped reference" `Quick native_home_scope;
  test_case "client login files report the account email" `Quick client_login_files;
  test_case "two homes of one login are told apart from two logins" `Quick one_login_in_two_homes;
  test_case "setup inventory reads every account's login file" `Quick live_login_emails;
  test_case "settled login file cache hits and invalidates on rotation or error" `Quick
    settled_login_cache_hit_and_invalidation]]
