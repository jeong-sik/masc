open Alcotest
open Masc

let provider_config_for_binding config binding =
  Runtime_adapter.materialize_provider_binding
    ~construction:(Runtime_adapter.create_construction ()) config binding
  |> Result.map (fun (selected : Runtime_adapter.provider_materialization) -> selected.provider_config)
;;


let with_home f =
  let home = Filename.temp_file "setup-private-key" "" in
  Unix.unlink home; Unix.mkdir home 0o700;
  let previous = Sys.getenv_opt "XDG_CONFIG_HOME" in
  let rec cleanup path =
    match Unix.lstat path with
    | { st_kind = Unix.S_DIR; _ } -> Array.iter (fun n -> cleanup (Filename.concat path n)) (Sys.readdir path); Unix.rmdir path
    | _ -> Unix.unlink path
  in
  Fun.protect ~finally:(fun () -> Unix.putenv "XDG_CONFIG_HOME" (Option.value previous ~default:""); cleanup home)
    (fun () -> Unix.putenv "XDG_CONFIG_HOME" home; f home)

let test_private_key_lifecycle () =
  with_home (fun _ ->
    let pending = match Runtime_setup_credentials.save ~secret:"fixture-api-key" () with
      | Ok pending -> pending | Error error -> fail (Runtime_setup_credentials.error_message error) in
    let path = Runtime_setup_credentials.reference_path pending in
    check bool "absolute file reference" false (Filename.is_relative path);
    check int "private leaf" 0o600 ((Unix.stat path).st_perm land 0o777);
    check int "private parent" 0o700 ((Unix.stat (Filename.dirname path)).st_perm land 0o777);
    check string "raw key materialization" "fixture-api-key" (In_channel.with_open_text path In_channel.input_all);
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "failed/discarded setup removes only owned new key" false (Sys.file_exists path);
    let pending = match Runtime_setup_credentials.save ~secret:"fixture-retained-key" () with
      | Ok pending -> pending | Error error -> fail (Runtime_setup_credentials.error_message error) in
    Runtime_setup_credentials.retain pending;
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "committed key is retained" true (Sys.file_exists (Runtime_setup_credentials.reference_path pending)))

let test_document_rejected_without_storage () =
  with_home (fun home ->
    (match Runtime_setup_credentials.save ~secret:{|{"access_token":"fixture-secret"}|} () with
     | Error Invalid_secret -> () | _ -> fail "credential document must not become an API key");
    check int "rejection creates no files" 0 (Array.length (Sys.readdir home)))

let test_stale_connection_never_receives_key () =
  with_home (fun home ->
    let path = Filename.concat home "runtime.toml" in
    let original = "[runtime]\n" in
    let changed = "[runtime]\n# concurrently edited endpoint/configuration\n" in
    let expected = Runtime.config_source_revision_of_text original in
    Out_channel.with_open_bin path (fun out -> output_string out changed);
    let pending = match Runtime_setup_credentials.save ~secret:"fixture-secret" () with
      | Ok pending -> pending | Error error -> fail (Runtime_setup_credentials.error_message error) in
    (match Runtime_setup_credentials.apply_to_provider ~runtime_config_path:path
      ~provider_id:"provider" ~expected_source_revision:(Runtime.config_source_revision_to_string expected) pending with
     | Error Configuration_changed -> () | _ -> fail "stale connection must be rejected under the config lock");
    check string "concurrent config preserved" changed (In_channel.with_open_text path In_channel.input_all);
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "uncommitted key removed" false (Sys.file_exists (Runtime_setup_credentials.reference_path pending)))

let test_cli_provider_never_receives_key () =
  with_home (fun home ->
    let path = Filename.concat home "runtime.toml" in
    let original = {|[providers.operator_account]
protocol = "codex-app-server"
command = "codex"
|} in
    Out_channel.with_open_bin path (fun out -> output_string out original);
    (match Runtime_toml.parse_string original with
     | Ok config ->
       check bool "the inventory hears the same answer the writer acts on" false
         (Runtime_setup_credentials.accepts_api_key (List.hd config.Runtime_schema.providers))
     | Error errors -> fail (String.concat "; " (List.map Runtime_toml.show_parse_error errors)));
    let expected = Runtime.config_source_revision_of_text original in
    let pending = match Runtime_setup_credentials.save ~secret:"fixture-secret" () with
      | Ok pending -> pending | Error error -> fail (Runtime_setup_credentials.error_message error) in
    (match Runtime_setup_credentials.apply_to_provider ~runtime_config_path:path
      ~provider_id:"operator_account" ~expected_source_revision:(Runtime.config_source_revision_to_string expected) pending with
     | Error Provider_not_http -> () | _ -> fail "the key writer must refuse a declared CLI provider");
    check string "CLI provider config preserved" original (In_channel.with_open_text path In_channel.input_all);
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "uncommitted key removed" false (Sys.file_exists (Runtime_setup_credentials.reference_path pending)))

let test_applied_key_is_retained () =
  with_home (fun home ->
    let path = Filename.concat home "runtime.toml" in
    (* The step names a catalog model: the capability gate rejects
       configured runtimes whose model is absent from the AGENT_CORE
       catalog, so the fixture uses a provider-qualified embedded row (provider_name="deepseek",
       model_id="deepseek-v4-pro"): a named [providers] entry never falls
       back to bare model rows instead of a made-up id. *)
    let original = {|[providers."deepseek"]
display-name = "Fixture HTTP (deepseek)"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers."deepseek".credentials]
type = "inline"
value = "previous-fixture-key"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
|} in
    Out_channel.with_open_bin path (fun out -> output_string out original);
    let expected = Runtime.config_source_revision_of_text original in
    let pending = match Runtime_setup_credentials.save ~secret:"committed-fixture-key" () with
      | Ok pending -> pending | Error error -> fail (Runtime_setup_credentials.error_message error) in
    (match Runtime_setup_credentials.apply_to_provider ~runtime_config_path:path
      ~provider_id:"deepseek" ~expected_source_revision:(Runtime.config_source_revision_to_string expected) pending with
     | Ok _ -> () | Error error -> fail (Runtime_setup_credentials.error_message error));
    Runtime_setup_credentials.remove_uncommitted pending;
    let reference = Runtime_setup_credentials.reference_path pending in
    check bool "actual apply retains the pending file" true (Sys.file_exists reference);
    let config = match Runtime_toml.parse_string (In_channel.with_open_text path In_channel.input_all) with
      | Ok config -> config | Error errors -> fail (String.concat "; " (List.map Runtime_toml.show_parse_error errors)) in
    let provider = List.find (fun (p : Runtime_schema.provider) -> p.id = "deepseek") config.providers in
    (match provider.credentials with
     | Some (Runtime_schema.File actual) -> check string "committed exact file reference" reference actual
     | _ -> fail "committed provider must use the private file");
    check string "committed raw credential remains usable" "committed-fixture-key"
      (In_channel.with_open_text reference In_channel.input_all);
    let binding = List.find (fun (b : Runtime_schema.binding) -> b.provider_id = "deepseek") config.bindings in
    match provider_config_for_binding config binding with
    | Error error -> fail error
    | Ok materialized -> check string "native request materializes saved key" "committed-fixture-key"
        (Llm_provider.Secret.header_value materialized.api_key))

let test_provider_reassigned_since_account_selection () =
  with_home (fun home ->
    let path = Filename.concat home "runtime.toml" in
    let current = {|[providers."deepseek"]
display-name = "Fixture HTTP (deepseek)"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers."deepseek".credentials]
type = "inline"
value = "current-fixture-key"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
|} in
    Out_channel.with_open_bin path (fun out -> output_string out current);
    let revision =
      Runtime.config_source_revision_of_text current
      |> Runtime.config_source_revision_to_string
    in
    let scope_id credential =
      Runtime_quota_window.scope_of_credential ~provider_id:"deepseek" credential
      |> Runtime_quota_window.scope_id
    in
    let selected_scope = scope_id (Some (Runtime_schema.Env "UNUSED_PREVIOUS_ACCOUNT")) in
    let pending =
      match Runtime_setup_credentials.save ~secret:"replacement-fixture-key" () with
      | Ok pending -> pending
      | Error error -> fail (Runtime_setup_credentials.error_message error)
    in
    (match Runtime_setup_credentials.apply_to_provider ~runtime_config_path:path
             ~provider_id:"deepseek" ~expected_source_revision:revision
             ~expected_scope_id:selected_scope pending with
     | Error Account_scope_changed -> ()
     | _ -> fail "the new revision alone must not authorize a different account");
    check string "configuration is preserved" current
      (In_channel.with_open_text path In_channel.input_all);
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "refused key is removed" false
      (Sys.file_exists (Runtime_setup_credentials.reference_path pending));
    let pending =
      match Runtime_setup_credentials.save ~secret:"replacement-fixture-key" () with
      | Ok pending -> pending
      | Error error -> fail (Runtime_setup_credentials.error_message error)
    in
    (match Runtime_setup_credentials.apply_to_provider ~runtime_config_path:path
             ~provider_id:"deepseek" ~expected_source_revision:revision
             ~expected_scope_id:(scope_id None) pending with
     | Ok _ -> ()
     | Error error -> fail (Runtime_setup_credentials.error_message error));
    Runtime_setup_credentials.remove_uncommitted pending;
    check bool "a key for the selected current account is retained" true
      (Sys.file_exists (Runtime_setup_credentials.reference_path pending)))

let () = run "private setup credentials" ["storage", [
  test_case "applied provider retains its file" `Quick test_applied_key_is_retained;
  test_case "private pending and retained files" `Quick test_private_key_lifecycle;
  test_case "credential document rejected" `Quick test_document_rejected_without_storage;
  test_case "stale provider configuration rejected" `Quick test_stale_connection_never_receives_key;
  test_case "CLI provider rejected" `Quick test_cli_provider_never_receives_key;
  test_case "account selection survives revision refresh" `Quick test_provider_reassigned_since_account_selection]]
