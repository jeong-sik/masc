open Alcotest
open Masc
module A = Runtime_account_runtime
module T = Runtime_person_template
module Effort = Llm_provider.Reasoning_effort

let parsed text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors ->
    failf
      "fixture runtime.toml refused: %s"
      (String.concat "; " (List.map Runtime_toml.show_parse_error errors))
;;

let claude_code_toml =
  {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "/usr/bin/true"
|}
;;

let config = parsed claude_code_toml

let account_id =
  match Authz_types.Provider_account_id.of_string "acct-1" with
  | Ok id -> id
  | Error _ -> fail "fixture account id refused"
;;

let asks ?effort ?thinking model = { Authz_runtime_event.model; effort; thinking }

let of_template ?(config = config) ?(account = A.Login) ~template ~account_home asked =
  A.of_template
    config
    ~template
    ~provider_id:(Authz_types.Provider_account_id.to_string account_id)
    ~account_home
    ~account
    asked
;;

let outcome = function
  | Ok (runtime : Runtime_instance.t) -> "ok " ^ runtime.id
  | Error A.Key_missing -> "key_missing"
  | Error (A.Key_unreadable (_ : Runtime_api_key_file.unreadable)) -> "key_unreadable"
  | Error (A.Not_made (T.Template_not_declared (_ : string))) -> "template_not_declared"
  | Error (A.Not_made (T.Refused (_ : string))) -> "refused"
  | Error (A.Not_made (T.Not_materialized (_ : string))) -> "not_materialized"
;;

let made = function
  | Ok (runtime : Runtime_instance.t) -> runtime
  | Error error -> fail (A.error_to_string error)
;;

let with_root run =
  let root = Filename.temp_dir ~perms:0o700 "account-runtime-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () -> run root)
;;

let generation = Authz_types.Key_generation.first

let key_file_in root =
  match Runtime_account_home_layout.key_file ~runtime_root:root ~account_id ~generation with
  | Ok path -> path
  | Error detail -> fail detail
;;

let write_key root =
  match Runtime_api_key_file.key_of_string "sk-test-account-runtime" with
  | None -> fail "fixture key refused"
  | Some key ->
    (match Runtime_api_key_file.write ~runtime_root:root ~account_id ~generation key with
     | Ok () -> ()
     | Error _ -> fail "fixture key not written")
;;

(* The one step of the workspace names another model, and no effort. *)
let the_account_is_asked_what_its_person_asks () =
  with_root (fun home ->
    let asked_of template asked = of_template ~template ~account_home:(Some home) asked in
    let runtime = made (asked_of "claude_code" (asks ~effort:Effort.High "claude-opus-5-6")) in
    check string "its id" "acct-1.claude-opus-5-6-high" runtime.id;
    check string "its model" "claude-opus-5-6" runtime.model.api_name;
    check
      (option string)
      "its effort"
      (Some (Effort.to_string Effort.High))
      (Option.map Effort.to_string runtime.model.reasoning_effort);
    check (option string) "the home is the person's" (Some home) runtime.provider.account_home;
    List.iter
      (fun (why, asked) -> check string why "refused" (outcome (asked_of "claude_code" asked)))
      [ "a model whose window nobody states", asks "a-model-nobody-lists"
      ; "an effort the model does not take", asks ~effort:Effort.Ultra "claude-sonnet-5"
      ; "a switch the client does not take", asks ~thinking:true "claude-sonnet-5"
      ];
    check
      string
      "a client the workspace does not declare"
      "template_not_declared"
      (outcome (asked_of "codex" (asks "gpt-6.2-sol"))))
;;

let credential = option (testable Runtime_schema.pp_credential Runtime_schema.equal_credential)

(* RFC a-persons-api-key-is-their-own-provider-account 3.4 and 3.5: the
   credential of the provider of an account is of the account. A key account
   takes its key file, read before any runtime is made, and a login account
   takes none, whatever the workspace declared for the template. *)
let the_credential_is_of_the_account () =
  with_root (fun root ->
    let home = Filename.concat root "home" in
    Unix.mkdir home 0o700;
    let key_file = key_file_in root in
    let asked = asks "claude-sonnet-5" in
    let on_key () =
      of_template ~account:(A.Key { key_file }) ~template:"claude_code" ~account_home:(Some home) asked
    in
    check string "a key account whose file is not there" "key_missing" (outcome (on_key ()));
    write_key root;
    check
      credential
      "a key account runs on its key file"
      (Some (Runtime_schema.File key_file))
      (made (on_key ())).provider.credentials;
    Unix.chmod key_file 0o640;
    check string "a key file its group reads" "key_unreadable" (outcome (on_key ()));
    Unix.chmod key_file 0o600;
    let declared =
      { config with
        providers =
          List.map
            (fun (provider : Runtime_schema.provider) ->
              { provider with credentials = Some (Runtime_schema.File key_file) })
            config.providers
      }
    in
    check
      credential
      "a login account takes no credential the workspace declared for the template"
      None
      (made (of_template ~config:declared ~template:"claude_code" ~account_home:(Some home) asked))
        .provider
        .credentials;
    check
      string
      "an official client without an account home is refused"
      "not_materialized"
      (outcome (of_template ~template:"claude_code" ~account_home:None asked)))
;;

(* RFC a-persons-api-key-is-their-own-provider-account 3.9: an HTTP provider
   account has no CLI account_home, never inherits operator credentials or
   headers from its template, preserves catalog provider identity, and is
   sealed with seal_person_api. *)
let http_provider_template () =
  let http_config =
    parsed
      {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude", model = "claude-sonnet-5" }]

[providers.claude]
display-name = "Anthropic API"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"

[providers.claude.credentials]
type = "inline"
value = "sk-operator-should-never-leak"

[providers.claude.headers]
x-operator-secret = "op-header-should-never-leak"

[providers.vertex]
display-name = "Vertex Gemini"
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1/projects/p/locations/us-central1/publishers/google"

[runtime.services.vertex.models."gemini-2.5-pro"]
max-context = 1000000
tools-support = true

[providers.house]
display-name = "House server"
protocol = "openai-compatible-http"
endpoint = "https://llm.example.com/v1"

[runtime.services.house.models.house-model]
max-context = 32768
tools-support = true
|}
  in
  with_root (fun root ->
    let key_file = key_file_in root in
    let asked = asks "claude-sonnet-5" in
    let on_key ?(template = "claude") ?account_home asked =
      of_template ~config:http_config ~account:(A.Key { key_file }) ~template ~account_home asked
    in
    check string "an HTTP account whose key file is not there" "key_missing" (outcome (on_key asked));
    write_key root;
    let runtime = made (on_key asked) in
    check string "HTTP runtime id" "acct-1.claude-sonnet-5" runtime.id;
    check (option string) "HTTP account has no account_home" None runtime.provider.account_home;
    check bool "HTTP account drops template headers" true (runtime.provider.headers = None);
    check
      credential
      "HTTP account takes the person's key file"
      (Some (Runtime_schema.File key_file))
      runtime.provider.credentials;
    check
      (option string)
      "catalog provider identity preserved across account rename"
      (Some "claude")
      runtime.provider.catalog_provider;
    (match runtime.execution with
     | Runtime_execution.Agent_core sealed ->
       check
         (option string)
         "HTTP call slot belongs to the sealed account"
         (Some (Authz_types.Provider_account_id.to_string account_id))
         (Option.map
            Authz_types.Provider_account_id.to_string
            (Runtime_execution.provider_account_id runtime.execution));
       let decl = Runtime_account_access.api_declaration sealed in
       check string "api_declaration api_key empty" "" (decl.api_key :> string);
       check int "api_declaration headers stripped" 0 (List.length decl.headers);
       check (option string) "declaration preserves catalog provider_id" (Some "claude") decl.provider_id;
       check
         bool
         "host authorize_api refuses Person_api"
         true
         (Result.is_error (Runtime_account_access.authorize_api sealed))
     | Runtime_execution.Claude_code _
     | Runtime_execution.Codex_app_server _
     | Runtime_execution.Acp _ -> fail "expected Agent_core execution");
    check
      string
      "a server the catalog does not list answers with a model its table describes"
      "ok acct-1.house-model"
      (outcome (on_key ~template:"house" (asks "house-model")));
    check
      string
      "and with no other"
      "refused"
      (outcome (on_key ~template:"house" (asks "another-model")));
    check
      string
      "HTTP template with account_home is refused"
      "not_materialized"
      (outcome (on_key ~account_home:"/tmp" asked));
    check
      string
      "HTTP template with Login account is refused"
      "not_materialized"
      (outcome (of_template ~config:http_config ~template:"claude" ~account_home:None asked));
    check
      string
      "Vertex Gemini refuses person key account"
      "not_materialized"
      (outcome (on_key ~template:"vertex" (asks "gemini-2.5-pro")));
    Unix.chmod key_file 0o640;
    check
      string
      "open key file on HTTP template reports key_unreadable"
      "key_unreadable"
      (outcome (on_key asked)))
;;

(* The account of the person that [offer] connects, asked for a model. *)
let asked_at root config (offer : Server_person_integrations.integration) asked =
  let account, account_home =
    if offer.takes_login
    then (A.Login, Some root)
    else (A.Key { key_file = key_file_in root }, None)
  in
  of_template ~config ~account ~template:offer.integration_id ~account_home asked
;;

let names (offer : Server_person_integrations.integration) =
  List.map (fun (offered : Server_person_integrations.model) -> offered.model) offer.models
;;

let offer_of config integration_id =
  match
    List.find_opt
      (fun (offer : Server_person_integrations.integration) ->
         String.equal offer.integration_id integration_id)
      (Server_person_integrations.of_config config)
  with
  | Some offer -> offer
  | None -> failf "%s is not offered" integration_id
;;

(* An account of every service masc lists, beside the one [config] has. The list
   a person picks from holds only what their own account can then be asked for. *)
let a_model_on_the_list_is_made () =
  let has_an_account (row : Runtime_model_services.t) =
    List.exists
      (fun provider -> Runtime_service.equal (Runtime_schema.service_of_provider provider) row.service)
      config.providers
  in
  let account_of (row : Runtime_model_services.t) =
    let entry : Runtime_new_account.entry =
      match row.way with
      | Key _ -> Key_variable "MASC_TEST_A_KEY_NOBODY_SET"
      | Login | Open -> Unstated
    in
    match Runtime_new_account.of_service config row ~label:None entry with
    | Ok account -> Runtime_new_account.table account
    | Error detail -> failf "no account of %s: %s" (Runtime_service.name row.service) detail
  in
  let config =
    parsed
      (String.concat
         "\n"
         (claude_code_toml
          :: ((Runtime_model_services.shipped ()).services
              |> List.filter (fun row -> not (has_an_account row))
              |> List.map account_of)))
  in
  let offers = Server_person_integrations.of_config config in
  with_root (fun root ->
    write_key root;
    List.iter
      (fun (offer : Server_person_integrations.integration) ->
         check bool (offer.integration_id ^ " has models") false (List.is_empty offer.models);
         List.iter
           (fun ({ model; efforts; thinking_switch } : Server_person_integrations.model) ->
              let at_efforts =
                List.map
                  (fun effort -> " at " ^ Effort.to_string effort, asks ~effort model)
                  (Option.value efforts ~default:[])
              and by_the_switch =
                if thinking_switch
                then
                  [ " thinking on", asks ~thinking:true model
                  ; " thinking off", asks ~thinking:false model
                  ]
                else []
              in
              List.iter
                (fun (how, asked) ->
                   match asked_at root config offer asked with
                   (* A turn reads the window and has no answer to a missing one. *)
                   | Ok runtime ->
                     check bool model true (Runtime_instance.max_context_of_runtime runtime > 0)
                   | Error error ->
                     failf
                       "%s%s is offered at %s: %s"
                       model
                       how
                       offer.integration_id
                       (A.error_to_string error))
                ((("", asks model) :: at_efforts) @ by_the_switch))
           offer.models)
      offers;
    check
      bool
      "some model on the list has the switch"
      true
      (List.exists
         (fun (offer : Server_person_integrations.integration) ->
            List.exists
              (fun (offered : Server_person_integrations.model) -> offered.thinking_switch)
              offer.models)
         offers))
;;

(* A person cannot write in the table of a service. Where it does not say which
   efforts a model takes, a request over HTTP that states one is refused, so
   none is offered. Codex is handed any. *)
let an_effort_nobody_wrote_down () =
  let config =
    parsed
      (claude_code_toml
       ^ {|
[providers.codex]
display-name = "Codex"
protocol = "codex-app-server"
command = "/usr/bin/true"

[runtime.services.codex.models.codex-house]
max-context = 200000

[providers.house]
display-name = "House"
protocol = "openai-compatible-http"
endpoint = "https://house.example.invalid/v1"

[providers.house.credentials]
type = "env"
key = "MASC_TEST_A_KEY_NOBODY_SET"

[runtime.services.house.models.house-model]
max-context = 131072
tools-support = true
|})
  in
  with_root (fun root ->
    write_key root;
    List.iter
      (fun (integration_id, model, efforts, answer) ->
         let offer = offer_of config integration_id in
         let offered =
           List.find_opt
             (fun (offered : Server_person_integrations.model) -> String.equal offered.model model)
             offer.models
         in
         check
           (option (option (list string)))
           (model ^ " offers")
           (Some efforts)
           (Option.map
              (fun (offered : Server_person_integrations.model) ->
                 Option.map (List.map Effort.to_string) offered.efforts)
              offered);
         check
           string
           (model ^ " at an effort")
           answer
           (outcome (asked_at root config offer (asks ~effort:Effort.High model))))
      [ "codex", "codex-house", None, "ok acct-1.codex-house-high"
      ; "house", "house-model", Some [], "refused"
      ])
;;

(* A cap under the least window Claude Code takes. An order can state a window
   past it, and a person has no order. An API takes a window of any size. *)
let a_window_the_client_does_not_take () =
  let config =
    parsed
      {|
[runtime]
default = "main"
max-context = 64000

[runtime.orders.main]
max-context = 200000
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.claude]
display-name = "Anthropic API"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"

[providers.claude.credentials]
type = "env"
key = "MASC_TEST_A_KEY_NOBODY_SET"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "/usr/bin/true"
|}
  in
  with_root (fun root ->
    write_key root;
    let client = offer_of config "claude_code" in
    check (list string) "the client is offered with no model" [] (names client);
    check string "and refuses one" "refused" (outcome (asked_at root config client (asks "claude-sonnet-5")));
    let api = offer_of config "claude" in
    check bool "the API is offered with it" true (List.mem "claude-sonnet-5" (names api));
    check
      string
      "and takes it"
      "ok acct-1.claude-sonnet-5"
      (outcome (asked_at root config api (asks "claude-sonnet-5"))))
;;

(* Only the Anthropic API reads [anthropic-thinking-control]. *)
let a_declaration_the_client_never_reads () =
  let config =
    parsed
      (claude_code_toml
       ^ {|
[runtime.services.claude-code.models.claude-house]
max-context = 200000

[runtime.services.claude-code.models.claude-controlled]
max-context = 200000

[runtime.services.claude-code.models.claude-controlled.capabilities]
anthropic-thinking-control = "always_adaptive"
|})
  in
  with_root (fun root ->
    let client = offer_of config "claude_code" in
    List.iter
      (fun (model, takes) ->
         check bool (model ^ " is offered") takes (List.mem model (names client));
         check
           string
           (model ^ " is asked for")
           (if takes then "ok acct-1." ^ model else "refused")
           (outcome (asked_at root config client (asks model))))
      [ "claude-house", true; "claude-controlled", false ])
;;

let () =
  run
    "runtime_account_runtime"
    [ ( "of_template"
      , [ test_case "the account is asked what its person asks" `Quick
            the_account_is_asked_what_its_person_asks
        ; test_case "the credential is of the account" `Quick the_credential_is_of_the_account
        ; test_case "HTTP provider template" `Quick http_provider_template
        ] )
    ; ( "the list of a person"
      , [ test_case "a model on it is made" `Quick a_model_on_the_list_is_made
        ; test_case "an effort nobody wrote down" `Quick an_effort_nobody_wrote_down
        ; test_case "a window the client does not take" `Quick a_window_the_client_does_not_take
        ; test_case "a declaration the client never reads" `Quick
            a_declaration_the_client_never_reads
        ] )
    ]
;;
