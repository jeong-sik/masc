(* config/model-services.toml: what masc writes for a new account and what it
   asks for first. Both are taken without a look by whoever connects one, so
   the loader and the catalog have to take every row. *)

open Alcotest
module Services = Runtime_model_services
module New_account = Runtime_new_account
module Schema = Runtime_schema

let errors_text errors =
  String.concat
    "\n"
    (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)
;;

let loaded text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> failf "the text does not load:\n%s\n---\n%s" (errors_text errors) text
;;

let made name = function
  | Ok account -> account
  | Error detail -> failf "no account of %s: %s" name detail
;;

let step (row : Services.t) model effort =
  Printf.sprintf
    "  { service = %S, model = %S%s },\n"
    (Runtime_service.name row.service)
    model
    (match effort with
     | None -> ""
     | Some effort ->
       Printf.sprintf ", effort = %S" (Llm_provider.Reasoning_effort.to_string effort))
;;

let steps_of (row : Services.t) =
  let first =
    match row.first_step with
    | None -> []
    | Some { model; effort } -> [ step row model effort ]
  in
  let listed =
    List.concat_map
      (fun ({ id; efforts; max_context = _; quota_pool = _ } : Services.client_model) ->
         match efforts with
         | None -> [ step row id None ]
         | Some efforts -> List.map (fun effort -> step row id (Some effort)) efforts)
      row.models
  in
  first @ listed
;;

(* A new account of every service, one after the other in one file, and an
   order that asks each for its first step and for every model listed. *)
let test_every_service_connects () =
  let rows = (Services.shipped ()).services in
  let entry (row : Services.t) : New_account.entry =
    match row.way with
    | Login | Open -> Unstated
    | Key { variable; _ } -> Key_variable variable
  in
  let nothing = loaded "" in
  let accounts =
    List.map
      (fun (row : Services.t) ->
         let name = Runtime_service.name row.service in
         let account = made name (New_account.of_service nothing row ~label:None (entry row)) in
         let provider = New_account.provider account in
         check string "the first account of a service has its name" name provider.id;
         check string "and is called what the service is" row.label provider.display_name;
         check bool (name ^ " answers for the service it is listed under") true
           (Runtime_service.equal row.service (Schema.service_of_provider provider));
         (match row.service, provider.transport with
          | (Claude_code | Codex | Acp _), Cli command ->
            let client : Runtime_official_cli_install.client =
              match row.service with
              | Claude_code -> Claude
              | Codex -> Codex
              | Acp driver -> Runtime_acp_driver.install_client_of_driver driver
              | Http _ -> assert false
            in
            check string "a client starts by the name it installs under"
              (Runtime_official_cli_install.name client)
              command
          | Http _, Http _ -> ()
          | (Claude_code | Codex | Acp _), Http _ | Http _, Cli _ ->
            failf "%s is reached the wrong way" name);
         New_account.table account)
      rows
  in
  let text =
    String.concat "\n" accounts
    ^ "\n[runtime]\ndefault = \"all\"\n\n[runtime.orders.all]\nsteps = [\n"
    ^ String.concat "" (List.concat_map steps_of rows)
    ^ "]\n"
  in
  let config = loaded text in
  check int "every account is in the file" (List.length rows) (List.length config.providers);
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "every_service" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Sys.remove path)
    (fun () ->
       Out_channel.with_open_bin path (fun out -> output_string out text);
       (* Strict: a step the catalog refuses, or a model it does not know,
          stops it. *)
       match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error detail -> failf "the server refuses it: %s" detail)
;;

let test_an_account_is_told_from_the_others () =
  let row =
    match Services.find (Http "glm-coding") with
    | Some row -> row
    | None -> fail "GLM Coding Plan is not listed"
  in
  let first = made "the first" (New_account.of_service (loaded "") row ~label:None (Key_variable "A")) in
  let config = loaded (New_account.table first) in
  let second = made "the second" (New_account.of_service config row ~label:None (Key_variable "B")) in
  let provider = New_account.provider second in
  check string "the second one has a name of its own" "glm-coding-2" provider.id;
  check string "and a label of its own" "GLM Coding Plan 2" provider.display_name;
  check bool "but answers for the same service" true
    (Runtime_service.equal (Http "glm-coding") (Schema.service_of_provider provider));
  check (option string) "another key is another account" None
    (Option.map (fun (known : Schema.provider) -> known.id)
       (New_account.connected_already config second));
  let capitals =
    loaded
      "[providers.GLM-Coding]\nprotocol = \"openai-compatible-http\"\nendpoint = \"http://127.0.0.1:1\"\n"
  in
  let beside = made "one beside it" (New_account.of_service capitals row ~label:None (Key_variable "B")) in
  check string "a name in other letters is taken too" "glm-coding-2" (New_account.provider beside).id;
  let again = made "the first again" (New_account.of_service config row ~label:None (Key_variable "A")) in
  check (option string) "the same key is the account that is there" (Some "glm-coding")
    (Option.map (fun (known : Schema.provider) -> known.id)
       (New_account.connected_already config again));
  let own =
    made "a server of their own"
      (New_account.of_address config ~address:"http://127.0.0.1:1234/v1" ~label:"Study PC" Unstated)
  in
  let provider = New_account.provider own in
  check string "a server connected by its address is a service of its own" "own-server"
    (Runtime_service.name (Schema.service_of_provider provider));
  check bool "reached there" true
    (Schema.equal_transport provider.transport (Http "http://127.0.0.1:1234/v1"))
;;

(* [masc_file] calls its service without a step of an order, so a workspace
   that has no account of it yet has to reach it all the same. *)
let test_a_service_is_reached_before_it_is_connected () =
  let address text service = New_account.address_of_service (loaded text) service in
  check (result string string) "without an account, where a new one would be"
    (Ok "https://api.deepseek.com")
    (address "" (Http "deepseek"));
  check (result string string) "an account says where it is"
    (Ok "http://10.0.0.7:11434")
    (address
       "[providers.studio]\nprotocol = \"ollama-http\"\nendpoint = \"http://10.0.0.7:11434\"\ncatalog-provider = \"ollama\"\n"
       (Http "ollama"));
  check bool "a client of this computer has none" true
    (Result.is_error (address "" Claude_code))
;;

let test_a_wrong_row_says_where () =
  let refused label ~at text =
    match Services.of_string (text ^ "\n[own-server.account]\nprotocol = \"openai-compatible-http\"\n") with
    | Ok _ -> failf "%s was read" label
    | Error detail ->
      check bool (label ^ " is named: " ^ detail) true (String_util.contains_substring detail at)
  in
  refused "a misspelt key" ~at:"services.codex.first-stap"
    "[services.codex]\nfirst-stap = { model = \"m\" }\n[services.codex.account]\nprotocol = \"p\"";
  refused "a client that states its own label" ~at:"services.codex.label"
    "[services.codex]\nlabel = \"Codex\"\n[services.codex.account]\nprotocol = \"p\"";
  let codex_with install =
    "[services.codex]\n" ^ install ^ "\n[services.codex.account]\nprotocol = \"p\""
  in
  refused "a client nobody can install" ~at:"services.codex.install" (codex_with "");
  refused "a misspelt key of an installer" ~at:"services.codex.install.scirpt"
    (codex_with
       "install = { scirpt = \"https://x/i.sh\", shell = \"sh\", guide = \"https://x/\" }");
  refused "an installer without a page" ~at:"services.codex.install: guide is missing"
    (codex_with "install = { script = \"https://x/i.sh\", shell = \"sh\" }");
  refused "an installer fetched in the clear" ~at:"services.codex.install: script is not an https"
    (codex_with
       "install = { script = \"http://x/i.sh\", shell = \"sh\", guide = \"https://x/\" }");
  refused "an installer for another shell" ~at:"services.codex.install: shell is not sh or bash"
    (codex_with
       "install = { script = \"https://x/i.sh\", shell = \"zsh\", guide = \"https://x/\" }");
  refused "a key without the page that makes one" ~at:"services.x.key-page"
    "[services.x]\nlabel = \"X\"\nbilling = \"per-use\"\nkey-variable = \"X_KEY\"\n[services.x.account]\nprotocol = \"p\"";
  refused "a plan nobody sells" ~at:"services.x.billing"
    "[services.x]\nlabel = \"X\"\nbilling = \"free\"\nkey-variable = \"X_KEY\"\nkey-page = \"https://x\"\n[services.x.account]\nprotocol = \"p\"";
  refused "a service without an account" ~at:"services.x.account" "[services.x]\nlabel = \"X\""
;;

let test_acp_first_step_is_listed_and_kimi_code_omits_unadvertised_models () =
  List.iter
    (fun (row : Services.t) ->
       match row.service with
       | Runtime_service.Acp _ ->
         (match row.first_step with
          | None -> ()
          | Some { Services.model; effort = _ } ->
            let name = Runtime_service.name row.service in
            check bool (name ^ " first-step model is listed in models") true
              (List.exists
                 (fun (listed : Services.client_model) -> String.equal listed.id model)
                 row.models))
       | Runtime_service.Claude_code | Runtime_service.Codex | Runtime_service.Http _ -> ())
    (Services.shipped ()).services;
  match Services.find (Runtime_service.Acp Runtime_acp_driver.Kimi_code) with
  | None -> fail "kimi_code service is not listed"
  | Some row ->
    let first_model =
      Option.map (fun (step : Services.first_step) -> step.model) row.first_step
    in
    check (option string) "kimi_code first-step uses an advertised ACP model"
      (Some "kimi-code/k3.1-pro") first_model;
    check bool "kimi_code omits unadvertised kimi-code/k3.2-flash" false
      (List.exists
         (fun (listed : Services.client_model) ->
            String.equal listed.id "kimi-code/k3.2-flash")
         row.models)
;;

let () =
  run
    "runtime_model_services"
    [ ( "services"
      , [ test_case "every service connects" `Quick test_every_service_connects
        ; test_case
            "an account is told from the others"
            `Quick
            test_an_account_is_told_from_the_others
        ; test_case
            "a service is reached before it is connected"
            `Quick
            test_a_service_is_reached_before_it_is_connected
        ; test_case "a wrong row says where" `Quick test_a_wrong_row_says_where
        ; test_case
            "acp first-step is listed and kimi_code omits unadvertised models"
            `Quick
            test_acp_first_step_is_listed_and_kimi_code_omits_unadvertised_models
        ] )
    ]
;;
