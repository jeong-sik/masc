(* keeper_identity_link: what a Keeper can say in a conversation when asked
   to connect a service. It attaches nothing; these cases hold the list, the
   state of one service, and the dashboard link it hands out. *)

open Masc

let keeper = "vin"
let public_base screen = Some ("https://masc.test" ^ Dashboard_link.path screen)

let rec mkdir_p path =
  if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755
  end

let with_workspace f =
  let base_path = Filename.temp_dir "masc-identity-link-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    f (Workspace.default_config base_path))

let call ?(dashboard_url = public_base) config args =
  Keeper_identity_link.handle ~config ~keeper_name:keeper ~dashboard_url ~args

let data (result : Keeper_tool_execution.t) =
  match result.Keeper_tool_execution.disposition, result.Keeper_tool_execution.data with
  | Tool_result.Completed (), Some (`Assoc fields) -> fields
  | _ -> Alcotest.failf "expected a completed call, got %s" result.Keeper_tool_execution.raw_output

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> value
  | None -> Alcotest.failf "no field %s" name

let string_field name fields =
  match field name fields with
  | `String value -> value
  | _ -> Alcotest.failf "field %s is not a string" name

let ids_in name fields =
  match field name fields with
  | `List entries ->
    List.map
      (function
        | `Assoc entry -> string_field "provider" entry
        | _ -> Alcotest.failf "an entry of %s is not an object" name)
      entries
  | _ -> Alcotest.failf "field %s is not a list" name

let declared_ids () =
  List.filter_map
    (function
      | Keeper_oauth_declarations.Declared provider -> Some provider.Keeper_oauth_provider.id
      | Keeper_oauth_declarations.Unreadable _ -> None)
    (Keeper_oauth_declarations.all ())

let contains_text ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

let refused_as_caller_error result =
  match result.Keeper_tool_execution.disposition with
  | Tool_result.Failed Tool_result.Policy_rejection -> ()
  | _ -> Alcotest.failf "expected a Policy_rejection, got %s" result.Keeper_tool_execution.raw_output

let test_lists_every_declared_service () =
  with_workspace @@ fun config ->
  let fields = data (call config (`Assoc [])) in
  Alcotest.(check (list string)) "nothing attached" [] (ids_in "attached" fields);
  Alcotest.(check (list string)) "nothing turned off" [] (ids_in "turned_off" fields);
  Alcotest.(check (list string)) "every shipped declaration reads" [] (ids_in "unreadable" fields);
  Alcotest.(check (list string)) "every declared service is offered"
    (declared_ids ()) (ids_in "not_attached" fields)

let test_attached_and_turned_off_move_groups () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace.base_path in
  let catalog =
    Keeper_identity_tools.catalog_path ~base_path ~keeper_name:keeper ~provider_id:"github"
      ~account:Keeper_oauth_account.default
  in
  mkdir_p (Filename.dirname catalog);
  Out_channel.with_open_bin catalog (fun channel -> Out_channel.output_string channel "{}");
  (match
     Keeper_identity_switch.set config ~actor:"test" ~keeper_name:keeper ~provider_id:"slack"
       ~enabled:false
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "turning slack off failed: %s" message);
  let fields = data (call config (`Assoc [])) in
  Alcotest.(check (list string)) "attached" [ "github" ] (ids_in "attached" fields);
  Alcotest.(check (list string)) "turned off" [ "slack" ] (ids_in "turned_off" fields);
  let not_attached = ids_in "not_attached" fields in
  Alcotest.(check bool) "neither is still offered" false
    (List.mem "github" not_attached || List.mem "slack" not_attached);
  let slack = data (call config (`Assoc [ ("provider", `String "slack") ])) in
  Alcotest.(check bool) "slack says it is off" true
    (field "turned_off" slack = `Bool true);
  let github = data (call config (`Assoc [ ("provider", `String "github") ])) in
  Alcotest.(check bool) "github says it is attached" true (field "attached" github = `Bool true)

let test_one_service_says_what_attaching_takes () =
  with_workspace @@ fun config ->
  let service id = data (call config (`Assoc [ ("provider", `String id) ])) in
  let slack = service "slack" in
  Alcotest.(check string) "oauth" "browser_login" (string_field "sign_in" slack);
  Alcotest.(check bool) "confidential app before Slack consent" true
    (field "app_required" slack = `Bool true && field "client_secret_required" slack = `Bool true);
  Alcotest.(check bool) "Figma can register dynamically" false
    (List.mem_assoc "app_required" (service "figma"));
  Alcotest.(check string) "the full link"
    "https://masc.test/dashboard#/keepers/vin/config?section=oauth&provider=slack"
    (string_field "dashboard_url" slack);
  Alcotest.(check bool) "not attached" true (field "attached" slack = `Bool false);
  Alcotest.(check string) "no credential" "none"
    (string_field "sign_in" (service "figmadesktop"));
  let github = service "github" in
  Alcotest.(check string) "gh login" "gh_login" (string_field "sign_in" github);
  Alcotest.(check string) "gh host" "github.com" (string_field "gh_hostname" github)

let test_slack_read_discovery () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace.base_path in
  let inspect () =
    let model = data (call config (`Assoc [ "provider", `String "slack" ])) in
    match field "catalog" model with
    | `Assoc fields -> fields
    | _ -> Alcotest.fail "missing catalog state"
  in
  let status expected =
    let fields = inspect () in
    Alcotest.(check string) "diagnosis" expected (string_field "status" fields);
    Alcotest.(check bool) "unavailable tools are withheld" false (List.mem_assoc "read_tools" fields)
  in
  let write path text =
    mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun ch -> Out_channel.output_string ch text)
  in
  let profile = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper in
  let catalog account =
    Keeper_identity_tools.catalog_path ~base_path ~keeper_name:keeper ~provider_id:"slack" ~account
  in
  let work =
    match Keeper_oauth_account.of_string "work" with
    | Ok account -> account
    | Error problem -> Alcotest.fail problem
  in
  let select names =
    write profile
      (Printf.sprintf {|[keeper]
activation_mode = "manual"
sandbox_profile = "docker"
sandbox_image = "base"
instructions = "Look up a Slack file."
[keeper.tools]
attached_allow = [%s]
|} (String.concat ", " (List.map (Printf.sprintf "%S") names)))
  in
  status "not_attached";
  write (catalog work) {|{"provider_id":"other","provider_label":"Other","tools":[]}|};
  status "catalog_unavailable";
  write (catalog work) {|{"provider_id":"slack","provider_label":"Slack","tools":[]}|};
  status "empty";
  write (catalog work) {|{"provider_id":"slack","provider_label":"Slack","tools":[
    {"name":"slack_read_file","description":"Read","input_schema":{"type":"object"}},
    {"name":"slack_search_public","description":"Find","input_schema":{"type":"object"}},
    {"name":"slack_send_message","description":"Post","input_schema":{"type":"object"},"read_only":true}
  ]}|};
  write profile "broken = [";
  status "profile_unavailable";
  select [];
  status "filtered";
  select ["slack_slack_read_file"; "slack_slack_send_message"];
  let reads () =
    let fields = inspect () in
    Alcotest.(check bool) "only permitted, declared reads have loadable names" true
      (field "read_tools" fields = `List [`String "slack_slack_read_file"]);
    field "partial" fields
  in
  Alcotest.(check bool) "one working login" true (reads () = `Bool false);
  write (catalog Keeper_oauth_account.default) "{";
  Alcotest.(check bool) "lost account is reported without losing the other" true
    (reads () = `Bool true);
  (match Keeper_identity_switch.set config ~actor:"test" ~keeper_name:keeper
           ~provider_id:"slack" ~enabled:false with
   | Ok () -> status "disabled"
   | Error problem -> Alcotest.fail problem)

let test_an_operator_token_names_its_env () =
  let root = Filename.temp_dir "masc-identity-link-overrides-" "" in
  let overrides_dir = Filename.concat root "identity-overrides" in
  Unix.mkdir overrides_dir 0o755;
  Out_channel.with_open_bin (Filename.concat overrides_dir "apikeyfixture.toml") (fun channel ->
    Out_channel.output_string channel
      {|
id = "apikeyfixture"
label = "API Key Fixture"
mcp_url = "https://mcp.apikey.example/mcp"
credential_source = "operator_bearer"
access_token_env = "APIKEYFIXTURE_TOKEN"
expires_at_env = "APIKEYFIXTURE_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.apikeyfixture/refresh_token"
renew_before_sec = 600
|});
  let previous = Keeper_oauth_declarations.runtime_dirs () in
  Fun.protect
    ~finally:(fun () ->
      (match previous with
       | Some dirs -> Keeper_oauth_declarations.set_runtime_dirs dirs
       | None -> Keeper_oauth_declarations.clear_runtime_dirs ());
      Fs_compat.remove_tree root)
    (fun () ->
      Keeper_oauth_declarations.set_runtime_dirs
        { Keeper_oauth_declarations.identity_dir = None; overrides_dir; client_setup_dir = None };
      with_workspace @@ fun config ->
      let fields = data (call config (`Assoc [ ("provider", `String "apikeyfixture") ])) in
      Alcotest.(check string) "operator token" "operator_token" (string_field "sign_in" fields);
      Alcotest.(check string) "where to file it" "APIKEYFIXTURE_TOKEN"
        (string_field "token_env" fields))

let test_no_public_base_gives_the_path () =
  with_workspace @@ fun config ->
  let fields =
    data
      (call ~dashboard_url:(fun _ -> None) config (`Assoc [ ("provider", `String "slack") ]))
  in
  Alcotest.(check bool) "no url" true (Option.is_none (List.assoc_opt "dashboard_url" fields));
  Alcotest.(check string) "the path"
    "/keepers/vin/config?section=oauth&provider=slack"
    (string_field "dashboard_path" fields);
  Alcotest.(check bool) "says so" true
    (contains_text ~sub:"no public base URL" (string_field "message" fields))

let test_refuses_unknown_and_malformed () =
  with_workspace @@ fun config ->
  refused_as_caller_error (call config (`Assoc [ ("provider", `String "nope") ]));
  refused_as_caller_error (call config (`Assoc [ ("provider", `Int 1) ]));
  refused_as_caller_error
    (call config (`Assoc [ ("provider", `String "slack"); ("account", `String "work") ]))

let () =
  Alcotest.run "keeper_identity_link"
    [ ( "link"
      , [ Alcotest.test_case "lists every declared service in a fresh workspace" `Quick
            test_lists_every_declared_service
        ; Alcotest.test_case "an attached catalog and a switch move a service" `Quick
            test_attached_and_turned_off_move_groups
        ; Alcotest.test_case "one service says what attaching it takes" `Quick
            test_one_service_says_what_attaching_takes
        ; Alcotest.test_case "Slack reads follow catalog, account, profile and switch" `Quick
            test_slack_read_discovery
        ; Alcotest.test_case "an operator token names the env to file it under" `Quick
            test_an_operator_token_names_its_env
        ; Alcotest.test_case "with no public base, the path and a note" `Quick
            test_no_public_base_gives_the_path
        ; Alcotest.test_case "refuses an unknown provider and other arguments" `Quick
            test_refuses_unknown_and_malformed
        ] )
    ]
