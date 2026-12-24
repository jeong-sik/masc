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

(* The client that signs in to an account is the one its driver names, under the
   command the account runs. The name of the account says nothing of it. *)
let test_the_driver_names_the_login_client () =
  let config = Runtime_toml.parse_string
    {|[providers.vibe_acp]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
[providers.moonshot]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
[providers.kimi_acp]
protocol = "acp"
driver = "antigravity"
command = "/opt/setup/agy"
[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
|} |> Result.get_ok in
  List.iter (fun (integration_id, expected) ->
    Alcotest.(check bool) integration_id true
      (Actions.login_declaration_of_config config ~integration_id = expected))
    [ "vibe_acp", Ok (Runtime_setup_login_client.Mistral_vibe, "vibe-acp")
    ; "moonshot", Ok (Runtime_setup_login_client.Kimi_code, "kimi")
    ; "kimi_acp", Ok (Runtime_setup_login_client.Antigravity_acp, "/opt/setup/agy")
    ; "local", Error Actions.Unsupported_connection
    ; "undeclared", Error Actions.Invalid_request
    ]
;;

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
        match Runtime_config_file.load_config_observation ~runtime_config_path:runtime () with
        | Ok obs -> obs
        | Error detail -> Alcotest.fail ("first observation failed: " ^ detail)
      in
      let obs2 =
        match Runtime_config_file.load_config_observation ~runtime_config_path:runtime () with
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

(* agy keeps its login in one file. An account given another file as its
   credential runs on that file, which a sign-in does not write. *)
let test_a_login_does_not_replace_a_file_of_the_account () =
  let previous = Sys.getenv_opt "HOME" in
  Fun.protect ~finally:(fun () -> match previous with
      | None -> Unix.unsetenv "HOME" | Some value -> Unix.putenv "HOME" value) @@ fun () ->
  Unix.putenv "HOME" "/fixture/operator";
  let config = Runtime_toml.parse_string
    {|[providers.private]
protocol = "acp"
driver = "antigravity"
command = "agy"
[providers.private.credentials]
type = "file"
path = "/fixture/agent/tokens/account"
[providers.shared]
protocol = "acp"
driver = "antigravity"
command = "agy"
[providers.shared.credentials]
type = "file"
path = "~/.gemini/antigravity-cli/antigravity-oauth-token"
|} |> Result.get_ok in
  let can_login integration_id =
    Result.is_ok (Actions.login_target_of_config config ~integration_id)
  in
  Alcotest.(check bool) "the client of the account is known all the same" true
    (Result.is_ok (Actions.login_declaration_of_config config ~integration_id:"private"));
  Alcotest.(check bool) "a login cannot replace a private file" false (can_login "private");
  Alcotest.(check bool) "the file agy keeps its login in can be signed in to" true
    (can_login "shared")
;;

let () = Alcotest.run "setup actions" ["runtime.toml and login",[
  Alcotest.test_case "unusable runtime.toml keeps its reason behind one sentence" `Quick test_unread_configuration_keeps_its_reason;
  Alcotest.test_case "the driver of an account names its login client" `Quick test_the_driver_names_the_login_client;
  Alcotest.test_case "a login does not replace a file of the account" `Quick test_a_login_does_not_replace_a_file_of_the_account;
  Alcotest.test_case "settled runtime config observation and parsed config cache" `Quick test_config_observation_and_parse_settled_cache]]
