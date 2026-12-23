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
   catalog so a custom/minimal [Catalog_snapshot] publication can only
   strengthen the denylist, never shrink it. *)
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

let catalog_denied_prefixes () =
  let entries = Llm_provider.Catalog_snapshot.(entries (current ())) in
  let prefixes = ref (Lazy.Mutexed.force embedded_default_prefixes) in
  List.iter
    (fun (entry : Llm_provider.Catalog_snapshot.entry) ->
       List.iter
         (fun id_or_alias ->
            Option.iter (add_unique prefixes) (catalog_provider_root_prefix id_or_alias))
         (entry.id :: entry.aliases))
    entries;
  !prefixes
;;

(* Exact credential variable names derived from MASC's shipped credential SSOTs
   ([Runtime_model_services.shipped] and [Web_search_provider]), excluding
   allowed OS/TLS/OpenAI/Codex/AWS keys. *)
let ssot_denied_exact_keys : string list Lazy.Mutexed.t =
  Lazy.Mutexed.from_fun (fun () ->
    let keys = ref [] in
    let record raw =
      let upper = normalize_key raw in
      if not (String.equal upper "") && not (child_environment_key_allowed upper)
      then add_unique keys upper
    in
    List.iter
      (fun (row : Runtime_model_services.t) ->
         match row.way with
         | Runtime_model_services.Key { variable; page = _; billing = _ } ->
           record variable
         | Runtime_model_services.Login | Runtime_model_services.Open -> ())
      (Runtime_model_services.shipped ()).services;
    List.iter
      (fun provider ->
         match Web_search_provider.admission provider with
         | Web_search_provider.Api_key names -> List.iter record names
         | Web_search_provider.Address_set -> ())
      Web_search_provider.all;
    !keys)
;;

(* Strict denylist enforced even when a shared/untrusted [CODEX_HOME/config.toml]
   declares the variable in [model_providers.*.env_key] or [env_http_headers].
   Provider prefixes come from the ids and aliases of the embedded default model
   catalog and the live [Llm_provider.Catalog_snapshot] together, and exact
   credential names come from [Runtime_model_services.shipped] and
   [Web_search_provider], so a key that does not start with its provider's id
   (such as [CO_API_KEY]) or belongs to a custom catalog provider is blocked too,
   while no catalog can shrink the baseline or block an allowed OS/TLS/OpenAI/
   Codex/AWS key. Non-catalog connector, 1Password, and web-search prefixes are
   denied alongside them. The home of a person's account may ask for none
   ([Runtime_account_access.Home_asks_for_environment]). *)
let is_denied_environment_key ~catalog_prefixes ~ssot_exact name =
  let upper = normalize_key name in
  (not (child_environment_key_allowed upper)
   && (List.mem upper ssot_exact
       || List.exists (fun prefix -> String.starts_with ~prefix upper) catalog_prefixes))
  || String.starts_with ~prefix:"MASC_" upper
  || String.starts_with ~prefix:"LD_" upper
  || String.starts_with ~prefix:"DYLD_" upper
  || String.starts_with ~prefix:"SLACK_" upper
  || String.starts_with ~prefix:"DISCORD_" upper
  || String.starts_with ~prefix:"TELEGRAM_" upper
  || String.starts_with ~prefix:"OP_" upper
  || String.starts_with ~prefix:"BRAVE_" upper
  || String.starts_with ~prefix:"TAVILY_" upper
  || String.starts_with ~prefix:"EXA_" upper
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
  let is_denied =
    is_denied_environment_key
      ~catalog_prefixes:(catalog_denied_prefixes ())
      ~ssot_exact:(Lazy.Mutexed.force ssot_denied_exact_keys)
  in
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
