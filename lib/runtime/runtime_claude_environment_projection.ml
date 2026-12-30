let tool_search_setting = "ENABLE_TOOL_SEARCH=true"
let profile_directory_variable = "ANTHROPIC_CONFIG_DIR"
let profile_directory_name = "anthropic"
let profile_directory ~account_home = Filename.concat account_home profile_directory_name
let api_key_variable = "ANTHROPIC_API_KEY"

(* The 2.1.283 bundle reads a provider switch as on only for "1", "true",
   "yes" or "on", ignoring case and surrounding space. *)
let switch_on value =
  List.mem (String.lowercase_ascii (String.trim value)) [ "1"; "true"; "yes"; "on" ]
;;

(* What Claude Code reads for Amazon Bedrock and for its Mantle endpoint,
   which signs with the same AWS credentials
   (code.claude.com/docs/en/amazon-bedrock, read 2026-12-30). *)
let bedrock_names =
  [ "ANTHROPIC_BEDROCK_BASE_URL"; "CLAUDE_CODE_SKIP_BEDROCK_AUTH"
  ; "AWS_ACCESS_KEY_ID"; "AWS_SECRET_ACCESS_KEY"; "AWS_SESSION_TOKEN"
  ; "AWS_REGION"; "AWS_DEFAULT_REGION"; "AWS_PROFILE"
  ; "AWS_CONFIG_FILE"; "AWS_SHARED_CREDENTIALS_FILE"; "AWS_BEARER_TOKEN_BEDROCK"
  ]
;;

let vertex_names =
  [ "ANTHROPIC_VERTEX_BASE_URL"; "ANTHROPIC_VERTEX_PROJECT_ID"; "CLOUD_ML_REGION"
  ; "CLAUDE_CODE_SKIP_VERTEX_AUTH"
  ; "GOOGLE_APPLICATION_CREDENTIALS"; "GOOGLE_CLOUD_PROJECT"
  ]
;;

let foundry_names =
  [ "ANTHROPIC_FOUNDRY_API_KEY"; "ANTHROPIC_FOUNDRY_RESOURCE"
  ; "ANTHROPIC_FOUNDRY_BASE_URL"; "CLAUDE_CODE_SKIP_FOUNDRY_AUTH"
  ; "AZURE_TENANT_ID"; "AZURE_CLIENT_ID"; "AZURE_CLIENT_SECRET"
  ]
;;

(* The switch that turns a cloud provider on, and the names read only then. *)
let cloud_providers =
  [ "CLAUDE_CODE_USE_BEDROCK", bedrock_names
  ; "CLAUDE_CODE_USE_VERTEX", vertex_names
  ; "CLAUDE_CODE_USE_FOUNDRY", foundry_names
  ; "CLAUDE_CODE_USE_MANTLE", bedrock_names
  ]
;;

let provider_switches = List.map fst cloud_providers

let base_names =
  [ "HOME"
  ; "USER"
  ; "PATH"
  ; "TMPDIR"
  ; "XDG_CONFIG_HOME"
  ; "XDG_DATA_HOME"
  ; "XDG_CACHE_HOME"
  ; "SSL_CERT_FILE"
  ; "SSL_CERT_DIR"
  ; "LANG"
  ; "LC_ALL"
  ; "LC_CTYPE"
  ; "TERM"
  ; "NO_COLOR"
  ]
;;

let account_names =
  [ "CLAUDE_CONFIG_DIR"
  ; api_key_variable; "ANTHROPIC_AUTH_TOKEN"; "ANTHROPIC_BASE_URL"
  ; "ANTHROPIC_CUSTOM_HEADERS"; "ANTHROPIC_MODEL"
  ; "ANTHROPIC_DEFAULT_OPUS_MODEL"; "ANTHROPIC_DEFAULT_SONNET_MODEL"
  ; "ANTHROPIC_DEFAULT_HAIKU_MODEL"; "ANTHROPIC_SMALL_FAST_MODEL"
  ; "CLAUDE_CODE_OAUTH_TOKEN"
  ]
;;

type account =
  | Declared
  | Undeclared of { server_value : string -> string option }

let inherited_names = function
  | Declared -> base_names
  | Undeclared { server_value } ->
    let used (switch, names) =
      match server_value switch with
      | Some value when switch_on value -> names
      | Some _ | None -> []
    in
    (* Bedrock and Mantle share their names, and a child takes a name once. *)
    base_names @ account_names @ provider_switches
    @ List.sort_uniq String.compare (List.concat_map used cloud_providers)
;;

let of_inherited ~account_home inherited =
  (* Claude Code loads the auto-memory index kept for its working directory
     (~/.claude/projects/<cwd>/memory/MEMORY.md) into every session. A Keeper
     runs with the operator's base path as its working directory, so without
     this it read the operator's own memory index -- notes from unrelated
     work and personal details -- on every session. --setting-sources ""
     does not cover this; the environment switch does (measured with Claude
     Code 2.1.282: the `instructions` attachment carrying MEMORY.md is gone). *)
  ("CLAUDE_CODE_ENTRYPOINT=masc"
   :: "CLAUDE_AGENT_SDK_VERSION=masc-ocaml"
   :: "CLAUDE_CODE_DISABLE_AUTO_MEMORY=1"
   :: tool_search_setting
   :: (match account_home with None -> inherited
       | Some home ->
         (* Claude Code also reads a credential outside CLAUDE_CONFIG_DIR: the
            active Anthropic profile, in ANTHROPIC_CONFIG_DIR, else under
            XDG_CONFIG_HOME, else under HOME. A declared account keeps the
            HOME of the server, so without this the child read the profile of
            the server's OS user, and a Console sign-in without an API key
            made under one declared account was the profile of every other. *)
         ("CLAUDE_CONFIG_DIR=" ^ home)
         :: (profile_directory_variable ^ "=" ^ profile_directory ~account_home:home)
         :: inherited))
  |> Array.of_list
;;
