(* A wrong-typed leaf in runtime.toml is an operator mistake, and the loader
   refuses it by key path: [Runtime_toml.parse_string] returns [Error] rows
   whose path names the leaf and whose message says which type the key
   takes. Every row below writes one wrong-typed leaf and checks the
   "<path>: <key> must be <kind>" prefix of that refusal. *)

open Alcotest

let load_errors content =
  match Runtime_toml.parse_string content with
  | Error errors ->
    String.concat
      "; "
      (List.map
         (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message)
         errors)
  | Ok _ -> failf "expected the config to be refused, it loaded"
;;

(* An account is enough of a runtime.toml to load; each row replaces one leaf
   of it. *)
let account lines = Printf.sprintf "[providers.p]\n%s\n" lines

let well_typed_provider =
  {|protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"|}
;;

(* An order whose one step asks that account for the model "m", and the table
   the service has for it. *)
let order ?(provider = well_typed_provider) ?(step = "")
      ?(model_lines = "tools-support = true") ()
  =
  account provider
  ^ Printf.sprintf
      {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "p", model = "m"%s }]

[runtime.services.p.models.m]
max-context = 4096
%s
|}
      step
      model_lines
;;

(* What the operator wrote, and the "<path>: <key> must be <kind>" prefix
   the refusal has to carry. *)
type case =
  { label : string
  ; toml : string
  ; refusal_names : string
  }

let with_credentials usage_read =
  "[providers.p.credentials]\ntype = \"env\"\nkey = \"P_KEY\"\n\n" ^ usage_read
;;

let provider_case label extra refusal_names =
  { label; toml = account (well_typed_provider ^ "\n" ^ extra); refusal_names }
;;

let step_case label extra refusal_names =
  { label; toml = order ~step:(", " ^ extra) (); refusal_names }
;;

let model_case label model_lines refusal_names =
  { label; toml = order ~model_lines (); refusal_names }
;;

let capability_case label extra refusal_names =
  model_case
    label
    ("tools-support = true\n[runtime.services.p.models.m.capabilities]\n" ^ extra)
    refusal_names
;;

let cases =
  [ { label = "providers.p.endpoint = 1"
    ; toml =
        account "protocol = \"openai-compatible-http\"\nendpoint = 1"
    ; refusal_names = "providers.p.endpoint: endpoint must be a string"
    }
  ; { label = "providers.p.command = 1"
    ; toml =
        account "protocol = \"openai-compatible-http\"\ncommand = 1"
    ; refusal_names = "providers.p.command: command must be a string"
    }
  ; { label = "providers.p.protocol = 1"
    ; toml =
        account "protocol = 1\nendpoint = \"https://example.invalid/v1\""
    ; refusal_names = "providers.p.protocol: protocol must be a string"
    }
  ; provider_case
      "providers.p.display-name = 1"
      "display-name = 1"
      "providers.p.display-name: display-name must be a string"
  ; provider_case
      "providers.p.provider-name = 1"
      "provider-name = 1"
      "providers.p.provider-name: provider-name must be a string"
  ; provider_case
      "providers.p.healthcheck.path = 1"
      "[providers.p.healthcheck]\npath = 1"
      "providers.p.healthcheck.path: path must be a string"
  ; provider_case
      "providers.p.healthcheck.url = 1"
      "[providers.p.healthcheck]\nurl = 1"
      "providers.p.healthcheck.url: url must be a string"
  ; provider_case
      "providers.p.credentials.type = 1"
      "[providers.p.credentials]\ntype = 1"
      "providers.p.credentials.type: type must be a string"
  ; provider_case
      "providers.p.capabilities.supports-inline-tools = 1"
      "[providers.p.capabilities]\nsupports-inline-tools = 1"
      "providers.p.capabilities.supports-inline-tools: supports-inline-tools must be a \
       boolean"
  ; provider_case
      "providers.p.usage-read.shape = 1"
      (with_credentials "[providers.p.usage-read]\nshape = 1\nurl = \"https://example.invalid/usage\"")
      "providers.p.usage-read.shape: shape must be a string"
  ; provider_case
      "providers.p.usage-read.shape unknown"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"openrouter\"\nurl = \"https://example.invalid/usage\"")
      "providers.p.usage-read.shape: unknown shape \"openrouter\" — expected one of \
       openrouter-key, zai-quota-limit, kimi-coding-usages, ollama-balance, deepseek-balance, \
       opencode-go-usage"
  ; provider_case
      "providers.p.usage-read.refresh-s integer"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://example.invalid/usage\"\n\
          refresh-s = 600")
      "providers.p.usage-read.refresh-s: refresh-s must be a float"
  ; provider_case
      "providers.p.usage-read.refresh-s zero"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://example.invalid/usage\"\n\
          refresh-s = 0.0")
      "providers.p.usage-read.refresh-s: refresh-s must be a positive finite float"
  ; provider_case
      "providers.p.usage-read.refresh-s string"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://example.invalid/usage\"\n\
          refresh-s = \"10m\"")
      "providers.p.usage-read.refresh-s: refresh-s must be a float"
  ; provider_case
      "providers.p.usage-read.url http"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"http://example.invalid/usage\"")
      "providers.p.usage-read.url: url must be an absolute https:// URL"
  ; provider_case
      "providers.p.usage-read.url relative"
      (with_credentials "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"/api/usage\"")
      "providers.p.usage-read.url: url must be an absolute https:// URL"
  ; provider_case
      "providers.p.usage-read.url missing"
      (with_credentials "[providers.p.usage-read]\nshape = \"ollama-balance\"")
      "providers.p.usage-read.url: missing required field 'url'"
  ; provider_case
      "providers.p.usage-read.url on another host"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://usage.example.test/usage\"")
      "providers.p.usage-read.url: url host \"usage.example.test\" must be the provider endpoint host \"example.invalid\""
  ; provider_case
      "providers.p.usage-read without credentials"
      "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://example.invalid/usage\""
      "providers.p.usage-read: usage-read needs the provider's [credentials]"
  ; { label = "providers.p.usage-read on codex-app-server"
    ; toml =
        account
          "protocol = \"codex-app-server\"\ncommand = \"/usr/bin/true\"\n\
           [providers.p.usage-read]\nshape = \"ollama-balance\"\n\
           url = \"https://example.invalid/usage\""
    ; refusal_names =
        "providers.p.usage-read: usage-read is only for an API-key HTTP provider"
    }
  ; { label = "providers.p.usage-read on claude-code"
    ; toml =
        account
          "protocol = \"claude-code\"\ncommand = \"/usr/bin/true\"\n\
           [providers.p.usage-read]\nshape = \"ollama-balance\"\n\
           url = \"https://example.invalid/usage\""
    ; refusal_names =
        "providers.p.usage-read: usage-read is only for an API-key HTTP provider"
    }
  ; provider_case
      "providers.p.usage-read unknown key"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"https://example.invalid/usage\"\nmethod = \"GET\"")
      "providers.p.usage-read.method: unknown usage-read key \"method\""
  ; provider_case
      "providers.p.usage-read.credit on another shape"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"zai-quota-limit\"\nurl = \"https://example.invalid/usage\"\n\
          [providers.p.usage-read.credit]\nurl = \"https://example.invalid/credits\"")
      "providers.p.usage-read.credit: credit is valid only for shape \"openrouter-key\""
  ; provider_case
      "providers.p.usage-read.credit wrong type"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"openrouter-key\"\nurl = \"https://example.invalid/key\"\n\
          credit = true")
      "providers.p.usage-read.credit: credit must be a TOML table"
  ; provider_case
      "providers.p.usage-read.credit unknown key"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"openrouter-key\"\nurl = \"https://example.invalid/key\"\n\
          [providers.p.usage-read.credit]\nshape = \"openrouter-credits\"\n\
          url = \"https://example.invalid/credits\"")
      "providers.p.usage-read.credit.shape: unknown credit key \"shape\"; expected url"
  ; provider_case
      "providers.p.usage-read.credit.url http"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"openrouter-key\"\nurl = \"https://example.invalid/key\"\n\
          [providers.p.usage-read.credit]\nurl = \"http://example.invalid/credits\"")
      "providers.p.usage-read.credit.url: url must be an absolute https:// URL"
  ; provider_case
      "providers.p.usage-read.credit.url on another host"
      (with_credentials
         "[providers.p.usage-read]\nshape = \"openrouter-key\"\nurl = \"https://example.invalid/key\"\n\
          [providers.p.usage-read.credit]\nurl = \"https://credits.example.test/credits\"")
      "providers.p.usage-read.credit.url: url host \"credits.example.test\" must be the provider endpoint host \"example.invalid\""
  ; model_case
      "the model's tools-support = \"yes\""
      "tools-support = \"yes\""
      "runtime.services.p.models.m.tools-support: tools-support must be a boolean"
  ; model_case
      "the model's thinking-support = \"yes\""
      "tools-support = true\nthinking-support = \"yes\""
      "runtime.services.p.models.m.thinking-support: thinking-support must be a boolean"
  ; model_case
      "the model's streaming = 1"
      "tools-support = true\nstreaming = 1"
      "runtime.services.p.models.m.streaming: streaming must be a boolean"
  ; capability_case
      "the model's supports-tool-choice = 1"
      "supports-tool-choice = 1"
      "runtime.services.p.models.m.capabilities.supports-tool-choice: supports-tool-choice must \
       be a boolean"
  ; capability_case
      "the model's supports-document-input = 1"
      "supports-document-input = 1"
      "runtime.services.p.models.m.capabilities.supports-document-input: supports-document-input \
       must be a boolean"
  ; capability_case
      "the model's emits-usage-tokens = 1"
      "emits-usage-tokens = 1"
      "runtime.services.p.models.m.capabilities.emits-usage-tokens: emits-usage-tokens must be a \
       boolean"
  ; capability_case
      "the model's max-output-tokens = \"x\""
      "max-output-tokens = \"x\""
      "runtime.services.p.models.m.capabilities.max-output-tokens: max-output-tokens must be an \
       integer"
  ; step_case
      "the step's preserve-thinking = 1"
      "preserve-thinking = 1"
      "runtime.orders.main.steps.1.preserve-thinking: preserve-thinking must be a boolean"
  ; step_case
      "the step's effort = 1"
      "effort = 1"
      "runtime.orders.main.steps.1.effort: effort must be a string"
  ; { label = "exec.ssh.endpoints.e.host = 1"
    ; toml =
        account well_typed_provider
        ^ "\n[exec.ssh.endpoints.e]\nhost = 1\nuser = \"u\"\n"
    ; refusal_names = "exec.ssh.endpoints.e.host: host must be a string"
    }
  ; { label = "providers = 1"
    ; toml = "providers = 1\n\n[runtime]\ndefault = \"main\"\n"
    ; refusal_names = "providers: [providers] must be a TOML table"
    }
  ]
;;

(* What an account is refused for once its order asks it for a model. *)
let account_refusal provider =
  match Runtime_toml.parse_string (order ~provider ()) with
  | Error errors ->
    failf "expected the file to parse: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors))
  | Ok config ->
    (match
       List.map
         (Runtime_adapter.materialize_provider_binding
            ~construction:(Runtime_adapter.create_construction ())
            config)
         config.bindings
     with
     | [ Error refusal ] -> refusal
     | [ Ok _ ] -> fail "expected the account to be refused, it was taken"
     | several -> failf "expected one model, the file has %d" (List.length several))
;;

(* An address can hold a key, and a refusal reaches the log and the screens. *)
let test_a_refusal_repeats_no_address () =
  let planted = "planted-key" in
  let usage_read ?(endpoint = "https://example.invalid/v1") url =
    Printf.sprintf
      "protocol = \"openai-compatible-http\"\nendpoint = \"%s\"\n%s"
      endpoint
      (with_credentials
         (Printf.sprintf
            "[providers.p.usage-read]\nshape = \"ollama-balance\"\nurl = \"%s\""
            url))
  in
  let judges ~key_env destinations =
    let judge = Printf.sprintf "{ endpoint = %S, model = \"m\", api_key_env = %S }" in
    Printf.sprintf
      "%s\n[typesafeai]\ndestinations = [%s]"
      well_typed_provider
      (String.concat ", " (List.map (fun endpoint -> judge endpoint key_env) destinations))
  in
  let repeats_nothing ~setting refusal =
    check bool (Printf.sprintf "%s is named in: %s" setting refusal) true
      (String_util.contains_substring refusal setting);
    check bool (Printf.sprintf "nothing of it is in: %s" refusal) false
      (String_util.contains_substring refusal planted)
  in
  List.iter
    (fun (setting, lines) -> repeats_nothing ~setting (load_errors (account lines)))
    [ "usage-read.url", usage_read ("http://example.invalid/usage?key=" ^ planted)
    ; "usage-read.url", usage_read ("https://usage.example.test/usage?key=" ^ planted)
    ; ( "usage-read.url"
      , usage_read ~endpoint:("/v1?key=" ^ planted) "https://example.invalid/usage" )
    ; ( "healthcheck"
      , well_typed_provider
        ^ Printf.sprintf
            "\n[providers.p.healthcheck]\npath = \"https://example.invalid?key=%s\""
            planted )
    ; ( "request-path"
      , well_typed_provider ^ Printf.sprintf "\nrequest-path = \"/v1?key=%s\"" planted )
    ; ( "api_key_env"
      , judges ~key_env:("Bearer " ^ planted) [ "https://judge.example.test" ] )
    ; ( "typesafeai.destinations"
      , let address = "https://judge.example.test?key=" ^ planted in
        judges ~key_env:"JUDGE_KEY" [ address; address ] )
    ];
  repeats_nothing ~setting:"request-path"
    (account_refusal
       (well_typed_provider
        ^ Printf.sprintf "\nrequest-path = \"/%s/chat/completions\"\nstore = true" planted));
  match Runtime_external_mcp_server.declare ~name:"docs" ~url:("docs.example.test/" ^ planted) with
  | Error refusal -> repeats_nothing ~setting:"server URL" refusal
  | Ok _ -> fail "expected the server to be refused, it was taken"
;;

let test_of_case { label; toml; refusal_names } =
  test_case label `Quick (fun () ->
    let errors = load_errors toml in
    check bool
      (Printf.sprintf "the refusal names %s (got: %s)" refusal_names errors)
      true
      (String_util.contains_substring errors refusal_names))
;;

(* A well-formed [usage-read] reaches the provider record as its variant. *)
let test_usage_read_parses_to_the_shape () =
  let toml =
    account
      (well_typed_provider ^ "\n"
       ^ with_credentials
           "[providers.p.usage-read]\nshape = \"zai-quota-limit\"\n\
            url = \"https://example.invalid/api/monitor/usage/quota/limit\"")
  in
  match Runtime_toml.parse_string toml with
  | Error errors ->
    failf
      "expected the config to load: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors))
  | Ok config ->
    let provider = List.find (fun (p : Runtime_schema.provider) -> p.id = "p") config.providers in
    check bool "usage_read" true
      (Option.equal
         Runtime_schema.equal_usage_read
         provider.usage_read
         (Some
            { Runtime_schema.shape = Zai_quota_limit
            ; url = "https://example.invalid/api/monitor/usage/quota/limit"
            ; refresh_s = None
            ; credit_url = None
            }))
;;

(* A declared [refresh-s] reaches the record as its seconds. *)
let test_usage_read_carries_its_refresh_period () =
  let toml =
    account
      (well_typed_provider ^ "\n"
       ^ with_credentials
           "[providers.p.usage-read]\nshape = \"openrouter-key\"\n\
            url = \"https://example.invalid/api/v1/key\"\nrefresh-s = 600.0")
  in
  match Runtime_toml.parse_string toml with
  | Error errors ->
    failf
      "expected the config to load: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors))
  | Ok config ->
    let provider = List.find (fun (p : Runtime_schema.provider) -> p.id = "p") config.providers in
    check (option (float 0.0)) "refresh_s" (Some 600.0)
      (Option.bind provider.usage_read (fun (read : Runtime_schema.usage_read) -> read.refresh_s))
;;

let test_usage_read_carries_credit_url () =
  let toml =
    account
      (well_typed_provider ^ "\n"
       ^ with_credentials
           "[providers.p.usage-read]\nshape = \"openrouter-key\"\n\
            url = \"https://example.invalid/api/v1/key\"\nrefresh-s = 600.0\n\
            [providers.p.usage-read.credit]\nurl = \"https://example.invalid/api/v1/credits\"")
  in
  match Runtime_toml.parse_string toml with
  | Error errors ->
    failf
      "expected the config to load: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.message) errors))
  | Ok config ->
    let provider = List.find (fun (p : Runtime_schema.provider) -> p.id = "p") config.providers in
    match provider.usage_read with
    | None -> fail "usage-read was not parsed"
    | Some read ->
      check (option string) "the auxiliary Credit URL" (Some "https://example.invalid/api/v1/credits")
        read.credit_url;
      check (option (float 0.0)) "the shared refresh period" (Some 600.0) read.refresh_s
;;

let () =
  run
    "runtime_toml_wrong_typed_keys"
    [ "a wrong-typed leaf is a refusal that names the key", List.map test_of_case cases
    ; ( "usage-read"
      , [ test_case "a declared usage-read parses to its shape" `Quick
            test_usage_read_parses_to_the_shape
        ; test_case "a refusal repeats no address" `Quick test_a_refusal_repeats_no_address
        ; test_case "a declared usage-read carries its refresh period" `Quick
            test_usage_read_carries_its_refresh_period
        ; test_case "a declared OpenRouter credit URL is carried" `Quick
            test_usage_read_carries_credit_url
        ] )
    ]
;;
