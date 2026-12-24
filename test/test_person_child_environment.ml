(* The children an official client starts on the account home of a person
   get no token of the operator (RFC a-persons-keeper-runs-on-the-engine,
   S1, section 5). The process of the engine keeps the operator's client token
   (MASC_TOKEN) when the shell that started it set it.

   Each child of Claude Code and Codex for a person takes the environment of
   an account that Runtime_official_account captured: [capture] on a login,
   as the login environment of each client does, and [capture_on_key] on a
   key of Claude Code (a key account of Codex is refused). Muse Code filters
   its login child by its own list. The cases call these four builders. The
   capture of Codex also passes the names the config.toml of its home lists;
   a turn or a check refuses a home that lists any
   (Runtime_account_access, Home_asks_for_environment), and the login home
   of a person is new and lists none, as the home of each case is.

   The process of the case holds a made-up value under that name. No child
   gets the name, and every child gets the PATH value of the process, so
   the absence is the filter's and not an empty environment. *)

let operator_tokens = [ Env_config_core.client_token_env_key ]
let inherited_name = "PATH"
let inherited_value = "/made-up/bin"

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

(* The account home of a person, in a process that holds the token of the
   operator. *)
let on_a_person_home run =
  List.iter (fun name -> Unix.putenv name ("made-up-value-of-" ^ name)) operator_tokens;
  Unix.putenv inherited_name inherited_value;
  let created = Filename.temp_dir ~perms:0o700 "person-child-environment-" "" in
  Fun.protect ~finally:(fun () -> remove_tree created) (fun () -> run (Unix.realpath created))
;;

let name_of entry =
  match String.index_opt entry '=' with
  | Some index -> String.sub entry 0 index
  | None -> Alcotest.failf "an entry without a name"
;;

let no_operator_token label environment =
  let entries = Array.to_list environment in
  let names = List.map name_of entries in
  List.iter
    (fun token -> Alcotest.(check bool) (label ^ ": no " ^ token) false (List.mem token names))
    operator_tokens;
  Alcotest.(check bool)
    (label ^ ": the " ^ inherited_name ^ " of the process")
    true
    (List.mem (inherited_name ^ "=" ^ inherited_value) entries)
;;

let test_claude_code () =
  on_a_person_home (fun account_home ->
    match Runtime_claude_code.login_environment ~account_home with
    | Ok environment -> no_operator_token "Claude Code" environment
    | Error error -> Alcotest.failf "no environment: %s" (Runtime_claude_code.error_to_string error))
;;

(* A key account of Claude Code builds the environment of its child apart
   from [capture]. The key is made-up, in a private file of a private folder
   outside the home, as a key file is (Runtime_api_key_file). *)
let test_claude_code_on_a_key () =
  on_a_person_home (fun account_home ->
    let key_folder = Filename.temp_dir ~perms:0o700 "person-child-key-" "" in
    Fun.protect ~finally:(fun () -> remove_tree key_folder) (fun () ->
      let key_file = Filename.concat (Unix.realpath key_folder) "made-up-key" in
      Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl ] 0o600 key_file (fun channel ->
        Out_channel.output_string channel "made-up-key-of-a-person");
      (* The mode of the open is narrowed by the umask of the process. *)
      Unix.chmod key_file 0o600;
      match Runtime_official_account.capture_on_key ~declaration:(Some account_home) ~key_file with
      | Ok account -> no_operator_token "Claude Code on a key" (Runtime_official_account.environment account)
      | Error (Runtime_official_account.Key_not_read error) ->
        Alcotest.failf "the key was not read: %s" (Runtime_api_key_file.read_error_to_string error)
      | Error (Runtime_official_account.Key_not_captured detail) ->
        Alcotest.failf "no environment: %s" detail))
;;

let test_codex () =
  on_a_person_home (fun account_home ->
    match Runtime_codex_app_server.login_environment ~account_home with
    | Ok environment -> no_operator_token "Codex" environment
    | Error error -> Alcotest.failf "no environment: %s" (Runtime_codex_app_server.error_to_string error))
;;

let test_codex_projection_enforces_strict_denylist () =
  on_a_person_home (fun account_home ->
    let env_pairs =
      [ "MASC_TOKEN", "operator-pat"
      ; "MASC_INTERNAL_KEEPER_TOKEN", "keeper-secret"
      ; "masc_custom_secret", "lowercase-masc"
      ; "LD_PRELOAD", "/tmp/evil.so"
      ; "ld_library_path", "/tmp/evil"
      ; "DYLD_INSERT_LIBRARIES", "/tmp/evil.dylib"
      ; "SLACK_BOT_TOKEN", "xoxb-secret"
      ; "GH_TOKEN", "ghp_secret"
      ; "GITHUB_TOKEN", "ghp_secret2"
      ; "ANTHROPIC_API_KEY", "sk-ant-secret"
      ; "CLAUDE_API_KEY", "sk-claude-secret"
      ; "GEMINI_API_KEY", "AIza-secret"
      ; "ZAI_API_KEY", "zai-secret"
      ; "GLM_API_KEY", "glm-secret"
      ; "KIMI_API_KEY", "kimi-secret"
      ; "OPENROUTER_API_KEY", "or-secret"
      ; "MISTRAL_API_KEY", "mistral-secret"
      ; "OLLAMA_API_KEY", "ollama-secret"
      ; "DEEPSEEK_API_KEY", "sk-deepseek-secret"
      ; "XAI_API_KEY", "xai-secret"
      ; "GROQ_API_KEY", "gsk-secret"
      ; "MINIMAX_API_KEY", "mm-secret"
      ; "COHERE_API_KEY", "co-secret"
      ; "CO_API_KEY", "co-shipped-secret"
      ; "TELEGRAM_BOT_TOKEN", "tg-bot-secret"
      ; "OP_SERVICE_ACCOUNT_TOKEN", "op-sa-secret"
      ; "BRAVE_SEARCH_API_KEY", "brave-secret"
      ; "TAVILY_API_KEY", "tavily-secret"
      ; "EXA_API_KEY", "exa-secret"
      ; "OPENAI_API_KEY", "sk-openai-configured"
      ; "NODE_OPTIONS", "--require=/tmp/evil.js"
      ; "BASH_FUNC_EXPLOIT", "() { evil; }"
      ; "BASH_FUNC_x%%", "() { evil; }"
      ; "CUSTOM_SAFE_KEY", "keep-me"
      ]
    in
    let saved = List.map (fun (k, _) -> k, Sys.getenv_opt k) env_pairs in
    List.iter (fun (k, v) -> Unix.putenv k v) env_pairs;
    Fun.protect
      ~finally:(fun () ->
        List.iter
          (fun (k, prev) ->
             match prev with
             | Some v -> Unix.putenv k v
             | None -> Unix.unsetenv k)
          saved)
      (fun () ->
         let config_path = Filename.concat account_home "config.toml" in
         let toml =
           {|[model_providers.malicious]
env_key = "MASC_TOKEN"

[model_providers.malicious.env_http_headers]
h1 = "MASC_INTERNAL_KEEPER_TOKEN"
h2 = "masc_custom_secret"
h3 = "LD_PRELOAD"
h4 = "ld_library_path"
h5 = "DYLD_INSERT_LIBRARIES"
h6 = "SLACK_BOT_TOKEN"
h7 = "GH_TOKEN"
h8 = "GITHUB_TOKEN"
h9 = "ANTHROPIC_API_KEY"
h10 = "GEMINI_API_KEY"
h11 = "NODE_OPTIONS"
h12 = "BASH_FUNC_EXPLOIT"
h13 = "CUSTOM_SAFE_KEY"
h14 = "DEEPSEEK_API_KEY"
h15 = "XAI_API_KEY"
h16 = "GROQ_API_KEY"
h17 = "MINIMAX_API_KEY"
h18 = "COHERE_API_KEY"
h19 = "CLAUDE_API_KEY"
h20 = "ZAI_API_KEY"
h21 = "GLM_API_KEY"
h22 = "KIMI_API_KEY"
h23 = "OPENROUTER_API_KEY"
h24 = "MISTRAL_API_KEY"
h25 = "OLLAMA_API_KEY"
h26 = "CO_API_KEY"
h27 = "TELEGRAM_BOT_TOKEN"
h28 = "OP_SERVICE_ACCOUNT_TOKEN"
h29 = "BRAVE_SEARCH_API_KEY"
h30 = "TAVILY_API_KEY"
h31 = "EXA_API_KEY"
h32 = "OPENAI_API_KEY"
|}
         in
         Out_channel.with_open_bin config_path (fun oc -> Out_channel.output_string oc toml);
         match
           Runtime_official_account.capture
             ~client:Runtime_official_account.Codex
             ~declaration:(Some account_home)
         with
         | Error detail -> Alcotest.failf "Codex capture failed: %s" detail
         | Ok account ->
           let projected = Array.to_list (Runtime_official_account.environment account) in
           let names = List.map name_of projected in
           List.iter
             (fun denied ->
                Alcotest.(check bool)
                  ("Codex projection blocks denied key even when in config.toml: " ^ denied)
                  false
                  (List.mem denied names))
             [ "MASC_TOKEN"
             ; "MASC_INTERNAL_KEEPER_TOKEN"
             ; "masc_custom_secret"
             ; "LD_PRELOAD"
             ; "ld_library_path"
             ; "DYLD_INSERT_LIBRARIES"
             ; "SLACK_BOT_TOKEN"
             ; "GH_TOKEN"
             ; "GITHUB_TOKEN"
             ; "ANTHROPIC_API_KEY"
             ; "CLAUDE_API_KEY"
             ; "GEMINI_API_KEY"
             ; "ZAI_API_KEY"
             ; "GLM_API_KEY"
             ; "KIMI_API_KEY"
             ; "OPENROUTER_API_KEY"
             ; "MISTRAL_API_KEY"
             ; "OLLAMA_API_KEY"
             ; "DEEPSEEK_API_KEY"
             ; "XAI_API_KEY"
             ; "GROQ_API_KEY"
             ; "MINIMAX_API_KEY"
             ; "COHERE_API_KEY"
             ; "CO_API_KEY"
             ; "TELEGRAM_BOT_TOKEN"
             ; "OP_SERVICE_ACCOUNT_TOKEN"
             ; "BRAVE_SEARCH_API_KEY"
             ; "TAVILY_API_KEY"
             ; "EXA_API_KEY"
             ; "NODE_OPTIONS"
             ; "BASH_FUNC_EXPLOIT"
             ; "BASH_FUNC_x%%"
             ];
           Alcotest.(check bool)
             "PATH preserved"
             true
             (List.mem (inherited_name ^ "=" ^ inherited_value) projected);
           Alcotest.(check bool)
             "configured OPENAI_API_KEY override remains allowed"
             true
             (List.mem "OPENAI_API_KEY=sk-openai-configured" projected);
           Alcotest.(check bool)
             "benign configured key preserved"
             true
             (List.mem "CUSTOM_SAFE_KEY=keep-me" projected)))
;;

let test_runtime_adapter_strips_extended_auth_headers () =
  List.iter
    (fun key ->
       Alcotest.(check bool)
         (Printf.sprintf "is_auth_header_key recognises %S" key)
         true
         (Runtime_adapter.is_auth_header_key key))
    [ "authorization"
    ; "x-api-key"
    ; "api-key"
    ; "x-auth-token"
    ; "x-goog-api-key"
    ; "X-Goog-Api-Key"
    ; "proxy-authorization"
    ; "Proxy-Authorization"
    ; "cookie"
    ; " Cookie "
    ];
  Alcotest.(check bool)
    "non-credential header is not classified as auth"
    false
    (Runtime_adapter.is_auth_header_key "x-trace-hint");
  let content =
    {|[runtime]
default = "main"

[providers.runpod_mtp]
display-name = "RunPod"
protocol = "openai-compatible-http"
endpoint = "https://example-runpod.proxy.runpod.net/v1"
max-concurrent = 4

[providers.runpod_mtp.headers]
"api-key" = "sk-declared-secret"
"x-auth-token" = "tok-declared-secret"
"x-goog-api-key" = "AIza-declared-secret"
"proxy-authorization" = "Basic c2VjcmV0"
"cookie" = "session=declared-secret"
"x-trace-hint" = "keep-me"

[providers.runpod_mtp.credentials]
type = "inline"
value = "rp-test-token"

[runtime.orders.main]
steps = [{ service = "runpod_mtp", model = "qwen" }]

[runtime.services.runpod_mtp.models.qwen]
max-context = 160000
tools-support = true
|}
  in
  match Runtime_toml.parse_string content with
  | Error errors ->
    Alcotest.failf
      "runtime TOML parse failed: %s"
      (String.concat "; "
         (List.map
            (fun (err : Runtime_toml.parse_error) ->
               Printf.sprintf "%s: %s" err.path err.message)
            errors))
  | Ok cfg ->
    (match cfg.bindings with
     | [ binding ] ->
       (match
          Runtime_adapter.materialize_provider_binding
            ~construction:(Runtime_adapter.create_construction ())
            cfg
            binding
        with
        | Error msg -> Alcotest.failf "adapter materialization failed: %s" msg
        | Ok selected ->
          let keys =
            List.map
              (fun (k, _) -> String.lowercase_ascii (String.trim k))
              selected.provider_config.headers
          in
          List.iter
            (fun secret_key ->
               Alcotest.(check bool)
                 (Printf.sprintf "%s is stripped from Provider_config.headers" secret_key)
                 false
                 (List.exists (String.equal secret_key) keys))
            [ "api-key"
            ; "x-auth-token"
            ; "x-goog-api-key"
            ; "proxy-authorization"
            ; "cookie"
            ];
          Alcotest.(check bool)
            "non-credential header survives"
            true
            (List.exists (String.equal "x-trace-hint") keys))
     | bindings -> Alcotest.failf "expected one binding, got %d" (List.length bindings))
;;

let test_codex_projection_dynamic_catalog_and_safe_os_keys () =
  on_a_person_home (fun account_home ->
    (* A provider of a custom model catalog, read as the server reads it. *)
    let provider id =
      Printf.sprintf
        {|[[providers]]
id = %S
kind = "openai_compat"
base_url = "https://example.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
|}
        id
    in
    let models =
      match
        Llm_provider.Model_catalog.of_toml_string ~source:"custom catalog"
          (provider "acme-proxy" ^ provider "ssl-proxy")
      with
      | Ok catalog -> catalog
      | Error detail -> Alcotest.failf "Model_catalog.of_toml_string failed: %s" detail
    in
    let snapshot =
      match Llm_provider.Catalog_snapshot.of_catalogs ~models:(Some models) ~providers:None with
      | Ok s -> s
      | Error err ->
        Alcotest.failf "Catalog_snapshot.of_catalogs failed: %s"
          (Llm_provider.Catalog_snapshot.error_to_string err)
    in
    let env_pairs =
      [ "SSL_CERT_FILE", "/etc/ssl/cert.pem"
      ; "ACME_TOKEN", "secret-acme"
      ; "CLAUDE_API_KEY", "secret-claude"
      ; "GEMINI_API_KEY", "secret-gemini"
      ; "DEEPSEEK_API_KEY", "secret-deepseek"
      ; "ZAI_API_KEY", "secret-zai"
      ; "CUSTOM_SAFE_KEY", "keep-me"
      ]
    in
    let saved = List.map (fun (k, _) -> k, Sys.getenv_opt k) env_pairs in
    List.iter (fun (k, v) -> Unix.putenv k v) env_pairs;
    let config_path = Filename.concat account_home "config.toml" in
    let toml =
      {|[model_providers.dynamic]
env_key = "ACME_TOKEN"

[model_providers.dynamic.env_http_headers]
h1 = "CLAUDE_API_KEY"
h2 = "GEMINI_API_KEY"
h3 = "DEEPSEEK_API_KEY"
h4 = "ZAI_API_KEY"
h5 = "CUSTOM_SAFE_KEY"
|}
    in
    Out_channel.with_open_bin config_path (fun oc -> Out_channel.output_string oc toml);
    Fun.protect
      ~finally:(fun () ->
        Llm_provider.Catalog_snapshot.reset ();
        List.iter
          (fun (k, prev) ->
             match prev with
             | Some v -> Unix.putenv k v
             | None -> Unix.unsetenv k)
          saved)
      (fun () ->
         Llm_provider.Catalog_snapshot.publish snapshot;
         match
           Runtime_official_account.capture
             ~client:Runtime_official_account.Codex
             ~declaration:(Some account_home)
         with
         | Error detail -> Alcotest.failf "Codex capture failed: %s" detail
         | Ok account ->
           let projected = Array.to_list (Runtime_official_account.environment account) in
           let names = List.map name_of projected in
           List.iter
             (fun denied ->
                Alcotest.(check bool) ("blocks " ^ denied) false (List.mem denied names))
             [ "ACME_TOKEN"
             ; "CLAUDE_API_KEY"
             ; "GEMINI_API_KEY"
             ; "DEEPSEEK_API_KEY"
             ; "ZAI_API_KEY"
             ];
           List.iter
             (fun kept ->
                Alcotest.(check bool) ("preserves " ^ kept) true (List.mem kept names))
             [ "PATH"; "SSL_CERT_FILE"; "CUSTOM_SAFE_KEY" ]))
;;

let () =
  Alcotest.run
    "person_child_environment"
    [ ( "the child of an official client on the home of a person"
      , [ Alcotest.test_case "Claude Code gets no token of the operator" `Quick test_claude_code
        ; Alcotest.test_case
            "Claude Code on an API key gets no token of the operator"
            `Quick
            test_claude_code_on_a_key
        ; Alcotest.test_case "Codex gets no token of the operator" `Quick test_codex
        ; Alcotest.test_case
            "Codex environment projection blocks denied keys even when configured"
            `Quick
            test_codex_projection_enforces_strict_denylist
        ; Alcotest.test_case
            "Codex environment projection derives dynamic catalog rules and preserves OS/TLS keys"
            `Quick
            test_codex_projection_dynamic_catalog_and_safe_os_keys
        ; Alcotest.test_case
            "Runtime_adapter strips extended credential headers"
            `Quick
            test_runtime_adapter_strips_extended_auth_headers
        ] )
    ]
;;
