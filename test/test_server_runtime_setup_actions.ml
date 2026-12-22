module Actions = Masc.Server_runtime_setup_actions
let save path text = Out_channel.with_open_bin path (fun channel -> output_string channel text)
(* #51793: a missing runtime.toml and one that does not parse are told apart
   for the operator, while the person gets one sentence for both. *)
let test_unread_configuration_keeps_its_reason () = Eio_main.run (fun _env -> Eio.Switch.run (fun sw ->
  let base=Filename.temp_dir "masc-web-setup-unread-" "" |> Unix.realpath in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
  let masc=Common.masc_dir_from_base_path ~base_path:base in Unix.mkdir masc 0o700;
  let config=Filename.concat masc "config" in Unix.mkdir config 0o700;
  let runtime=Filename.concat config "runtime.toml" in
  (* The ring of a fresh process is empty and since_seq is exclusive, so a
     cursor is passed only when the ring already held an entry. *)
  let unread expected_kind =
    let baseline=match Log.Ring.recent ~limit:1 () with
      | (entry : Log.Ring.entry) :: _ -> Some entry.seq | [] -> None in
    let reason=match Actions.config ~base_path:base with
      | Ok _ -> Alcotest.fail "an unusable runtime.toml was parsed"
      | Error (Actions.Configuration_unavailable reason) -> reason
      | Error error -> Alcotest.fail (Actions.error_message error) in
    let warnings=Log.Ring.recent ?since_seq:baseline ~module_filter:"Server"
      ~min_level:(Log.level_to_int Log.Warn) () in
    let open Yojson.Safe.Util in
    Alcotest.check (Alcotest.list (Alcotest.pair Alcotest.string Alcotest.string))
      "the operator log names the file and the reason once" [runtime,expected_kind]
      (List.map (fun (entry : Log.Ring.entry) ->
         entry.details |> member "path" |> to_string, entry.details |> member "reason" |> to_string) warnings);
    reason in
  let missing=unread "unreadable" in
  (match missing with
   | Actions.Unreadable _ -> ()
   | Actions.Unparsable _ -> Alcotest.fail "a missing runtime.toml was reported as unparsable");
  save runtime "[runtime\ndefault = \n";
  let broken=unread "unparsable" in
  (match broken with
   | Actions.Unparsable _ -> ()
   | Actions.Unreadable _ -> Alcotest.fail "a runtime.toml with a syntax error was reported as unreadable");
  List.iter (fun reason ->
    let error=Actions.Configuration_unavailable reason in
    Alcotest.check Alcotest.string "the person gets the same sentence for either reason"
      "The workspace configuration could not be read." (Actions.error_message error)) [missing;broken]))

(* The inventory and the login declaration read one source: every provider
   the inventory offers for setup names the protocol it declares, and each
   ACP driver resolves to its official login client. *)
let test_inventory_and_login_single_source_gemini_vertex_acp () = Eio_main.run (fun _env -> Eio.Switch.run (fun sw ->
  let base=Filename.temp_dir "masc-setup-inventory-" "" |> Unix.realpath in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
  let runtime=Filename.concat base "runtime.toml" in
  let spec=Runtime_setup_spec.of_json (`Assoc ["choice",`String "codex";"model",`String "old";
    "max_context",`Int 1024;"tools",`Bool true;"streaming",`Bool true]) |> Result.get_ok in
  let rendered=Runtime_setup_spec.render spec in
  save runtime ("[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.runtime_id) ^ "\n"
    ^ rendered.runtime_toml ^ {|
[providers.gemini]
display-name = "Google Gemini"
protocol = "gemini-http"
endpoint = "https://generativelanguage.googleapis.com/v1beta"

[providers.vertex_gemini]
display-name = "Vertex AI Gemini"
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1/projects/demo/locations/us-central1/publishers/google"

[providers.vibe_acp]
display-name = "Mistral Vibe"
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[providers.kimi_acp]
display-name = "Kimi Code"
protocol = "acp"
driver = "kimi_code"
command = "kimi"

[providers.antigravity_acp]
display-name = "Antigravity ACP"
protocol = "acp"
driver = "antigravity"
command = "agy"
|});
    let cfg = Runtime_toml.parse_file runtime |> Result.get_ok in
    let inv = Runtime_wizard_inventory.to_json cfg in
    let open Yojson.Safe.Util in
    let rows = inv |> member "integrations" |> to_list in
    let row_of id =
      List.find (fun r -> r |> member "id" |> to_string = id) rows
    in
    List.iter (fun (id, expected_proto) ->
      let row = row_of id in
      let support = row |> member "setup_support" |> to_string in
      Alcotest.check Alcotest.bool (id ^ " supported in inventory (got " ^ support ^ ")") true
        (support = "new_connection" || support = "existing_binding");
      Alcotest.check Alcotest.string (id ^ " protocol in inventory") expected_proto
        (row |> member "protocol" |> to_string))
      [ "gemini", "gemini-http"
      ; "vertex_gemini", "vertex-gemini"
      ; "vibe_acp", "acp"
      ; "kimi_acp", "acp"
      ; "antigravity_acp", "acp"
      ];
    List.iter (fun (id, expected_client) ->
      match Actions.login_target_of_config cfg ~integration_id:id with
      | Ok target ->
        Alcotest.check Alcotest.bool (id ^ " login_target client matches") true
          (target.client = expected_client)
      | Error err ->
        Alcotest.fail (id ^ " login_target_of_config failed: " ^ Actions.error_message err))
      [ "vibe_acp", Runtime_setup_login_client.Mistral_vibe
      ; "kimi_acp", Runtime_setup_login_client.Kimi_code
      ; "antigravity_acp", Runtime_setup_login_client.Antigravity_acp
      ]))

let test_config_observation_and_parse_settled_cache () = Eio_main.run (fun _env -> Eio.Switch.run (fun sw ->
  let base = Filename.temp_dir "masc-setup-cache-" "" |> Unix.realpath in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
  let masc = Common.masc_dir_from_base_path ~base_path:base in
  Unix.mkdir masc 0o700;
  let config_dir = Filename.concat masc "config" in
  Unix.mkdir config_dir 0o700;
  let runtime = Filename.concat config_dir "runtime.toml" in
  let valid_toml = {|[runtime]
default = "main"

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"
args = ["acp"]
credentials = { type = "file", path = "~/acct.json" }

[runtime.orders.main]
steps = [{ service = "antigravity", model = "gemini-fixture" }]

[runtime.services.antigravity.models.gemini-fixture]
max-context = 128000
|} in
  save runtime valid_toml;
  Unix.sleepf 0.07;
  let previous_home = Sys.getenv_opt "HOME" in
  Fun.protect
    ~finally:(fun () ->
      match previous_home with
      | Some value -> Unix.putenv "HOME" value
      | None -> Unix.unsetenv "HOME")
    (fun () ->
      Unix.putenv "HOME" "/tmp/masc-setup-cache-home-a";
      let obs1 =
        match Runtime.load_config_observation ~runtime_config_path:runtime () with
        | Ok obs -> obs
        | Error detail -> Alcotest.fail ("first observation failed: " ^ detail)
      in
      let obs2 =
        match Runtime.load_config_observation ~runtime_config_path:runtime () with
        | Ok obs -> obs
        | Error detail -> Alcotest.fail ("second observation failed: " ^ detail)
      in
      Alcotest.(check bool) "settled load_config_observation reuses cached record" true
        (obs1 == obs2);
      let cfg1 =
        match Actions.config ~base_path:base with
        | Ok cfg -> cfg
        | Error err -> Alcotest.fail ("first Actions.config failed: " ^ Actions.error_message err)
      in
      let cfg2 =
        match Actions.config ~base_path:base with
        | Ok cfg -> cfg
        | Error err -> Alcotest.fail ("second Actions.config failed: " ^ Actions.error_message err)
      in
      Alcotest.(check bool) "Actions.config reuses parsed config for unchanged text and HOME" true
        (cfg1 == cfg2);
      Unix.putenv "HOME" "/tmp/masc-setup-cache-home-b";
      let cfg_other_home =
        match Actions.config ~base_path:base with
        | Ok cfg -> cfg
        | Error err -> Alcotest.fail ("Actions.config after HOME change failed: " ^ Actions.error_message err)
      in
      Alcotest.(check bool) "HOME change bypasses parsed config cache" false
        (cfg1 == cfg_other_home);
      (match Runtime_schema.provider_of_id cfg_other_home "agy" with
       | Some { Runtime_schema.credentials = Some (Runtime_schema.File expanded); _ } ->
         Alcotest.(check string) "expanded credential reflects updated HOME"
           "/tmp/masc-setup-cache-home-b/acct.json" expanded
       | Some _ | None -> Alcotest.fail "expected expanded file credential for agy");
      save runtime "[runtime\ndefault = \n";
      (match Actions.config ~base_path:base with
       | Error (Actions.Configuration_unavailable (Actions.Unparsable _)) -> ()
       | Error err -> Alcotest.fail ("expected Unparsable error, got: " ^ Actions.error_message err)
       | Ok _ -> Alcotest.fail "broken runtime.toml must invalidate settled cache");
      save runtime valid_toml;
      (match Actions.config ~base_path:base with
       | Ok _ -> ()
       | Error err -> Alcotest.fail ("repaired runtime.toml must not serve cached error: " ^ Actions.error_message err)))))

let test_antigravity_credential_locations () =
  let previous = Sys.getenv_opt "HOME" in
  Fun.protect ~finally:(fun () -> match previous with
      | None -> Unix.unsetenv "HOME" | Some value -> Unix.putenv "HOME" value) @@ fun () ->
  Unix.putenv "HOME" "/fixture/operator";
  let config = Runtime_toml.parse_string
    {|[providers.antigravity_acp]
protocol = "acp"
driver = "antigravity"
command = "agy"
[providers.antigravity_acp.credentials]
type = "file"
path = "/fixture/agent/./tokens//account"
[providers.shared]
protocol = "acp"
driver = "antigravity"
command = "agy"
[providers.shared.credentials]
type = "file"
path = "~/.gemini/antigravity-cli/antigravity-oauth-token"
|} |> Result.get_ok in
  let module Spec = Runtime_setup_spec in
  let selection path =
    Spec.of_json (`Assoc [
      "choice", `String "antigravity_acp"; "model", `String "second";
      "max_context", `Int 8192; "tools", `Bool true; "streaming", `Bool true;
      "credential_file", `String path;
      "existing_provider_id", `String "antigravity_acp"])
  in
  let matches path =
    match Spec.resolve_provider (selection path |> Result.get_ok) config.providers with
    | Ok selected -> Spec.provider_id selected = "antigravity_acp"
    | Error _ -> false
  in
  Alcotest.(check bool) "same file keeps the selected account" true
    (matches "/fixture/agent/tokens/account");
  List.iter (fun path ->
    Alcotest.(check bool) "different location refuses reuse" false (matches path))
    [ "/fixture/agent/tokens/other"; "//fixture/agent/tokens/account";
      "/fixture/agent/child/../tokens/account" ];
  let shared = Runtime_schema.provider_of_id config "shared" |> Option.get in
  let host_path = match shared.credentials with
    | Some (Runtime_schema.File path) -> path
    | None | Some (Runtime_schema.Env _ | Runtime_schema.Inline _) -> Alcotest.fail "host file"
  in
  List.iter (fun suffix ->
    let path = host_path ^ suffix in
    let credentials = Some (Runtime_schema.File path) in
    Alcotest.(check bool) "directory spellings cannot select the host file" false
      (Spec.supports_official_login ~credentials Antigravity_acp);
    Alcotest.(check bool) "directory spellings are invalid setup files" true
      (Result.is_error (selection path));
    Alcotest.(check bool) "cannot reuse a directory spelling as a file" true
      (Option.is_none (Spec.for_provider (selection host_path |> Result.get_ok)
          {shared with credentials}))) ["/"; "/."; "/.."];
  let can_login integration_id =
    Result.is_ok (Actions.login_target_of_config config ~integration_id)
  in
  Alcotest.(check bool) "the client remains identifiable independently" true
    (Result.is_ok (Actions.login_declaration_of_config config ~integration_id:"antigravity_acp"));
  Alcotest.(check bool) "a host login cannot replace a private file" false
    (can_login "antigravity_acp");
  Alcotest.(check bool) "the shipped host location can sign in" true (can_login "shared");
  let open Yojson.Safe.Util in
  let rows = Runtime_wizard_inventory.to_json config |> member "integrations" |> to_list in
  let loginable = List.filter_map (fun row ->
    let id = row |> member "id" |> to_string in
    if row |> member "setup_choice" = `String "antigravity_acp" then (
      Alcotest.(check bool) "reference stays private" true (row |> member "credential_file" = `Null);
      Alcotest.(check bool) "launcher reflects the typed sign-in decision"
        (can_login id) (row |> member "official_login" |> to_bool);
      if can_login id then Some id else None)
    else None) rows in
  Alcotest.(check int) "private account leaves the official launcher available"
    2 (List.length loginable)
;;

let test_native_account_and_new_login_have_distinct_identities () =
  let config = Runtime_toml.parse_string
    {|[providers.codex]
protocol = "codex-app-server"
command = "codex"
account-home = "/home/selected/codex"
[providers.claude-code]
protocol = "claude-code"
command = "claude"
|} |> Result.get_ok in
  List.iter (fun (native, declared, client) ->
    match Actions.client_row_of_config config native with
    | None -> Alcotest.failf "lost the new %s account launcher" declared
    | Some id ->
      Alcotest.(check bool) "separate account creation" true (not (String.equal declared id));
      let target identity =
        Actions.login_declaration_of_config config ~integration_id:identity |> Result.get_ok |> fst
      in
      Alcotest.(check bool) "both select the intended client" true
        (target id = client && target declared = client))
    [Runtime_setup_login_client.Codex_home, "codex", Runtime_setup_login_client.Codex;
     Claude_home, "claude-code", Claude]
;;

let test_declared_name_does_not_hide_another_client () =
  let config = Runtime_toml.parse_string
    {|[providers.kimi_acp]
protocol = "acp"
driver = "antigravity"
command = "/opt/setup/vibe"
|} |> Result.get_ok in
  let module Snapshot = Llm_provider.Catalog_snapshot in
  let previous = Snapshot.current () in
  Fun.protect ~finally:(fun () -> Snapshot.publish previous) @@ fun () ->
  let catalog = Llm_provider.Model_catalog.of_toml_string ~source:"launcher-clash"
    {|[[providers]]
id = "client.kimi_acp.2"
kind = "openai_compat"
base_url = "https://second.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"
[[providers]]
id = "client.kimi_acp"
kind = "openai_compat"
base_url = "https://fixture.invalid/v1"
request_path = "/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"
[[models]]
model_id = "fixture"
provider_name = "client.kimi_acp"
base = "openai_chat"
|} |> Result.get_ok in
  (match Snapshot.of_catalogs ~models:(Some catalog) ~providers:None with
   | Ok current -> Snapshot.publish current
   | Error e -> Alcotest.fail (Snapshot.error_to_string e));
  let module Inventory = Runtime_wizard_inventory in
  let rows = Inventory.integrations ~include_credential_references:false config in
  let ids = List.map (fun (r : Inventory.integration) -> r.id) rows in
  Alcotest.(check bool) "external catalog occupies both alternatives" true
    (List.mem "client.kimi_acp" ids && List.mem "client.kimi_acp.2" ids);
  Alcotest.(check int) "all integration ids are distinct"
    (List.length rows) (List.length (List.sort_uniq String.compare ids));
  let login id = Actions.login_declaration_of_config config ~integration_id:id in
  Alcotest.(check bool) "declared connection keeps the explicit driver and command" true
    (login "kimi_acp" = Ok (Runtime_setup_login_client.Antigravity_acp, "/opt/setup/vibe"));
  let kimi = List.filter (fun id -> match login id with
    | Ok (Runtime_setup_login_client.Kimi_code, _) -> true
    | Ok _ | Error _ -> false) ids in
  match kimi with
  | [id] ->
    Alcotest.(check bool) "Kimi remains a separate launcher" true
      (login id = Ok (Runtime_setup_login_client.Kimi_code,
                      Runtime_official_cli_install.name Kimi_code));
    Alcotest.(check bool) "the id works for account routing" true
      (Result.is_ok (Authz_types.Integration_id.of_string id))
  | _ -> Alcotest.fail "expected one Kimi launcher beside the other account"
;;

let () = Alcotest.run "setup actions" ["runtime.toml and login",[
  Alcotest.test_case "unusable runtime.toml keeps its reason behind one sentence" `Quick test_unread_configuration_keeps_its_reason;
  Alcotest.test_case "single-source inventory & login for Gemini, Vertex, and ACP drivers" `Quick test_inventory_and_login_single_source_gemini_vertex_acp;
  Alcotest.test_case "file-based sign-in stays on the selected account" `Quick test_antigravity_credential_locations;
  Alcotest.test_case "an account and its new-account launcher stay addressable" `Quick test_native_account_and_new_login_have_distinct_identities;
  Alcotest.test_case "a provider name cannot mask a different driver" `Quick test_declared_name_does_not_hide_another_client;
  Alcotest.test_case "settled runtime config observation and parsed config cache" `Quick test_config_observation_and_parse_settled_cache]]
