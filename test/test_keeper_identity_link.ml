(* keeper_identity_link: what a Keeper can say in a conversation when asked
   to connect a service. It attaches nothing; these cases hold the list, the
   state of one service, and the dashboard link it hands out. *)

open Masc

let keeper = "vin"
let public_base path = Some ("https://masc.test/dashboard/#" ^ path)

let rec remove_tree path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()

let rec mkdir_p path =
  if not (Sys.file_exists path) then begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755
  end

let with_workspace f =
  let base_path = Filename.temp_dir "masc-identity-link-" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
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

let test_the_route_is_the_dashboards () =
  Alcotest.(check string) "plain name"
    "/keepers/vin/config?section=oauth&provider=slack"
    (Keeper_identity_link.dashboard_path ~keeper_name:"vin" ~provider_id:"slack");
  Alcotest.(check string) "a name is one path segment"
    "/keepers/a%20b%2Fc/config?section=oauth&provider=slack"
    (Keeper_identity_link.dashboard_path ~keeper_name:"a b/c" ~provider_id:"slack")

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
  Alcotest.(check string) "the full link"
    "https://masc.test/dashboard/#/keepers/vin/config?section=oauth&provider=slack"
    (string_field "dashboard_url" slack);
  Alcotest.(check bool) "not attached" true (field "attached" slack = `Bool false);
  Alcotest.(check string) "no credential" "none"
    (string_field "sign_in" (service "figmadesktop"));
  let github = service "github" in
  Alcotest.(check string) "gh login" "gh_login" (string_field "sign_in" github);
  Alcotest.(check string) "gh host" "github.com" (string_field "gh_hostname" github)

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
      remove_tree root)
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
      , [ Alcotest.test_case "the route is the dashboard's keeperToolsPath" `Quick
            test_the_route_is_the_dashboards
        ; Alcotest.test_case "lists every declared service in a fresh workspace" `Quick
            test_lists_every_declared_service
        ; Alcotest.test_case "an attached catalog and a switch move a service" `Quick
            test_attached_and_turned_off_move_groups
        ; Alcotest.test_case "one service says what attaching it takes" `Quick
            test_one_service_says_what_attaching_takes
        ; Alcotest.test_case "an operator token names the env to file it under" `Quick
            test_an_operator_token_names_its_env
        ; Alcotest.test_case "with no public base, the path and a note" `Quick
            test_no_public_base_gives_the_path
        ; Alcotest.test_case "refuses an unknown provider and other arguments" `Quick
            test_refuses_unknown_and_malformed
        ] )
    ]
