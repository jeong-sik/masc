(* #39539: a provider's bindings are a top-level table named after its id, so
   a provider may not be called by the name of a table another reader owns.
   Before, only eleven names were refused and [voice], [tui], [turn] or
   [fusion] loaded as a provider whose bindings sat in that reader's table. *)

module Ns = Runtime_toml_namespace

let provider_named name =
  Printf.sprintf
    {|[providers.%s]
display-name = "Named after a table"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
|}
    name

let refused_at path errors =
  List.exists (fun (e : Runtime_toml.parse_error) -> e.path = path) errors

let test_connector_file_deadlines () =
  let check table key =
    match String.split_on_char '.' key with
    | [ name; _ ] ->
      Alcotest.(check bool) "recognized connector table" true (Ns.of_key name = Some table);
      Alcotest.(check bool) "owned by the settings registry" true
        (List.mem name Keeper_runtime_config.owned_namespaces)
    | _ -> Alcotest.failf "%s is not a file deadline under a table" key
  in
  check Ns.Discord_files Env_config_discord.upload_timeout_toml_key;
  check Ns.Slack_files Env_config_slack.upload_timeout_toml_key;
  check Ns.Slack_files Env_config_slack.download_deadline_toml_key
;;

let test_one_password_namespace_ssot () =
  Alcotest.(check bool) "one_password resolves to One_password" true
    (Ns.of_key "one_password" = Some Ns.One_password);
  Alcotest.(check string) "One_password key spelling" "one_password" (Ns.key Ns.One_password);
  Alcotest.(check string) "op_toml_key derived from One_password"
    (Ns.path Ns.One_password "op") Env_config_secret_refs.op_toml_key;
  Alcotest.(check string) "token_file_toml_key derived from One_password"
    (Ns.path Ns.One_password "service_account_token_file")
    Env_config_secret_refs.token_file_toml_key;
  Alcotest.(check string) "read_timeout_toml_key derived from One_password"
    (Ns.path Ns.One_password "read_timeout_sec")
    Env_config_secret_refs.read_timeout_toml_key
;;

(* [reserved_provider_ids] is the list the dashboard receives, so it must
   hold every table and be exactly what the loader refuses. *)
let test_no_provider_takes_a_table_another_reader_owns () =
  let names = Runtime_toml.reserved_provider_ids in
  List.iter
    (fun table ->
      Alcotest.(check bool) (Ns.key table ^ " is reserved") true
        (List.mem (Ns.key table) names))
    Ns.all;
  List.iter
    (fun owned ->
      Alcotest.(check bool) (owned ^ " is reserved") true (List.mem owned names))
    Keeper_runtime_config.owned_namespaces;
  Alcotest.(check bool) "the keeper settings' tables are among them" true
    (List.mem "turn" names && List.mem "keeper_settings" names);
  (* Each table has one owner, and the dashboard refuses a list that
     repeats a name. *)
  Alcotest.(check int) "no name is reserved twice" (List.length names)
    (List.length (List.sort_uniq String.compare names));
  List.iter
    (fun name ->
      match Runtime_toml.parse_string (provider_named name) with
      | Ok _ -> Alcotest.failf "a provider called %s was accepted" name
      | Error errors ->
        Alcotest.(check bool)
          (Printf.sprintf "%s is refused as a provider id" name)
          true
          (refused_at ("providers." ^ name) errors))
    names

(* Written out by hand. The loop above reads the same variant as the loader,
   so it would stay green if a table dropped out of it; these are the names
   #39539 found loading as providers. *)
let test_the_names_that_loaded_as_providers_are_refused () =
  List.iter
    (fun name ->
      match Runtime_toml.parse_string (provider_named name) with
      | Ok _ -> Alcotest.failf "a provider called %s was accepted" name
      | Error errors ->
        Alcotest.(check bool)
          (Printf.sprintf "%s is refused as a provider id" name)
          true
          (refused_at ("providers." ^ name) errors))
    [ "voice"; "fusion"; "tui"; "slack"; "discord"; "telegram"; "imessage"
    ; "repositories"; "browser"; "typesafeai"; "memory_os"; "keeper_settings"
    ; "turn"; "wire_capture"; "reactive"; "vision"
    ]

(* The same declaration under a name nobody reads loads, so the refusals
   above are about the name. *)
let test_a_name_no_reader_owns_is_a_provider () =
  match Runtime_toml.parse_string (provider_named "codex_second") with
  | Ok _ -> ()
  | Error errors ->
    Alcotest.failf "a plain provider id was refused: %s"
      (String.concat "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))

(* A model is named in a step and under its service, and an SSH endpoint under
   [exec.ssh.endpoints]; neither is a top-level table, so a table's name is
   theirs to use. [vision] is a keeper-settings namespace and a model id
   existing fixtures and scripts already declare. *)
let test_model_and_endpoint_ids_may_share_a_table_name () =
  let content =
    provider_named "first"
    ^ {|[runtime.orders.main]
steps = [{ service = "first", model = "vision" }, { service = "first", model = "turn" }]

[runtime.services.first.models.vision]
max-context = 1024
tools-support = true

[runtime.services.first.models.turn]
max-context = 1024
tools-support = true

[exec.ssh.endpoints.sandbox]
host = "builder.local"
user = "masc-exec"
remote_root = "/srv/masc/playground"
|}
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> ()
  | Error errors ->
    Alcotest.failf "model or endpoint ids named after a table were refused: %s"
      (String.concat "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))

let test_each_table_has_one_spelling () =
  let keys = List.map Ns.key Ns.all in
  Alcotest.(check int) "no two tables share a spelling" (List.length keys)
    (List.length (List.sort_uniq String.compare keys));
  List.iter
    (fun table ->
      Alcotest.(check bool) (Ns.key table ^ " reads back") true
        (Ns.of_key (Ns.key table) = Some table))
    Ns.all;
  Alcotest.(check bool) "another name is no table" true (Ns.of_key "codex_second" = None);
  Alcotest.(check string) "a path under a table" "runtime.lanes" (Ns.(path Runtime) "lanes")

let shared_model = {|[models.sol]
api-name = "gpt-6.1-sol"
max-context = 272000
tools-support = true
streaming = true
reasoning-effort = "high"
|}

let shared_providers = {|[providers.first]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-first"
model-set = "codex"
[providers.second]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-second"
model-set = "codex"
|}

let parse_config text =
  match Runtime_toml.parse_string text with
  | Ok config -> config
  | Error errors -> Alcotest.failf "configuration refused: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) ->
         e.path ^ ": " ^ e.message) errors))

let test_one_model_serves_two_accounts () =
  let config = parse_config
    (shared_model ^ shared_providers ^ {|[model_sets.codex]
models = ["sol"]
[runtime]
default = "first.sol"
[runtime.assignments]
worker = "second.sol"
|}) in
  Alcotest.(check int) "the model is declared once" 1 (List.length config.models);
  Alcotest.(check (list string)) "both accounts share its model id"
    ["first.sol"; "second.sol"]
    (List.sort String.compare (List.map Runtime_schema.binding_key config.bindings));
  Alcotest.(check (list (option string))) "the account homes stay separate"
    [Some "/tmp/codex-first"; Some "/tmp/codex-second"]
    (List.map (fun (p : Runtime_schema.provider) -> p.account_home) config.providers);
  Alcotest.(check bool) "the shared declaration carries High" true
    ((List.hd config.models).reasoning_effort = Some Llm_provider.Reasoning_effort.High);
  Alcotest.(check (option string)) "assignment resolves the second binding"
    (Some "second.sol") (List.assoc_opt "worker" config.keeper_assignments)

let test_a_model_added_to_the_set_reaches_every_account () =
  let config = parse_config
    (shared_model ^ shared_providers ^ {|[models.next]
api-name = "future-sol"
max-context = 272000
[model_sets.codex]
models = ["sol", "next"]
|}) in
  Alcotest.(check (list string)) "one list addition generates both new bindings"
    ["first.next"; "first.sol"; "second.next"; "second.sol"]
    (List.sort String.compare (List.map Runtime_schema.binding_key config.bindings))

(* [efforts] on [[models.wide]] expands one table into ids wide-low and
   wide-high. A binding reaches them through a set entry with efforts or a
   plain entry naming one id; either way its model keeps the table's key, so
   a settings screen puts the runtime under that model. *)
let test_an_effort_model_keeps_its_table_key () =
  let table_of (config : Runtime_schema.config) =
    List.sort compare
      (List.map
         (fun (b : Runtime_schema.binding) ->
            let model =
              List.find
                (fun (m : Runtime_schema.model_spec) -> String.equal m.id b.model_id)
                config.models
            in
            Runtime_schema.binding_key b, model.table_id)
         config.bindings)
  in
  let wide = {|[models.wide]
api-name = "wide"
max-context = 128000
efforts = ["low", "high"]
|} in
  Alcotest.(check (list (pair string string))) "a set entry with efforts"
    [ "first.sol", "sol"; "first.wide-high", "wide"; "first.wide-low", "wide";
      "second.sol", "sol"; "second.wide-high", "wide"; "second.wide-low", "wide" ]
    (table_of (parse_config (shared_model ^ shared_providers ^ wide ^ {|[model_sets.codex]
models = ["sol", { model = "wide", efforts = ["low", "high"] }]
|})));
  Alcotest.(check (list (pair string string))) "a plain entry naming one expanded id"
    [ "first.wide-low", "wide"; "second.wide-low", "wide" ]
    (table_of (parse_config (shared_providers ^ wide ^ {|[model_sets.codex]
models = ["wide-low"]
|})))

let codex_account name = Printf.sprintf {|[providers.%s]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-%s"
|} name name

let test_a_step_runs_on_each_account_of_its_service () =
  let text = codex_account "first" ^ codex_account "second" ^ {|[runtime]
default = "main"
[runtime.assignments]
worker = "second-only"
[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-6-sol", effort = "high" }]
[runtime.orders.second-only]
steps = [{ service = "codex", model = "gpt-6-sol", effort = "high", accounts = ["second"] }]
[runtime.services.codex]
accounts = ["first", "second"]
[runtime.services.codex.models.gpt-6-sol]
max-context = 272000
|} in
  let path = Filename.temp_file "shared-model-runtime-" ".toml" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun channel -> output_string channel text);
    match Runtime.load_list ~config_path:path with
    | Error failure -> Alcotest.fail (Runtime_config_error.to_diagnostic_text ~config_path:path failure)
    | Ok (runtimes, default, assignments, _, lanes) ->
      Alcotest.(check (list string)) "each account has its runtime of the step"
        ["first.gpt-6-sol-high"; "second.gpt-6-sol-high"]
        (List.sort String.compare (List.map (fun (r : Runtime_instance.t) -> r.id) runtimes));
      Alcotest.(check string) "the default order starts at the first account"
        "first.gpt-6-sol-high" default.id;
      Alcotest.(check (option (list string))) "the assignment reaches the account its order names"
        (Some ["second.gpt-6-sol-high"])
        (Option.bind (List.assoc_opt "worker" assignments) (fun order ->
           List.find_opt (fun lane -> String.equal (Runtime_lane.id lane) order) lanes)
         |> Option.map Runtime_lane.ordered_candidates);
      List.iter (fun (id, expected_home) ->
        let runtime = List.find (fun (r : Runtime_instance.t) -> r.id = id) runtimes in
        match runtime.execution with
        | Runtime_execution.Codex_app_server client ->
          Alcotest.(check string) (id ^ " declared account home") expected_home
            (Runtime_account_access.home client.account_home)
        | _ -> Alcotest.fail "the step's runtime changed execution protocol")
        [ "first.gpt-6-sol-high", "/tmp/codex-first"
        ; "second.gpt-6-sol-high", "/tmp/codex-second" ])

let test_explicit_binding_overrides_a_set_default () =
  let config = parse_config
    (shared_model ^ shared_providers ^ {|[model_sets.codex]
models = ["sol"]
[second.sol]
enabled = false
max-concurrent = 2
|}) in
  Alcotest.(check int) "the override does not create a duplicate" 2
    (List.length config.bindings);
  let second = List.find (fun (b : Runtime_schema.binding) -> b.provider_id = "second")
      config.bindings in
  Alcotest.(check bool) "disable is preserved" false second.enabled;
  Alcotest.(check (option int)) "binding-only policy is preserved" (Some 2)
    second.max_concurrent

let test_a_binding_remembers_the_table_it_was_read_from () =
  let config = parse_config
    (shared_model ^ shared_providers ^ {|[model_sets.codex]
models = ["sol"]
[second.sol]
max-concurrent = 2
|}) in
  let binding_of provider =
    List.find (fun (b : Runtime_schema.binding) -> b.provider_id = provider) config.bindings
  in
  let second = binding_of "second" in
  Alcotest.(check (option string)) "an explicit table names its key" (Some "sol")
    second.table_key;
  Alcotest.(check (option string)) "a model set binding has no table" None
    (binding_of "first").table_key;
  Alcotest.(check bool) "where a binding is written is not what it does" true
    (Runtime_schema.equal_binding second { second with table_key = None })

let test_invalid_model_sets_are_refused () =
  List.iter
    (fun (path, text) ->
       match Runtime_toml.parse_string text with
       | Ok _ -> Alcotest.failf "invalid set at %s was accepted" path
       | Error errors -> Alcotest.(check bool) path true (refused_at path errors))
    [ "providers.first.model-set", shared_model ^ shared_providers
    ; "providers.first.model-set", shared_model ^ {|[providers.first]
protocol = "codex-app-server"
command = "codex"
model-set = 1
|}
    ; "model_sets.codex.models", shared_model ^ {|[model_sets.codex]
models = ["missing"]
|}
    ; "model_sets.codex.models", shared_model ^ {|[model_sets.codex]
models = ["sol", "sol"]
|}
    ; "model_sets.codex.models", {|[model_sets.codex]
models = 1
|}
    ; "model_sets.codex.model", {|[model_sets.codex]
model = ["sol"]
|}
    ; "model_sets.codex", {|[model_sets]
codex = "sol"
|}
    ]

let test_provider_request_path_survives_unknown_key_validation () =
  let config field = Printf.sprintf {|[providers.first]
protocol = "openai-compatible-http"
endpoint = "https://example.invalid"
%s = "/v1/messages"
|} field in
  let valid = parse_config (config "request-path") in
  Alcotest.(check (option string)) "valid provider request path reaches its decoder"
    (Some "/v1/messages") (List.hd valid.providers).Runtime_schema.request_path;
  match Runtime_toml.parse_string (config "request_path") with
  | Ok _ -> Alcotest.fail "misspelled provider request path was silently accepted"
  | Error errors -> Alcotest.(check bool) "request path typo identifies its provider field"
      true (refused_at "providers.first.request_path" errors)

let healthcheck =
  Alcotest.testable Runtime_schema.pp_healthcheck Runtime_schema.equal_healthcheck

let healthcheck_or_fail = function
  | Ok value -> value
  | Error message -> Alcotest.fail message

let test_provider_fields_are_declared_and_healthcheck_is_retained () =
  let config extra = provider_named "first" ^
    "[providers.first.healthcheck]\npath = \"/health\"\n" ^ extra in
  let valid = parse_config (config "") in
  Alcotest.(check (option healthcheck)) "healthcheck remains retained provider metadata"
    (Some (healthcheck_or_fail (Runtime_schema.healthcheck_path "/health")))
    (List.hd valid.providers).Runtime_schema.healthcheck;
  match Runtime_toml.parse_string (config "[providers.first.log]\nlevel = \"debug\"\n") with
  | Ok _ -> Alcotest.fail "undeclared provider log table was accepted"
  | Error errors -> Alcotest.(check bool) "unsupported table has its exact provider path"
      true (refused_at "providers.first.log" errors)

(* A Runpod Serverless endpoint starts a paid worker to answer its own model
   list and states its status on another host, so [url] may name any https
   host. The probe sends the provider's key there, so plain http is refused,
   and a misspelled key is refused rather than falling back to the model list. *)
let test_healthcheck_names_a_path_or_an_https_url () =
  let config table = provider_named "first" ^ "[providers.first.healthcheck]\n" ^ table in
  let declared text = (List.hd (parse_config text).providers).Runtime_schema.healthcheck in
  let status_url = "https://api.runpod.ai/v2/abc123/health" in
  let status = Some (healthcheck_or_fail (Runtime_schema.healthcheck_url status_url)) in
  Alcotest.(check (option healthcheck)) "a url on another host is kept as written" status
    (declared (config (Printf.sprintf "url = %S\n" status_url)));
  Alcotest.(check (option healthcheck)) "an inline table is read the same way" status
    (declared
       (provider_named "first" ^ Printf.sprintf "healthcheck = { url = %S }\n" status_url));
  Alcotest.(check (option healthcheck)) "an empty table declares no healthcheck" None
    (declared (config ""));
  (match Runtime_toml.parse_string
           (config {|url = "http://status.invalid/ready?signature=fixture-healthcheck-marker"
|}) with
   | Ok _ -> Alcotest.fail "a plain http healthcheck URL was accepted"
   | Error errors ->
     Alcotest.(check bool) "the invalid URL is reported at its provider field" true
       (refused_at "providers.first.healthcheck.url" errors);
     Alcotest.(check bool) "the validation error keeps the URL private" false
       (List.exists
          (fun (err : Runtime_toml.parse_error) ->
            String_util.contains_substring err.message "fixture-healthcheck-marker")
          errors));
  List.iter
    (fun (label, table, field) ->
      match Runtime_toml.parse_string (config table) with
      | Ok _ -> Alcotest.failf "%s was accepted" label
      | Error errors ->
        Alcotest.(check bool) (label ^ " is refused at " ^ field) true
          (refused_at field errors))
    [ ("a url without a host", "url = \"/v2/abc123/health\"\n", "providers.first.healthcheck.url")
    ; ( "a url with a trailing space"
      , "url = \"https://api.runpod.ai/v2/abc123/health \"\n"
      , "providers.first.healthcheck.url" )
    ; ("a relative path", "path = \"health\"\n", "providers.first.healthcheck.path")
    ; ( "a path and a url together"
      , "path = \"/models\"\nurl = \"https://api.runpod.ai/v2/abc123/health\"\n"
      , "providers.first.healthcheck" )
    ; ( "a misspelled url key"
      , "ulr = \"https://api.runpod.ai/v2/abc123/health\"\n"
      , "providers.first.healthcheck.ulr" )
    ; ( "another key beside a valid path"
      , "path = \"/models\"\ninterval-s = 30\n"
      , "providers.first.healthcheck.interval-s" )
      (* One load reports every problem: the url is checked although path
         already failed. *)
    ; ( "a plain http url beside a mistyped path"
      , "path = 1\nurl = \"http://api.runpod.ai/v2/abc123/health\"\n"
      , "providers.first.healthcheck.url" )
    ]

let test_provider_typos_do_not_hide_behind_explicit_bindings () =
  let config explicit field = shared_model ^ Printf.sprintf {|[providers.first]
protocol = "codex-app-server"
command = "codex"
account-home = "/tmp/codex-first"
%s = "codex"
[models.next]
api-name = "next-sol"
max-context = 272000
[model_sets.codex]
models = ["sol", "next"]
|} field ^ explicit in
  List.iter (fun explicit ->
  let config = config explicit in
  let valid = parse_config (config "model-set") in
  Alcotest.(check (list string)) "declared shared models augment explicit bindings"
    ["first.next"; "first.sol"]
    (List.sort String.compare (List.map Runtime_schema.binding_key valid.bindings));
  List.iter (fun key ->
    match Runtime_toml.parse_string (config key) with
    | Ok _ -> Alcotest.failf "provider typo %s was silently accepted" key
    | Error errors -> Alcotest.(check bool) "refusal identifies the exact provider key"
        true (refused_at ("providers.first." ^ key) errors))
    ["model_set"; "model-sets"])
    [""; "[first.sol]\nenabled = true\n"]

let test_unknown_provider_fields_are_refused_in_all_table_forms () =
  List.iter
    (fun (path, text) ->
      match Runtime_toml.parse_string text with
      | Ok _ -> Alcotest.failf "unknown provider field %s was accepted" path
      | Error errors -> Alcotest.(check bool) path true (refused_at path errors))
    [ "providers.first.account_home",
        "[providers]\nfirst = {protocol = \"codex-app-server\", command = \"codex\", account_home = \"/tmp/codex\"}\n"
    ; "providers.first.account_home",
        "providers.first.protocol = \"codex-app-server\"\nproviders.first.command = \"codex\"\nproviders.first.account_home = \"/tmp/codex\"\n"
    ; "providers.first.account_home",
        codex_account "first" ^ "account_home = \"/tmp/codex\"\n"
    ; "providers.first.account_home",
        codex_account "first" ^ "[providers.first.account_home]\npath = \"/tmp/codex\"\n"
    ];
  match Runtime_toml.parse_string "[providers]\nfirst = 1\n" with
  | Ok _ -> Alcotest.fail "scalar provider accepted"
  | Error errors ->
    Alcotest.(check bool) "non-table provider is a structured error" true
      (refused_at "providers.first" errors)

let test_provider_typo_is_refused_by_file_loader () =
  let path = Filename.temp_file "provider-field-typo-" ".toml" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    let content = codex_account "first" ^ "account_home = \"/tmp/codex\"\n" ^ {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "gpt-6-sol" }]
[runtime.services.codex.models.gpt-6-sol]
max-context = 272000
|} in
    Out_channel.with_open_bin path (fun channel -> output_string channel content);
    match Runtime.load_list ~config_path:path with
    | Ok _ -> Alcotest.fail "file loader silently dropped a misspelled account home"
    | Error failure ->
      let message = Runtime_config_error.to_diagnostic_text ~config_path:path failure in
      Alcotest.(check bool) "diagnostic includes the configuration file" true
        (String_util.contains_substring message path);
      Alcotest.(check bool) "diagnostic includes the misspelled field" true
        (String_util.contains_substring message "providers.first.account_home"))

let test_parameterized_effort_on_models_and_bindings () =
  let toml =
    {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"

[models.base]
api-name = "model-base"
max-context = 128000
tools-support = true
streaming = true
include-base = true
efforts = ["low", "high"]

[p.base]
is-default = true
include-base = true
efforts = ["low", "high"]

[models.single]
api-name = "model-single"
max-context = 128000
tools-support = true
streaming = true

[p.single]
effort = "xhigh"

[runtime]
default = "review"

[runtime.lanes.review]
candidates = [
  "p.base",
  "p.single",
]
|}
  in
  match Runtime_toml.parse_string toml with
  | Error errs ->
    Alcotest.failf "parameterized effort config failed: %s"
      (String.concat "; " (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    let model_ids = List.map (fun (m : Runtime_schema.model_spec) -> m.id) cfg.models in
    Alcotest.(check bool) "expanded base + low + high" true
      (List.mem "base" model_ids && List.mem "base-low" model_ids && List.mem "base-high" model_ids);
    let base_binding =
      List.find (fun (b : Runtime_schema.binding) -> String.equal b.model_id "base") cfg.bindings
    in
    Alcotest.(check bool) "base binding preserves is-default when include-base = true" true
      base_binding.is_default;
    Alcotest.(check (list (pair string string))) "each effort model keeps its table key"
      [ "base", "base"; "base-high", "base"; "base-low", "base"; "single", "single" ]
      (List.sort compare
         (List.map (fun (m : Runtime_schema.model_spec) -> m.id, m.table_id) cfg.models));
    let single_binding =
      List.find (fun (b : Runtime_schema.binding) -> String.equal b.model_id "single") cfg.bindings
    in
    Alcotest.(check (option string)) "binding effort override" (Some "xhigh")
      (Option.map Llm_provider.Reasoning_effort.to_string single_binding.effort);
    let lane = List.hd cfg.lane_decls in
    Alcotest.(check (list string)) "lane candidate ids" [ "p.base"; "p.single" ]
      (Runtime_schema.lane_runtime_ids lane);
    (* Fail-closed on invalid effort *)
    let invalid_effort =
      {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
[models.m]
api-name = "m"
efforts = ["bogus"]
|}
    in
    (match Runtime_toml.parse_string invalid_effort with
     | Ok _ -> Alcotest.fail "invalid effort must fail closed"
     | Error _ -> ());
    (* Fail-closed on unknown lane effort key *)
    let invalid_lane_effort =
      {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
[models.m]
api-name = "m"
[p.m]
[runtime.lanes.review]
effort = "medium"
candidates = ["p.m"]
|}
    in
    (match Runtime_toml.parse_string invalid_lane_effort with
     | Ok _ -> Alcotest.fail "un-wired lane effort key must fail closed"
     | Error _ -> ());
    (* Fail-closed on duplicate binding after effort expansion *)
    let duplicate_binding =
      {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
[models.m]
api-name = "m"
efforts = ["low", "high"]
[p.m]
efforts = ["low", "high"]
[p.m-low]
effort = "low"
|}
    in
    (match Runtime_toml.parse_string duplicate_binding with
     | Ok _ -> Alcotest.fail "duplicate binding after effort expansion must fail closed"
     | Error errs ->
       Alcotest.(check bool) "reports duplicate binding" true
         (List.exists
            (fun (e : Runtime_toml.parse_error) ->
               String_util.contains_substring e.message "duplicate binding")
            errs));
    (* Fail-closed on is-default / wizard-default with efforts when include-base is omitted *)
    let default_without_base =
      {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
[models.m]
api-name = "m"
efforts = ["low", "high"]
[p.m]
is-default = true
efforts = ["low", "high"]
|}
    in
    (match Runtime_toml.parse_string default_without_base with
     | Ok _ -> Alcotest.fail "is-default on efforts-expanded binding without include-base must fail closed"
     | Error errs ->
       Alcotest.(check bool) "reports is-default requires include-base" true
         (List.exists
            (fun (e : Runtime_toml.parse_error) ->
               String_util.contains_substring e.message "include-base")
            errs));
    let wizard_without_base =
      {|[providers.p]
display-name = "P"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
[models.m]
api-name = "m"
efforts = ["low", "high"]
[p.m]
wizard-default = true
efforts = ["low", "high"]
|}
    in
    (match Runtime_toml.parse_string wizard_without_base with
     | Ok _ -> Alcotest.fail "wizard-default on efforts-expanded binding without include-base must fail closed"
     | Error errs ->
       Alcotest.(check bool) "reports wizard-default requires include-base" true
         (List.exists
            (fun (e : Runtime_toml.parse_error) ->
               String_util.contains_substring e.message "include-base")
            errs))
;;

let test_typed_boot_overrides_decoded_without_string_roundtrip () =
  let base_path = Filename.temp_dir "typed-ns-" "" in
  let cfg_dir = Filename.concat (Filename.concat base_path ".masc") "config" in
  Sys.mkdir (Filename.concat base_path ".masc") 0o755;
  Sys.mkdir cfg_dir 0o755;
  let toml =
    {|[wiki_contents]
enabled = false

[wire_capture]
retention_days = 14

[turn]
temperature = 0.25

[transport]
h2_max_concurrent_streams = 250
https_port = 9443
tls_cert_file = "/etc/masc/cert.pem"
http_base_url = "https://masc-accounts.example.test/"
|}
  in
  let path = Filename.concat cfg_dir "runtime.toml" in
  Out_channel.with_open_bin path (fun oc -> output_string oc toml);
  Config_boot_overrides.reset_for_tests ();
  (* A shell variable of the base URL slot's name is not an input: the file's
     value is the one the consumer reads. *)
  let inherited_base_url = Sys.getenv_opt Env_config_core.http_base_url_name in
  Unix.putenv Env_config_core.http_base_url_name "https://shell.example.test";
  Fun.protect
    ~finally:(fun () ->
      (match inherited_base_url with
       | Some value -> Unix.putenv Env_config_core.http_base_url_name value
       | None -> Unix.unsetenv Env_config_core.http_base_url_name);
      Config_boot_overrides.reset_for_tests ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       match Keeper_runtime_config.load_and_apply ~base_path with
       | Error failure ->
         Alcotest.failf "load_and_apply failed: %s"
           (Keeper_runtime_config.load_failure_to_string failure)
       | Ok _ ->
         Alcotest.(check bool) "typed int stored directly (not string)" true
           (match Config_boot_overrides.get_typed_opt "MASC_KEEPER_WIRE_CAPTURE_RETENTION_DAYS" with
            | Some (Config_boot_overrides.Int 14) -> true
            | Some (Config_boot_overrides.Bool _ | Float _ | String _ | Int _) | None -> false);
         Alcotest.(check bool) "typed bool stored directly (not string)" true
           (match Config_boot_overrides.get_typed_opt Env_config_keeper.KeeperWikiContents.enabled_env_key with
            | Some (Config_boot_overrides.Bool false) -> true
            | Some (Config_boot_overrides.Bool _ | Float _ | String _ | Int _) | None -> false);
         Alcotest.(check bool) "typed float stored directly (not string)" true
           (match Config_boot_overrides.get_typed_opt "MASC_KEEPER_UNIFIED_TEMP" with
            | Some (Config_boot_overrides.Float f) -> Float.equal f 0.25
            | Some (Config_boot_overrides.Bool _ | Int _ | String _) | None -> false);
         Alcotest.(check bool) "wiki_contents.enabled consumer" false
           (Env_config_keeper.KeeperWikiContents.enabled ());
         Alcotest.(check int) "wire_capture.retention_days consumer" 14
           (Env_config_keeper.KeeperWireCapture.retention_days ());
         Alcotest.(check (float 1e-6)) "turn.temperature consumer" 0.25
           (Env_config_keeper.KeeperTurn.temperature ());
         Alcotest.(check int) "transport.h2_max_concurrent_streams consumer" 250
           (H2_response_limits.max_concurrent_streams ());
         Alcotest.(check (option int)) "transport.https_port consumer" (Some 9443)
           (Env_config_runtime.Transport.https_port ());
         Alcotest.(check (option string)) "transport.tls_cert_file consumer"
           (Some "/etc/masc/cert.pem")
           (Env_config_runtime.Transport.tls_cert_file ());
         Alcotest.(check (option string)) "transport.http_base_url consumer"
           (Some "https://masc-accounts.example.test")
           (Env_config_core.masc_http_base_url_opt ());
         (* Fail closed if a string consumer encounters a non-string typed boot value *)
         Config_boot_overrides.set_typed "MASC_TEST_TYPED_STRING_MISMATCH" (Config_boot_overrides.Int 7);
         Alcotest.(check bool) "get_string fails closed on typed non-string" true
           (match Env_config_core.get_string ~default:"fallback" "MASC_TEST_TYPED_STRING_MISMATCH" with
            | _ -> false
            | exception Env_config_core.Config_error _ -> true))
;;

(* A file value that is not an origin stops the load, and the refusal names
   the key: a host with no scheme, an origin with a path, and an empty string,
   which would otherwise read as no base URL at all. *)
let test_a_base_url_that_is_not_an_origin_stops_the_load () =
  List.iter
    (fun value ->
       let base_path = Filename.temp_dir "base-url-ns-" "" in
       let cfg_dir = Filename.concat (Filename.concat base_path ".masc") "config" in
       Sys.mkdir (Filename.concat base_path ".masc") 0o755;
       Sys.mkdir cfg_dir 0o755;
       Out_channel.with_open_bin (Filename.concat cfg_dir "runtime.toml") (fun oc ->
         output_string oc (Printf.sprintf "[transport]\nhttp_base_url = %S\n" value));
       Config_boot_overrides.reset_for_tests ();
       Fun.protect
         ~finally:(fun () ->
           Config_boot_overrides.reset_for_tests ();
           Fs_compat.remove_tree base_path)
         (fun () ->
            match Keeper_runtime_config.load_and_apply ~base_path with
            | Ok _ -> Alcotest.failf "the base URL %S was accepted" value
            | Error failure ->
              Alcotest.(check bool)
                (Printf.sprintf "the refusal of %S names the key" value)
                true
                (String_util.contains_substring
                   (Keeper_runtime_config.load_failure_to_string failure)
                   Env_config_core.http_base_url_toml_key)))
    [ "masc.example.com"; "https://masc.example.com/app"; "" ]
;;

let () =
  Alcotest.run "runtime_toml_namespace"
    [ ( "namespaces"
      , [ Alcotest.test_case "provider request path retains its decoder" `Quick
            test_provider_request_path_survives_unknown_key_validation
        ; Alcotest.test_case "provider fields retain supported healthcheck metadata" `Quick
            test_provider_fields_are_declared_and_healthcheck_is_retained
        ; Alcotest.test_case "healthcheck names a path or an https url" `Quick
            test_healthcheck_names_a_path_or_an_https_url
        ; Alcotest.test_case "provider typos cannot hide behind explicit bindings" `Quick
            test_provider_typos_do_not_hide_behind_explicit_bindings
        ; Alcotest.test_case "unknown provider fields in all table forms" `Quick
            test_unknown_provider_fields_are_refused_in_all_table_forms
        ; Alcotest.test_case "provider typo is refused by the file loader" `Quick
            test_provider_typo_is_refused_by_file_loader
        ; Alcotest.test_case "connector file deadlines live under recognized tables" `Quick
            test_connector_file_deadlines
        ; Alcotest.test_case "one_password namespace is owned by Runtime_toml_namespace" `Quick
            test_one_password_namespace_ssot
        ; Alcotest.test_case "no provider takes a table another reader owns" `Quick
            test_no_provider_takes_a_table_another_reader_owns
        ; Alcotest.test_case "the names that loaded as providers are refused" `Quick
            test_the_names_that_loaded_as_providers_are_refused
        ; Alcotest.test_case "a name no reader owns is a provider" `Quick
            test_a_name_no_reader_owns_is_a_provider
        ; Alcotest.test_case "model and endpoint ids may share a table name" `Quick
            test_model_and_endpoint_ids_may_share_a_table_name
        ; Alcotest.test_case "each table has one spelling" `Quick
            test_each_table_has_one_spelling
        ; Alcotest.test_case "one shared model serves two accounts" `Quick
            test_one_model_serves_two_accounts
        ; Alcotest.test_case "a model list addition reaches every account" `Quick
            test_a_model_added_to_the_set_reaches_every_account
        ; Alcotest.test_case "an effort model keeps its table key" `Quick
            test_an_effort_model_keeps_its_table_key
        ; Alcotest.test_case "a step runs on each account of its service" `Quick
            test_a_step_runs_on_each_account_of_its_service
        ; Alcotest.test_case "explicit binding overrides a set default" `Quick
            test_explicit_binding_overrides_a_set_default
        ; Alcotest.test_case "a binding remembers the table it was read from" `Quick
            test_a_binding_remembers_the_table_it_was_read_from
        ; Alcotest.test_case "invalid model sets are refused" `Quick
            test_invalid_model_sets_are_refused
        ; Alcotest.test_case "parameterized effort on models and bindings" `Quick
            test_parameterized_effort_on_models_and_bindings
        ; Alcotest.test_case "typed boot overrides decoded without string roundtrip" `Quick
            test_typed_boot_overrides_decoded_without_string_roundtrip
        ; Alcotest.test_case "a base URL that is not an origin stops the load" `Quick
            test_a_base_url_that_is_not_an_origin_stops_the_load
        ] )
    ]
