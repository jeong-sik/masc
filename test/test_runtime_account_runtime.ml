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

let config =
  parsed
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
      (Option.map Effort.to_string runtime.binding.effort);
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

let () =
  run
    "runtime_account_runtime"
    [ ( "of_template"
      , [ test_case "the account is asked what its person asks" `Quick
            the_account_is_asked_what_its_person_asks
        ; test_case "the credential is of the account" `Quick the_credential_is_of_the_account
        ; test_case "HTTP provider template" `Quick http_provider_template
        ] )
    ]
;;
