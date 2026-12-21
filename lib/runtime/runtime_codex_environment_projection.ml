let env_key entry =
  match String.index_opt entry '=' with
  | Some index -> String.sub entry 0 index
  | None -> entry
;;

let child_environment_key_allowed = function
  | "HOME"
  | "PATH"
  | "TMPDIR"
  | "CODEX_HOME"
  | "XDG_CONFIG_HOME"
  | "XDG_DATA_HOME"
  | "XDG_CACHE_HOME"
  | "SSL_CERT_FILE"
  | "SSL_CERT_DIR"
  | "LANG"
  | "LC_ALL"
  | "LC_CTYPE"
  | "TERM"
  | "NO_COLOR"
  | "OPENAI_API_KEY" | "OPENAI_BASE_URL" | "CODEX_API_KEY" | "CODEX_ACCESS_TOKEN"
  | "AWS_ACCESS_KEY_ID" | "AWS_SECRET_ACCESS_KEY" | "AWS_SESSION_TOKEN"
  | "AWS_REGION" | "AWS_DEFAULT_REGION" | "AWS_PROFILE"
  | "AWS_CONFIG_FILE" | "AWS_SHARED_CREDENTIALS_FILE" | "AWS_BEARER_TOKEN_BEDROCK" -> true
  | _ -> false
;;

let account_override_environment_key = function
  | "OPENAI_API_KEY" | "OPENAI_BASE_URL" | "CODEX_API_KEY" | "CODEX_ACCESS_TOKEN"
  | "AWS_ACCESS_KEY_ID" | "AWS_SECRET_ACCESS_KEY" | "AWS_SESSION_TOKEN"
  | "AWS_REGION" | "AWS_DEFAULT_REGION" | "AWS_PROFILE"
  | "AWS_CONFIG_FILE" | "AWS_SHARED_CREDENTIALS_FILE" | "AWS_BEARER_TOKEN_BEDROCK" ->
    true
  | _ -> false
;;

let normalize_key name = String.uppercase_ascii (String.trim name)

let catalog_provider_root_prefix raw_id =
  let norm =
    normalize_key raw_id
    |> String.map (fun c -> if Char.equal c '-' then '_' else c)
  in
  let root =
    match String.index_opt norm '_' with
    | Some idx when idx > 0 -> String.sub norm 0 idx
    | Some _ | None -> norm
  in
  match root with
  | "" | "OPENAI" | "CODEX" | "AWS" | "SSL" | "XDG" | "LC" | "NO" -> None
  | slug -> Some (slug ^ "_")
;;

let add_unique r v = if not (List.mem v !r) then r := v :: !r

(* Baseline provider prefixes derived once from the build-time embedded model
   catalog so a custom/minimal [Catalog_snapshot] publication (for example via
   [AGENT_CORE_MODEL_CATALOG]) can only strengthen the denylist, never shrink
   it. *)
let embedded_default_prefixes : string list Lazy.Mutexed.t =
  Lazy.Mutexed.from_fun (fun () ->
    match Llm_provider.Model_catalog.load_default () with
    | Error _ -> []
    | Ok catalog ->
      let prefixes = ref [] in
      List.iter
        (fun (entry : Llm_provider.Model_catalog.provider_entry) ->
           List.iter
             (fun id_or_alias ->
                Option.iter (add_unique prefixes) (catalog_provider_root_prefix id_or_alias))
             (entry.id :: entry.aliases))
        (Llm_provider.Model_catalog.provider_entries catalog);
      !prefixes)
;;

let catalog_denied_env_rules () =
  let entries = Llm_provider.Catalog_snapshot.(entries (current ())) in
  let exact_keys = ref [] in
  let prefixes = ref (Lazy.Mutexed.force embedded_default_prefixes) in
  List.iter
    (fun (entry : Llm_provider.Catalog_snapshot.entry) ->
       (match entry.authentication with
        | Llm_provider.Catalog_snapshot.Api_key_env env
        | Llm_provider.Catalog_snapshot.Setup_token_env env ->
          let upper = normalize_key env in
          if upper <> "" && not (account_override_environment_key upper)
          then add_unique exact_keys upper
        | Llm_provider.Catalog_snapshot.No_auth
        | Llm_provider.Catalog_snapshot.Caller_api_key -> ());
       List.iter
         (fun id_or_alias ->
            Option.iter (add_unique prefixes) (catalog_provider_root_prefix id_or_alias))
         (entry.id :: entry.aliases))
    entries;
  !exact_keys, !prefixes
;;

(* Strict denylist enforced even when a shared/untrusted [CODEX_HOME/config.toml]
   declares the variable in [model_providers.*.env_key] or [env_http_headers].
   Provider prefixes and explicit auth env vars are derived from the union of
   the embedded default model catalog and the live [Llm_provider.Catalog_snapshot]
   SSOT so newly registered catalog providers are blocked automatically while
   custom catalogs can never shrink baseline coverage or block allowed OS/TLS/
   OpenAI/Codex/AWS environment keys. *)
let is_denied_environment_key ~catalog_exact ~catalog_prefixes name =
  let upper = normalize_key name in
  List.mem upper catalog_exact
  || (not (child_environment_key_allowed upper)
      && List.exists (fun prefix -> String.starts_with ~prefix upper) catalog_prefixes)
  || String.starts_with ~prefix:"MASC_" upper
  || String.starts_with ~prefix:"LD_" upper
  || String.starts_with ~prefix:"DYLD_" upper
  || String.starts_with ~prefix:"SLACK_" upper
  || String.starts_with ~prefix:"DISCORD_" upper
  || String.starts_with ~prefix:"ANTHROPIC_" upper
  || String.starts_with ~prefix:"GOOGLE_" upper
  || String.starts_with ~prefix:"VERTEX_" upper
  || String.starts_with ~prefix:"MOONSHOT_" upper
  || String.starts_with ~prefix:"ELEVENLABS_" upper
  || String.starts_with ~prefix:"BASH_FUNC_" upper
  ||
  match upper with
  | "GH_TOKEN"
  | "GITHUB_TOKEN"
  | "GH_ENTERPRISE_TOKEN"
  | "GITHUB_PAT"
  | "NPM_TOKEN"
  | "PYPI_TOKEN"
  | "OPAM_TOKEN"
  | "SSH_AUTH_SOCK"
  | "SSH_AGENT_PID"
  | "BASH_ENV"
  | "ENV"
  | "ZDOTDIR"
  | "PYTHONSTARTUP"
  | "NODE_OPTIONS"
  | "PERL5OPT"
  | "RUBYOPT"
  | "GCONV_PATH"
  | "IFS" -> true
  | _ -> false
;;

let project ~explicit_account ~home ~configured environment =
  let catalog_exact, catalog_prefixes = catalog_denied_env_rules () in
  let is_denied = is_denied_environment_key ~catalog_exact ~catalog_prefixes in
  let configured = List.filter (fun name -> not (is_denied name)) configured in
  environment
  |> Array.to_list
  |> List.filter (fun entry ->
    let name = env_key entry in
    name <> "CODEX_HOME"
    && not (is_denied name)
    && (not explicit_account
        || not (account_override_environment_key name)
        || List.mem name configured)
    && (child_environment_key_allowed name || List.mem name configured))
  |> fun entries ->
    Option.fold ~none:entries ~some:(fun path -> ("CODEX_HOME=" ^ path) :: entries) home
  |> Array.of_list
;;
