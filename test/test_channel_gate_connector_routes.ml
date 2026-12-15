open Alcotest

module Routes = Server_routes_http_routes_channel_gate
module Mcp_server = Masc.Mcp_server
module Http_server_eio = Masc.Http_server_eio
module Workspace = Masc.Workspace
module Keeper_types_profile = Masc.Keeper_types_profile
module Keeper_meta_store = Masc.Keeper_meta_store
module U = Yojson.Safe.Util

let with_env name value f =
  let previous = Sys.getenv_opt name in
  (match value with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some v -> Unix.putenv name v
      | None -> Unix.putenv name "")
    f

let rec with_envs names value f =
  match names with
  | [] -> f ()
  | name :: rest -> with_env name value (fun () -> with_envs rest value f)

let temp_dir_counter = ref 0

let with_temp_dir f =
  incr temp_dir_counter;
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "sidecar-state-%d-%06d" (Unix.getpid ()) !temp_dir_counter)
  in
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () ->
      let rec rm_rf path =
        if Sys.file_exists path then
          if Sys.is_directory path then (
            Sys.readdir path
            |> Array.iter (fun name -> rm_rf (Filename.concat path name));
            Unix.rmdir path
          ) else Sys.remove path
      in
      rm_rf base)
    (fun () -> f base)

let with_sidecar_paths prefix dir f =
  let status_path = Filename.concat dir (prefix ^ "-status.json") in
  let binding_path = Filename.concat dir (prefix ^ "-bindings.json") in
  let audit_path = Filename.concat dir (prefix ^ "-audit.jsonl") in
  let env_names suffix =
    let legacy = String.uppercase_ascii prefix ^ suffix in
    [ legacy; "MASC_" ^ legacy ]
  in
  with_envs (env_names "_STATUS_PATH") (Some status_path) (fun () ->
    with_envs (env_names "_BINDING_STORE_PATH") (Some binding_path) (fun () ->
      with_envs (env_names "_BINDING_AUDIT_PATH") (Some audit_path) f))

let test_resolve_connector_status_name_trims_and_lowercases () =
  check (option string) "name is trimmed and lowercased" (Some "discord")
    (Routes.resolve_connector_status_name ~name:"  Discord  " ())

let test_resolve_connector_status_name_ignores_blank_inputs () =
  check (option string) "blank name ignored" None
    (Routes.resolve_connector_status_name ~name:"   " ());
  check (option string) "absent name ignored" None
    (Routes.resolve_connector_status_name ())

let test_connector_capability_wire_contract () =
  check
    (list string)
    "closed capability order and wire values"
    [ "runtime_status"; "bindings"; "audit" ]
    (List.map
       Channel_gate_connector_capability.to_wire
       Channel_gate_connector_capability.all)

let test_slack_bind_persists_binding_and_audit () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "slack" dir (fun () ->
    match
      Channel_gate_slack_state.bind ~channel_id:"C123" ~keeper_name:"luna"
        ~actor_name:"dashboard"
    with
    | Error err -> fail err
    | Ok json ->
        check string "channel" "slack" (json |> U.member "channel" |> U.to_string);
        let bindings = json |> U.member "configured_bindings" |> U.to_list in
        check int "one configured binding" 1 (List.length bindings);
        check int "runtime binding count" 1
          (json |> U.member "runtime_bindings_count" |> U.to_int);
        check string "keeper persisted" "luna"
          (List.hd bindings |> U.member "keeper_name" |> U.to_string);
        let audit = json |> U.member "recent_audit" |> U.to_list in
        check int "one audit event" 1 (List.length audit);
        check string "audit actor" "dashboard"
          (List.hd audit |> U.member "actor_name" |> U.to_string))

let test_slack_binding_store_error_is_typed () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "slack" dir (fun () ->
    let binding_path = Filename.concat dir "slack-bindings.json" in
    let oc = open_out_bin binding_path in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () -> output_string oc "{not-json");
    match
      Channel_gate_slack_state.resolve_keeper_result ~channel_id:"C123"
        ~conversation:None ~team_id:None
    with
    | Ok _ -> fail "expected invalid Slack binding store to return Error"
    | Error _ -> ())

let check_binding_store_failure_projection label json =
  check bool (label ^ " binding read failed") false
    (json |> U.member "binding_store_read_ok" |> U.to_bool);
  check bool (label ^ " unavailable") false
    (json |> U.member "available" |> U.to_bool);
  check bool (label ^ " binding error retained") true
    (json |> U.member "binding_store_error" |> U.to_string
     |> String.length |> ( < ) 0)

let test_slack_status_surfaces_binding_store_failure () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "slack" dir (fun () ->
    let oc = open_out_bin (Filename.concat dir "slack-bindings.json") in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () -> output_string oc "{not-json");
    check_binding_store_failure_projection "slack"
      (Channel_gate_slack_state.connector_json ()))

let test_telegram_status_surfaces_binding_store_failure () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "telegram" dir (fun () ->
    let oc = open_out_bin (Filename.concat dir "telegram-bindings.json") in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () -> output_string oc "{not-json");
    check_binding_store_failure_projection "telegram"
      (Channel_gate_telegram_state.connector_json ()))


let test_slack_default_paths_resolve_under_base_path () =
  with_temp_dir (fun base_dir ->
    with_temp_dir (fun cwd_dir ->
      with_env "MASC_BASE_PATH" (Some base_dir) (fun () ->
          with_envs
            [
              "SLACK_BINDING_STORE_PATH"; "MASC_SLACK_BINDING_STORE_PATH"
            ; "SLACK_BINDING_AUDIT_PATH"; "MASC_SLACK_BINDING_AUDIT_PATH"
            ]
            None
            (fun () ->
              let original_cwd = Sys.getcwd () in
              Fun.protect
                ~finally:(fun () -> Sys.chdir original_cwd)
                (fun () ->
                  Sys.chdir cwd_dir;
                  match
                    Channel_gate_slack_state.bind ~channel_id:"C123"
                      ~keeper_name:"luna" ~actor_name:"dashboard"
                  with
                  | Error err -> fail err
                  | Ok json ->
                    let expected_binding_path =
                      Filename.concat base_dir ".masc/connectors/slack/bindings.json"
                    in
                    check string "binding store path under base" expected_binding_path
                      (json |> U.member "binding_store_path" |> U.to_string);
                    check bool "binding written under base" true
                      (Sys.file_exists expected_binding_path);
                    check bool "binding not written under cwd" false
                      (Sys.file_exists
                         (Filename.concat cwd_dir ".masc/connectors/slack/bindings.json")))))))

(* F412 — the Slack credential verdict is a closed sum, not an empty-string
   sentinel. [status_json] used to build the credential message as a string,
   with "" meaning "no error", and re-parse that "" back to None three lines
   later before folding it into [error]. This proves the verdict is now typed
   end to end: [credentials_of_tokens] on the tokens the config boundary
   gives is [Credentials_ready] when both tokens are
   set, [Shared_app_unused] when neither is, and [Missing_app_token] when only
   SLACK_APP_TOKEN is blank; [status_json] folds only the error into [error].
   The helper matches every constructor with no catch-all, so adding or
   renaming an arm fails to compile here. *)
let shared_credentials () =
  Channel_gate_slack_state.credentials_of_tokens
    ~app_token:(Env_config_slack.app_token_opt ())
    ~bot_token:(Env_config_slack.bot_token_opt ())
;;

let credentials_label = function
  | Channel_gate_slack_state.Shared_app_unused -> "shared_app_unused"
  | Channel_gate_slack_state.Credentials_ready -> "credentials_ready"
  | Channel_gate_slack_state.Credential_error
      (Channel_gate_slack_state.Connector_unavailable _) -> "connector_unavailable"
  | Channel_gate_slack_state.Credential_error Channel_gate_slack_state.Missing_app_token ->
    "missing_app_token"
  | Channel_gate_slack_state.Credential_error Channel_gate_slack_state.Missing_bot_token ->
    "missing_bot_token"

let contains ~needle haystack =
  let n = String.length needle in
  let rec scan i =
    i + n <= String.length haystack
    && (String.equal (String.sub haystack i n) needle || scan (i + 1))
  in
  scan 0

let test_slack_credential_error_is_a_closed_sum () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "slack" dir (fun () ->
    let app_token_message =
      Channel_gate_slack_state.credential_error_message
        Channel_gate_slack_state.Missing_app_token
    in
    with_env "SLACK_APP_TOKEN" (Some "xapp-test") (fun () ->
      with_env "SLACK_BOT_TOKEN" (Some "xoxb-test") (fun () ->
        check string "both tokens present => ready" "credentials_ready"
          (credentials_label (shared_credentials ()));
        let error =
          Channel_gate_slack_state.status_json ()
          |> U.member "error" |> U.to_string
        in
        check bool "error carries no credential message" false
          (contains ~needle:app_token_message error)));
    with_env "SLACK_APP_TOKEN" None (fun () ->
      with_env "SLACK_BOT_TOKEN" (Some "xoxb-test") (fun () ->
        check string "blank app token => Missing_app_token" "missing_app_token"
          (credentials_label (shared_credentials ()));
        let error =
          Channel_gate_slack_state.status_json ()
          |> U.member "error" |> U.to_string
        in
        check bool "error carries the app token message" true
          (contains ~needle:app_token_message error)));
    with_env "SLACK_APP_TOKEN" None (fun () ->
      with_env "SLACK_BOT_TOKEN" None (fun () ->
        check string "neither token => unused" "shared_app_unused"
          (credentials_label (shared_credentials ()));
        let error =
          Channel_gate_slack_state.status_json ()
          |> U.member "error" |> U.to_string
        in
        check bool "error carries no credential message" false
          (contains ~needle:app_token_message error))))

let test_telegram_connector_json_reads_runtime_status () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "telegram" dir (fun () ->
    with_env "TELEGRAM_BOT_TOKEN" (Some "fixture-telegram-token") (fun () ->
      Fun.protect ~finally:Channel_gate_telegram_state.record_not_configured (fun () ->
        (match Channel_gate_telegram_state.bind ~channel_id:"12345" ~keeper_name:"luna"
                 ~actor_name:"dashboard" with
         | Ok _ -> ()
         | Error detail -> fail detail);
        (* Telegram now owns liveness in its native poll loop. A stale sidecar
           file must not replace the in-process observation. *)
        Yojson.Safe.to_file (Filename.concat dir "telegram-status.json")
          (`Assoc ["connected", `Bool false; "messages_processed", `Int 99]);
        Channel_gate_telegram_state.record_poll_ok ~bot_user_id:4242L ~next_offset:(Some 17L);
        let json = Channel_gate_telegram_state.connector_json () in
        check string "connector id" "telegram"
          (json |> U.member "connector_id" |> U.to_string);
        check string "status source" "in_process_gateway"
          (json |> U.member "status_source" |> U.to_string);
        check bool "available" true (json |> U.member "available" |> U.to_bool);
        check bool "connected from the native poll" true (json |> U.member "connected" |> U.to_bool);
        check bool "native bot identity" true (json |> U.member "bot_user_id" = `String "4242");
        check bool "native poll cursor" true (json |> U.member "next_offset" = `Intlit "17");
        check bool "sidecar message count is not projected" true
          (json |> U.member "messages_processed" = `Null);
        check int "configured bindings count" 1
          (json |> U.member "configured_bindings" |> U.to_list |> List.length))))

let test_slack_connector_json_carries_identity () =
  with_temp_dir @@ fun dir ->
  with_sidecar_paths "slack" dir (fun () ->
    (* Regression: the dashboard connectors endpoint matches a connected
       gateway to its tile by [connector_id] (findConnector(connectors,
       "slack")). Slack's connector_json used to omit connector_id/display_name
       — Discord/Telegram carry them — so a connected Slack gateway rendered as
       an unstarted "설정 필요" placeholder. Both fields must be present. *)
    let json = Channel_gate_slack_state.connector_json () in
    check string "connector id" "slack"
      (json |> U.member "connector_id" |> U.to_string);
    check string "display name" "Slack"
      (json |> U.member "display_name" |> U.to_string);
    check
      (testable Yojson.Safe.pp Yojson.Safe.equal)
      "connector capabilities use the canonical projection"
      Channel_gate_connector_capability.all_json
      (json |> U.member "capabilities");
    check string "status source" "in_process_gateway"
      (json |> U.member "status_source" |> U.to_string);
    check bool "gateway state surfaced" true
      (json |> U.member "gateway_state" |> U.to_string
       |> String.trim |> String.length > 0))

(* Regression: /api/v1/gate/keeper-status route error paths.
   The old handler derived 404 by substring-matching "keeper
   not found" in a rendered tool error.  The fix introduced a typed
   [keeper_exists] precheck so the route answers 400/404/503 directly.
   These tests pin the error_json wire contract and the four error-path
   response shapes so a future refactor cannot silently revert to
   substring-based classification. *)

let test_error_json_wire_shape () =
  let json = Channel_gate.error_json "name is required" in
  check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
  check string "error message" "name is required"
    (json |> U.member "error" |> U.to_string)

let test_error_json_unknown_keeper_includes_name () =
  let json = Channel_gate.error_json "unknown keeper: beta" in
  check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
  check string "error contains keeper name" "unknown keeper: beta"
    (json |> U.member "error" |> U.to_string)


(* HTTP boundary regression tests for GET /api/v1/gate/keeper-status *)

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "failed to construct loopback request authority"

let with_temp_base_path f =
  with_temp_dir (fun dir ->
    Eio_main.run (fun env ->
      Masc_test_rbac_fixture.with_fixture ~base_path:dir (fun fx ->
        let state = Mcp_server.For_testing.create_state ~base_path:dir in
        f env dir state fx)))

let dispatch_gate_route ?(meth = "GET") ?(body = "") ?slack_app_token_check ~sw ~clock state
    ~headers target_path =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router =
      let empty = Http_server_eio.Router.create () in
      match slack_app_token_check with
      | None -> Routes.add_routes ~sw ~clock empty
      | Some slack_app_token_check ->
        Routes.add_routes_with ~slack_app_token_check ~sw ~clock empty
    in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
      let response_buf = Buffer.create 1024 in
      let conn =
        Httpun.Server_connection.create (fun reqd ->
          Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
      in
      let has_origin =
        List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
      in
      let origin_header = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let content_headers =
        if meth <> "GET" || String.length body > 0
        then Printf.sprintf "Content-Type: application/json\r\nContent-Length: %d\r\n" (String.length body)
        else ""
      in
      let extra_headers =
        String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
      in
      let request_str =
        Printf.sprintf
          "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%s%s%s\r\n%s"
          meth target_path origin_header extra_headers content_headers body
      in
      let bytes =
        Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str
      in
      let rec feed off =
        let remaining = Bigstringaf.length bytes - off in
        if remaining > 0 then (
          let consumed =
            Httpun.Server_connection.read conn bytes ~off ~len:remaining
          in
          if consumed <= 0 then Alcotest.fail "httpun test feed made no progress";
          feed (off + consumed))
      in
      feed 0;
      let rec flush () =
        match Httpun.Server_connection.next_write_operation conn with
        | `Write iovecs ->
            List.iter
              (fun (iov : Bigstringaf.t Httpun.IOVec.t) ->
                 Buffer.add_string response_buf
                   (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len))
              iovecs;
            let written =
              List.fold_left
                (fun total (iov : Bigstringaf.t Httpun.IOVec.t) -> total + iov.len)
                0 iovecs
            in
            Httpun.Server_connection.report_write_result conn (`Ok written);
            flush ()
        | `Yield | `Close _ -> ()
      in
      flush ();
      Buffer.contents response_buf))

let parse_http_response response_str =
  let lines = String.split_on_char '\n' response_str in
  let status_code =
    match lines with
    | status_line :: _ ->
        (match String.split_on_char ' ' (String.trim status_line) with
         | _ver :: code_str :: _ -> int_of_string code_str
         | _ -> Alcotest.failf "Could not parse status line: %S" status_line)
    | [] -> Alcotest.fail "Empty response"
  in
  let json =
    match String.index_opt response_str '{' with
    | Some idx ->
        let body_str = String.sub response_str idx (String.length response_str - idx) in
        Yojson.Safe.from_string (String.trim body_str)
    | None ->
        Alcotest.failf "No JSON body found in response: %S" response_str
  in
  (status_code, json)

let test_keeper_status_http_400_missing_name () =
  with_temp_base_path (fun env dir state fx ->
    Printf.printf "TEST DIR: %s, CONFIG BASE PATH: %s\n%!" dir (Mcp_server.workspace_config state).Workspace.base_path;
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let response = dispatch_gate_route ~sw ~clock state ~headers "/api/v1/gate/keeper-status" in
      let status, json = parse_http_response response in
      check int "http status 400" 400 status;
      check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
      check string "error message" "name is required" (json |> U.member "error" |> U.to_string)))

let test_keeper_status_http_400_blank_name () =
  with_temp_base_path (fun env dir state fx ->
    Printf.printf "TEST DIR: %s, CONFIG BASE PATH: %s\n%!" dir (Mcp_server.workspace_config state).Workspace.base_path;
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let response = dispatch_gate_route ~sw ~clock state ~headers "/api/v1/gate/keeper-status?name=%20%20" in
      let status, json = parse_http_response response in
      check int "http status 400" 400 status;
      check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
      check string "error message" "name is required" (json |> U.member "error" |> U.to_string)))

let test_keeper_status_http_404_unknown_keeper () =
  with_temp_base_path (fun env dir state fx ->
    Printf.printf "TEST DIR: %s, CONFIG BASE PATH: %s\n%!" dir (Mcp_server.workspace_config state).Workspace.base_path;
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let response = dispatch_gate_route ~sw ~clock state ~headers "/api/v1/gate/keeper-status?name=nonexistent_keeper" in
      let status, json = parse_http_response response in
      check int "http status 404" 404 status;
      check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
      check string "error message" "unknown keeper: nonexistent_keeper" (json |> U.member "error" |> U.to_string)))

let test_keeper_status_http_503_meta_read_error () =
  with_temp_base_path (fun env dir state fx ->
    Printf.printf "TEST DIR: %s, CONFIG BASE PATH: %s\n%!" dir (Mcp_server.workspace_config state).Workspace.base_path;
    let config = Mcp_server.workspace_config state in
    let corrupt_path = Keeper_types_profile.keeper_meta_path config "corrupt_keeper" in
    Fs_compat.mkdir_p (Filename.dirname corrupt_path);
    let oc = open_out corrupt_path in
    output_string oc "{ invalid json syntax }";
    close_out oc;
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let response = dispatch_gate_route ~sw ~clock state ~headers "/api/v1/gate/keeper-status?name=corrupt_keeper" in
      let status, json = parse_http_response response in
      check int "http status 503" 503 status;
      check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
      check bool "error non-empty" true (String.length (json |> U.member "error" |> U.to_string) > 0)))

let test_connector_bind_unbind_requires_admin_session () =
  with_temp_base_path (fun env _dir state fx ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let admin_post =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
      let worker_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      List.iter
        (fun path ->
           let anon_status, _ =
             parse_http_response (dispatch_gate_route ~meth:"POST" ~sw ~clock state ~headers:[] path)
           in
           check int (path ^ " anonymous 401") 401 anon_status;
           let worker_status, _ =
             parse_http_response (dispatch_gate_route ~meth:"POST" ~sw ~clock state ~headers:worker_pat path)
           in
           check int (path ^ " worker PAT 403") 403 worker_status;
           let admin_pat_status, _ =
             parse_http_response (dispatch_gate_route ~meth:"POST" ~sw ~clock state ~headers:admin_pat path)
           in
           check int (path ^ " admin PAT 403") 403 admin_pat_status;
           let admin_status, admin_json =
             parse_http_response (dispatch_gate_route ~meth:"POST" ~sw ~clock state ~headers:admin_post path)
           in
           check int (path ^ " admin session reaches handler 400") 400 admin_status;
           check string (path ^ " missing name error") "name is required"
             (admin_json |> U.member "error" |> U.to_string))
        [ "/api/v1/gate/connector/bind"; "/api/v1/gate/connector/unbind" ]))

(* The connector routes commit runtime.toml through the strict check, which
   refuses a file none of whose provider/model pairs the AGENT_CORE capability
   catalog knows. The fixture therefore names a catalogued pair. The provider
   table has to be [deepseek] for that: with the same api-name under another
   provider key the check still refuses the file and the hot-enable routes
   answer 400. Only the pair is real. The display name stays a test value and
   the endpoint is a closed local port, so no request leaves the test. *)
let runtime_toml = {|
[runtime]
default = "deepseek.test_model"

[providers.deepseek]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[models.test_model]
api-name = "deepseek-v4-pro"
max-context = 8192
tools-support = true
streaming = true

[deepseek.test_model]
is-default = true
max-concurrent = 1
|}

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "gate_runtime_" ".toml" in
  let oc = open_out path in
  output_string oc runtime_toml;
  close_out oc;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e

(* A Keeper the bind route accepts: the runtime snapshot, and the config file
   whose sandbox profile gives it an effective meta. *)
let write_bindable_keeper (config : Workspace.config) name =
  let json = `Assoc [ ("name", `String name); ("trace_id", `String ("trace-" ^ name)) ] in
  (match Masc_test_deps.meta_of_json_fixture json with
   | Error err -> Alcotest.failf "meta_of_json_fixture failed: %s" err
   | Ok meta ->
     (match Keeper_meta_store.replace_snapshot config meta with
      | Ok () -> ()
      | Error err -> Alcotest.failf "replace_snapshot failed: %s" err));
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  Out_channel.with_open_bin (Filename.concat keepers_dir (name ^ ".toml")) (fun oc ->
    output_string oc
      "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"gate route fixture\"\n")

(* RFC a-slack-app-is-one-keepers-agent §3.1, layer 2: an operator gives a
   workspace's direct messages to one Keeper over the bind route. The
   connector lists the row, a direct message no channel row names reaches that
   Keeper, an unbind naming another Keeper is refused, and the owner's unbind
   takes the row away. A stance belongs to Discord and is refused for Slack. *)
let test_slack_direct_messages_bind_over_the_route () =
  init_runtime_default_for_tests ();
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        Channel_gate_connector.register (module Channel_gate_slack_state);
        write_bindable_keeper (Mcp_server.workspace_config state) "sol";
        let clock = Eio.Stdenv.clock env in
        Eio.Switch.run (fun sw ->
          let headers =
            Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
          in
          let post path body =
            parse_http_response
              (dispatch_gate_route ~meth:"POST" ~body ~sw ~clock state ~headers path)
          in
          let dm_rows json =
            json |> U.member "configured_direct_messages" |> U.to_list
            |> List.map (fun row ->
                 ( row |> U.member "team_id" |> U.to_string
                 , row |> U.member "keeper_name" |> U.to_string ))
          in
          let resolved () =
            match
              Channel_gate_slack_state.resolve_keeper_result ~channel_id:"D777"
                ~conversation:(Some Slack_gateway_state.Direct_message)
                ~team_id:(Some "T123")
            with
            | Error err ->
              Alcotest.failf "resolve failed: %s"
                (Channel_gate_binding_store.binding_store_error_to_string err)
            | Ok None -> None
            | Ok (Some resolution) -> Some resolution.Channel_gate_slack_state.keeper_name
          in
          let status, json =
            post "/api/v1/gate/connector/bind?name=slack"
              {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"sol"}|}
          in
          check int "bind 200" 200 status;
          check (list (pair string string)) "the row is listed" [ ("T123", "sol") ] (dm_rows json);
          check (option string) "an unbound DM reaches the row's Keeper" (Some "sol") (resolved ());
          let status, _ =
            post "/api/v1/gate/connector/bind?name=slack"
              {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"sol","unmentioned":"wake"}|}
          in
          check int "a stance is refused for Slack" 400 status;
          let status, _ =
            post "/api/v1/gate/connector/unbind?name=slack"
              {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"luna"}|}
          in
          check int "another Keeper's unbind is refused" 409 status;
          let status, json =
            post "/api/v1/gate/connector/unbind?name=slack"
              {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"sol"}|}
          in
          check int "unbind 200" 200 status;
          check (list (pair string string)) "no row is listed" [] (dm_rows json);
          check (option string) "the DM is unbound again" None (resolved ())))))

let test_slack_bind_refused_409_for_own_app_keeper () =
  init_runtime_default_for_tests ();
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        Channel_gate_connector.register (module Channel_gate_slack_state);
        write_bindable_keeper (Mcp_server.workspace_config state) "sol";
        Slack_apps.set_keeper_apps ~folder_problems:[]
          [ "sol", Slack_apps.Starting { bot_token = "xoxb-sol" } ];
        Fun.protect
          ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
          (fun () ->
            let clock = Eio.Stdenv.clock env in
            Eio.Switch.run (fun sw ->
              let headers =
                Masc_test_rbac_fixture.admin_headers
                  ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
              in
              let post path body =
                parse_http_response
                  (dispatch_gate_route ~meth:"POST" ~body ~sw ~clock state ~headers path)
              in
              let status, _ =
                post "/api/v1/gate/connector/bind?name=slack"
                  {|{"channel_id":"C123","keeper_name":"sol"}|}
              in
              check int "channel bind refused 409 for Own_app keeper" 409 status;
              let status, _ =
                post "/api/v1/gate/connector/bind?name=slack"
                  {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"sol"}|}
              in
              check int "DM bind refused 409 for Own_app keeper" 409 status)))))

let test_slack_apps_routes_require_admin_session () =
  with_temp_base_path (fun env _dir state fx ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let admin_headers =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
      let worker_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let path = "/api/v1/gate/connector/slack/apps" in
      List.iter
        (fun meth ->
           let anon_status, _ =
             parse_http_response (dispatch_gate_route ~meth ~sw ~clock state ~headers:[] path)
           in
           check int (meth ^ " anonymous 401") 401 anon_status;
           let worker_status, _ =
             parse_http_response
               (dispatch_gate_route ~meth ~sw ~clock state ~headers:worker_pat path)
           in
           check int (meth ^ " worker PAT 403") 403 worker_status;
           let admin_pat_status, _ =
             parse_http_response
               (dispatch_gate_route ~meth ~sw ~clock state ~headers:admin_pat path)
           in
           check int (meth ^ " admin PAT 403") 403 admin_pat_status;
           let admin_status, _ =
             parse_http_response
               (dispatch_gate_route ~meth ~body:"{}" ~sw ~clock state ~headers:admin_headers path)
           in
           check int (meth ^ " admin session reaches handler 400") 400 admin_status)
        [ "POST"; "DELETE" ]))

(* Slack, for the save route. The test names the one bot token Slack refuses,
   the one app token it never answers about and the one it answers
   unreadably; every other token is accepted. *)
let refused_bot_token = "xoxb-" ^ "refused-by-slack"
let unanswered_app_token = "xapp-1-no-answer-from-slack"
let garbled_app_token = "xapp-1-unreadable-answer-from-slack"
let garbled_answer_text = "<html>a proxy's sign-in page</html>"

let slack_answers : Server_slack_app_token_check.slack =
  { ask_bot =
      (fun ~bot_token ->
        if String.equal bot_token refused_bot_token
        then Error (Slack_app.Slack_api (Slack_app.slack_api_error_of_string "invalid_auth"))
        else Ok ())
  ; ask_app =
      (fun ~app_token ->
        if String.equal app_token unanswered_app_token
        then Error (Slack_app.Network "connection refused")
        else if String.equal app_token garbled_app_token
        then Error (Slack_app.Malformed_response garbled_answer_text)
        else Ok ())
  }

let test_slack_apps_crud_validation_conflicts_unbind_and_no_token_echo () =
  init_runtime_default_for_tests ();
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        with_env "SLACK_APP_TOKEN" (Some "xapp-shared-secret-000") (fun () ->
          with_env "SLACK_BOT_TOKEN" (Some ("xoxb-" ^ "shared-secret-000")) (fun () ->
            Channel_gate_connector.register (module Channel_gate_slack_state);
            write_bindable_keeper (Mcp_server.workspace_config state) "sol";
            write_bindable_keeper (Mcp_server.workspace_config state) "luna";
            Fun.protect
              ~finally:(fun () ->
                Server_slack_in_process_gateway.stop_keeper_app ~keeper_name:"sol";
                Server_slack_in_process_gateway.stop_keeper_app ~keeper_name:"luna";
                Slack_apps.set_keeper_apps ~folder_problems:[] [])
              (fun () ->
                let clock = Eio.Stdenv.clock env in
                Eio.Switch.run (fun sw ->
                  let headers =
                    Masc_test_rbac_fixture.admin_headers
                      ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
                  in
                  let request ~meth ?(body = "") path =
                    let raw =
                      dispatch_gate_route ~meth ~body ~slack_app_token_check:slack_answers
                        ~sw ~clock state ~headers path
                    in
                    let status, json = parse_http_response raw in
                    (status, json, raw)
                  in
                  let path = "/api/v1/gate/connector/slack/apps" in
                  (* 1. Unknown keeper -> 404 *)
                  let status, _, raw =
                    request ~meth:"POST"
                      ~body:{|{"keeper_name":"ghost","app_token":"xapp-ghost-111","bot_token":"xoxb-ghost-222"}|}
                      path
                  in
                  check int "unknown keeper returns 404" 404 status;
                  check bool "404 never echoes app_token" false (contains ~needle:"xapp-ghost-111" raw);
                  check bool "404 never echoes bot_token" false (contains ~needle:"xoxb-ghost-222" raw);

                  (* 2. Invalid token prefixes -> 400 without echoing submitted token *)
                  let status, _, raw =
                    request ~meth:"POST"
                      ~body:{|{"keeper_name":"sol","app_token":"bad-app-secret","bot_token":"xoxb-sol-111"}|}
                      path
                  in
                  check int "invalid app_token prefix returns 400" 400 status;
                  check bool "400 never echoes bad app_token" false (contains ~needle:"bad-app-secret" raw);
                  let status, _, raw =
                    request ~meth:"POST"
                      ~body:{|{"keeper_name":"sol","app_token":"xapp-sol-111","bot_token":"bad-bot-secret"}|}
                      path
                  in
                  check int "invalid bot_token prefix returns 400" 400 status;
                  check bool "400 never echoes bad bot_token" false (contains ~needle:"bad-bot-secret" raw);

                  (* 3. Unknown field -> 400 *)
                  let status, _, _ =
                    request ~meth:"POST"
                      ~body:{|{"keeper_name":"sol","app_token":"xapp-sol-111","bot_token":"xoxb-sol-111","extra":true}|}
                      path
                  in
                  check int "unknown field rejected 400" 400 status;

                  (* 4. Duplicate with shared env token -> 409 without echoing token *)
                  let status, _, raw =
                    request ~meth:"POST"
                      ~body:{|{"keeper_name":"sol","app_token":"xapp-shared-secret-000","bot_token":"xoxb-sol-111"}|}
                      path
                  in
                  check int "duplicate shared app_token returns 409" 409 status;
                  check bool "409 never echoes shared token" false
                    (contains ~needle:"xapp-shared-secret-000" raw);

                  (* 5. Remaining shared bindings block with 409 unless unbind_shared=true *)
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C123" ~keeper_name:"sol"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  (match
                     Channel_gate_slack_state.bind_direct_messages ~team_id:"T123"
                       ~keeper_name:"sol" ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  let app_tok_1 = "xapp-1-sol-secret-token-v1" in
                  let bot_tok_1 = "xoxb-" ^ "sol-secret-token-v1" in
                  let body_no_unbind =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S}|}
                      app_tok_1 bot_tok_1
                  in
                  let status, json, raw = request ~meth:"POST" ~body:body_no_unbind path in
                  check int "remaining bindings return 409" 409 status;
                  check (list string) "409 lists remaining channels" [ "C123" ]
                    (json |> U.member "remaining_channels" |> U.to_list |> List.map U.to_string);
                  check (list string) "409 lists remaining DMs" [ "T123" ]
                    (json |> U.member "remaining_direct_messages" |> U.to_list |> List.map U.to_string);
                  check bool "409 does not create app file" false
                    (Sys.file_exists (Slack_apps.app_file ~base_path:dir ~keeper_name:"sol"));
                  check bool "409 never echoes app_token" false (contains ~needle:app_tok_1 raw);
                  check bool "409 never echoes bot_token" false (contains ~needle:bot_tok_1 raw);

                  (* 5b. A token Slack does not accept stops the save before the shared rows are removed *)
                  let shared_rows () =
                    match Server_slack_keeper_apps.binding_rows_for ~keeper_name:"sol" with
                    | Ok { Server_slack_keeper_apps.channels; direct_messages } ->
                      channels, direct_messages
                    | Error _ -> fail "shared rows must stay readable"
                  in
                  let token_check_field json field =
                    json |> U.member "token_check" |> U.member field |> U.to_string
                  in
                  let refused_body =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S,"unbind_shared":true}|}
                      app_tok_1 refused_bot_token
                  in
                  let status, json, raw = request ~meth:"POST" ~body:refused_body path in
                  check int "a bot token Slack refuses returns 400" 400 status;
                  check string "400 names the refused token" "bot" (token_check_field json "token");
                  check string "400 says Slack refused it" "refused"
                    (token_check_field json "outcome");
                  check (pair (list string) (list string)) "a refused token keeps the shared rows"
                    ([ "C123" ], [ "T123" ]) (shared_rows ());
                  check bool "a refused token does not create app file" false
                    (Sys.file_exists (Slack_apps.app_file ~base_path:dir ~keeper_name:"sol"));
                  check bool "400 never echoes the refused bot_token" false
                    (contains ~needle:refused_bot_token raw);
                  let unanswered_body =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S,"unbind_shared":true}|}
                      unanswered_app_token bot_tok_1
                  in
                  let status, json, _ = request ~meth:"POST" ~body:unanswered_body path in
                  check int "no answer from Slack returns 503" 503 status;
                  check string "503 names the unchecked token" "app" (token_check_field json "token");
                  check string "503 says Slack gave no answer" "no_answer"
                    (token_check_field json "outcome");
                  check (pair (list string) (list string)) "no answer keeps the shared rows"
                    ([ "C123" ], [ "T123" ]) (shared_rows ());
                  check bool "no answer does not create app file" false
                    (Sys.file_exists (Slack_apps.app_file ~base_path:dir ~keeper_name:"sol"));
                  let garbled_body =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S,"unbind_shared":true}|}
                      garbled_app_token bot_tok_1
                  in
                  let status, json, raw = request ~meth:"POST" ~body:garbled_body path in
                  check int "an unreadable answer from Slack returns 503" 503 status;
                  check bool "the text of an unreadable answer is not passed on" false
                    (contains ~needle:garbled_answer_text raw);
                  check string "an unreadable answer is not a refusal" "no_answer"
                    (token_check_field json "outcome");
                  check (pair (list string) (list string)) "an unreadable answer keeps the shared rows"
                    ([ "C123" ], [ "T123" ]) (shared_rows ());

                  (* 6. unbind_shared=true unbinds shared rows, writes 0o600 TOML, hot-reloads, never echoes tokens *)
                  let body_with_unbind =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S,"unbind_shared":true}|}
                      app_tok_1 bot_tok_1
                  in
                  let status, json, raw = request ~meth:"POST" ~body:body_with_unbind path in
                  check int "upsert with unbind_shared returns 200" 200 status;
                  check bool "200 never echoes app_token" false (contains ~needle:app_tok_1 raw);
                  check bool "200 never echoes bot_token" false (contains ~needle:bot_tok_1 raw);
                  check int "shared channel bindings cleared" 0
                    (json |> U.member "configured_bindings" |> U.to_list |> List.length);
                  check int "shared DM bindings cleared" 0
                    (json |> U.member "configured_direct_messages" |> U.to_list |> List.length);
                  let audit_actions =
                    json |> U.member "recent_audit" |> U.to_list
                    |> List.filter_map (fun row -> row |> U.member "action" |> U.to_string_option)
                  in
                  check bool "unbind audit entries recorded" true
                    (List.length (List.filter (String.equal "unbind") audit_actions) >= 2);
                  let sol_file = Slack_apps.app_file ~base_path:dir ~keeper_name:"sol" in
                  check bool "app file exists on disk" true (Sys.file_exists sol_file);
                  check int "app file permissions are 0o600" 0o600
                    ((Unix.lstat sol_file).Unix.st_perm land 0o777);
                  check int "apps dir permissions are 0o700" 0o700
                    ((Unix.lstat (Slack_apps.apps_dir ~base_path:dir)).Unix.st_perm land 0o777);
                  let apps = json |> U.member "slack_apps" |> U.member "apps" |> U.to_list in
                  check bool "sol appears in token-free slack_apps" true
                    (List.exists
                       (fun row ->
                          row |> U.member "kind" |> U.to_string = "keeper"
                          && row |> U.member "keeper_name" |> U.to_string_option = Some "sol"
                          && row |> U.member "phase" |> U.to_string = "verifying")
                       apps);

                  (* 7. Duplicate token with another Keeper app returns 409 *)
                  let dup_body =
                    Printf.sprintf
                      {|{"keeper_name":"luna","app_token":%S,"bot_token":%S}|}
                      app_tok_1 ("xoxb-" ^ "luna-unique-999")
                  in
                  let status, _, raw = request ~meth:"POST" ~body:dup_body path in
                  check int "duplicate another keeper app_token returns 409" 409 status;
                  check bool "409 never echoes other keeper token" false
                    (contains ~needle:app_tok_1 raw);

                  (* 7b. Rotating to a token Slack refuses leaves the working app as it was.
                     No shared rows are left by now, so this is the save that only
                     replaces the app file. *)
                  let refused_rotation =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S}|}
                      app_tok_1 refused_bot_token
                  in
                  let status, json, _ = request ~meth:"POST" ~body:refused_rotation path in
                  check int "a rotation Slack refuses returns 400" 400 status;
                  check string "the refused rotation names the bot token" "bot"
                    (token_check_field json "token");
                  (match Server_slack_keeper_apps.read_app_file sol_file with
                   | Ok { Server_slack_keeper_apps.bot_token; _ } ->
                     check string "a refused rotation keeps the saved bot_token" bot_tok_1 bot_token
                   | Error _ -> fail "expected the app file to stay readable");

                  (* 8. Self-rotation succeeds and updates file atomically *)
                  let bot_tok_2 = "xoxb-" ^ "sol-secret-token-v2" in
                  let rotate_body =
                    Printf.sprintf
                      {|{"keeper_name":"sol","app_token":%S,"bot_token":%S}|}
                      app_tok_1 bot_tok_2
                  in
                  let status, _, raw = request ~meth:"POST" ~body:rotate_body path in
                  check int "self token rotation returns 200" 200 status;
                  check bool "rotate response never echoes new bot_token" false
                    (contains ~needle:bot_tok_2 raw);
                  (match Server_slack_keeper_apps.read_app_file sol_file with
                   | Ok { Server_slack_keeper_apps.bot_token; _ } ->
                     check string "rotated bot_token persisted" bot_tok_2 bot_token
                   | Error _ -> fail "expected rotated app file to parse");

                  (* 9. DELETE unknown keeper -> 404 *)
                  let status, _, _ =
                    request ~meth:"DELETE" ~body:{|{"keeper_name":"ghost"}|} path
                  in
                  check int "delete unknown keeper returns 404" 404 status;

                  (* 10. DELETE removes file and Slack_apps entry *)
                  let status, json, _ =
                    request ~meth:"DELETE" ~body:{|{"keeper_name":"sol"}|} path
                  in
                  check int "delete existing keeper app returns 200" 200 status;
                  check bool "app file removed" false (Sys.file_exists sol_file);
                  check bool "sol removed from Slack_apps" true
                    (Option.is_none (Slack_apps.keeper_app ~keeper_name:"sol"));
                  let apps_after = json |> U.member "slack_apps" |> U.member "apps" |> U.to_list in
                  check bool "sol absent from slack_apps response" false
                    (List.exists
                       (fun row -> row |> U.member "keeper_name" |> U.to_string_option = Some "sol")
                       apps_after);

                  (* 11. DELETE via ?keeper=<name> query param also works *)
                  let status, _, _ =
                    request ~meth:"DELETE" (path ^ "?keeper=sol")
                  in
                  check int "delete via query param returns 200" 200 status;

                  (* 12. Shared gateway startup_error rejects POST with 503 and never wedges keeper *)
                  Channel_gate_slack_state.record_startup_error "invalid trigger_policy";
                  Fun.protect
                    ~finally:(fun () -> Channel_gate_slack_state.clear_startup_error ())
                    (fun () ->
                       let status, _, raw =
                         request ~meth:"POST" ~body:rotate_body path
                       in
                       check int "gateway startup_error returns 503" 503 status;
                       check bool "503 never echoes bot_token" false
                         (contains ~needle:bot_tok_2 raw);
                       check bool "503 does not create app file" false
                         (Sys.file_exists sol_file);
                       check bool "503 does not wedge keeper in Verifying" true
                         (Option.is_none (Slack_apps.keeper_app ~keeper_name:"sol"))))))))))

let test_slack_unbind_reconciles_rows_remain_keeper_app () =
  init_runtime_default_for_tests ();
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        with_env "SLACK_APP_TOKEN" (Some "xapp-shared-secret-000") (fun () ->
          with_env "SLACK_BOT_TOKEN" (Some ("xoxb-" ^ "shared-secret-000")) (fun () ->
            Channel_gate_connector.register (module Channel_gate_slack_state);
            write_bindable_keeper (Mcp_server.workspace_config state) "sol";
            write_bindable_keeper (Mcp_server.workspace_config state) "luna";
            write_bindable_keeper (Mcp_server.workspace_config state) "nova";
            write_bindable_keeper (Mcp_server.workspace_config state) "peer";
            write_bindable_keeper (Mcp_server.workspace_config state) "vega";
            write_bindable_keeper (Mcp_server.workspace_config state) "linky";
            write_bindable_keeper (Mcp_server.workspace_config state) "gone";
            write_bindable_keeper (Mcp_server.workspace_config state) "locked";
            Fun.protect
              ~finally:(fun () ->
                Env_config_slack.configure_connector Env_config_slack.Enabled;
                Channel_gate_slack_state.clear_startup_error ();
                List.iter
                  (fun keeper_name ->
                     Server_slack_in_process_gateway.stop_keeper_app ~keeper_name)
                  [ "sol"; "luna"; "nova"; "peer"; "vega"; "ghost"; "linky"; "gone"; "locked" ];
                Slack_apps.set_keeper_apps ~folder_problems:[] [])
              (fun () ->
                let clock = Eio.Stdenv.clock env in
                Eio.Switch.run (fun sw ->
                  let headers =
                    Masc_test_rbac_fixture.admin_headers
                      ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
                  in
                  let post_bind body =
                    let raw =
                      dispatch_gate_route ~meth:"POST" ~body ~sw ~clock state ~headers
                        "/api/v1/gate/connector/bind?name=slack"
                    in
                    let status, json = parse_http_response raw in
                    (status, json, raw)
                  in
                  let post_unbind body =
                    let raw =
                      dispatch_gate_route ~meth:"POST" ~body ~sw ~clock state ~headers
                        "/api/v1/gate/connector/unbind?name=slack"
                    in
                    let status, json = parse_http_response raw in
                    (status, json, raw)
                  in
                  let find_keeper_app json name =
                    json |> U.member "slack_apps" |> U.member "apps" |> U.to_list
                    |> List.find_opt (fun row ->
                         row |> U.member "kind" |> U.to_string = "keeper"
                         && row |> U.member "keeper_name" |> U.to_string_option = Some name)
                  in
                  (* Prepare sol with a saved 0o600 app file blocked by 1 channel + 1 DM row. *)
                  let sol_app_tok = "xapp-1-sol-auto-start-001" in
                  let sol_bot_tok = "xoxb-" ^ "sol-auto-start-001" in
                  (match
                     Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"sol"
                       ~app_token:sol_app_tok ~bot_token:sol_bot_tok
                   with
                   | Ok () -> ()
                   | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C123" ~keeper_name:"sol"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  (match
                     Channel_gate_slack_state.bind_direct_messages ~team_id:"T123"
                       ~keeper_name:"sol" ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  Slack_apps.upsert_keeper_app ~keeper_name:"sol"
                    (Slack_apps.Not_starting
                       (Slack_app.Rows_remain
                          { channels = [ "C123" ]; direct_messages = [ "T123" ] }));

                  (* Unbinding channel C123 updates remaining_channels live while DM T123 remains. *)
                  let status, json, raw =
                    post_unbind {|{"channel_id":"C123","keeper_name":"sol"}|}
                  in
                  check int "first unbind returns 200" 200 status;
                  check bool "first unbind never echoes app_token" false
                    (contains ~needle:sol_app_tok raw);
                  check bool "first unbind never echoes bot_token" false
                    (contains ~needle:sol_bot_tok raw);
                  (match find_keeper_app json "sol" with
                   | None -> fail "expected sol row in slack_apps"
                   | Some row ->
                     check string "still rows_remain while DM row remains" "rows_remain"
                       (row |> U.member "phase" |> U.to_string);
                     check (list string) "remaining_channels updated to empty" []
                       (row |> U.member "remaining_channels" |> U.to_list |> List.map U.to_string);
                     check (list string) "remaining_direct_messages keeps T123" [ "T123" ]
                       (row |> U.member "remaining_direct_messages" |> U.to_list
                        |> List.map U.to_string));

                  (* A transient read failure between the two unbinds must
                     not permanently exclude this app from reconciliation. *)
                  let broken = Filename.concat dir "unreadable-bindings.json" in
                  Out_channel.with_open_text broken (fun ch -> output_string ch "[");
                  with_envs [ "MASC_SLACK_BINDING_STORE_PATH"; "SLACK_BINDING_STORE_PATH" ]
                    (Some broken) (fun () ->
                      Server_slack_in_process_gateway.reconcile_rows_remain_keeper_apps ~state);
                  check bool "unreadable rows keep sol paused" true
                    (match Slack_apps.keeper_app ~keeper_name:"sol" with
                     | Some (Slack_app.Not_started
                               (Slack_app.Refused (Slack_app.Rows_unreadable _))) -> true
                     | _ -> false);

                  (* Unbinding the last DM row T123 auto-starts sol's dedicated Slack app immediately. *)
                  let status, json, raw =
                    post_unbind
                      {|{"target_kind":"direct_messages","target_id":"T123","keeper_name":"sol"}|}
                  in
                  check int "second unbind returns 200" 200 status;
                  check bool "second unbind never echoes app_token" false
                    (contains ~needle:sol_app_tok raw);
                  check bool "second unbind never echoes bot_token" false
                    (contains ~needle:sol_bot_tok raw);
                  (match find_keeper_app json "sol" with
                   | None -> fail "expected sol row in slack_apps after auto-start"
                   | Some row ->
                     check string "auto-transitioned from rows_remain to verifying" "verifying"
                       (row |> U.member "phase" |> U.to_string));
                  check bool "Slack_apps state moved to Started Verifying" true
                    (Slack_apps.keeper_app ~keeper_name:"sol"
                     = Some (Slack_app.Started Slack_app.Verifying));

                  (* Reassigning shared channel & DM ownership via bind?name=slack also reconciles
                     and auto-starts the displaced rows_remain keeper. *)
                  let nova_app_tok = "xapp-1-nova-reassign-001" in
                  let nova_bot_tok = "xoxb-" ^ "nova-reassign-001" in
                  (match
                     Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"nova"
                       ~app_token:nova_app_tok ~bot_token:nova_bot_tok
                   with
                   | Ok () -> ()
                   | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C777" ~keeper_name:"nova"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  (match
                     Channel_gate_slack_state.bind_direct_messages ~team_id:"T777"
                       ~keeper_name:"nova" ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  Slack_apps.upsert_keeper_app ~keeper_name:"nova"
                    (Slack_apps.Not_starting
                       (Slack_app.Rows_remain
                          { channels = [ "C777" ]; direct_messages = [ "T777" ] }));
                  let status, json, _ =
                    post_bind {|{"channel_id":"C777","keeper_name":"peer"}|}
                  in
                  check int "reassign channel via bind returns 200" 200 status;
                  (match find_keeper_app json "nova" with
                   | None -> fail "expected nova row after channel reassignment"
                   | Some row ->
                     check string "nova stays rows_remain while DM T777 remains" "rows_remain"
                       (row |> U.member "phase" |> U.to_string);
                     check (list string) "nova remaining_channels cleared" []
                       (row |> U.member "remaining_channels" |> U.to_list |> List.map U.to_string));
                  let status, json, raw =
                    post_bind
                      {|{"target_kind":"direct_messages","target_id":"T777","keeper_name":"peer"}|}
                  in
                  check int "reassign DM via bind returns 200" 200 status;
                  check bool "bind reassignment never echoes app_token" false
                    (contains ~needle:nova_app_tok raw);
                  check bool "bind reassignment never echoes bot_token" false
                    (contains ~needle:nova_bot_tok raw);
                  (match find_keeper_app json "nova" with
                   | None -> fail "expected nova row after DM reassignment"
                   | Some row ->
                     check string "nova auto-started after last row reassigned" "verifying"
                       (row |> U.member "phase" |> U.to_string));
                  check bool "nova Slack_apps state moved to Started Verifying" true
                    (Slack_apps.keeper_app ~keeper_name:"nova"
                     = Some (Slack_app.Started Slack_app.Verifying));

                  (* Guards: disabled connector, shared startup_error, and discovery_pending must
                     skip reconciliation rather than starting/mutating Keeper apps. *)
                  (match
                     Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"vega"
                       ~app_token:"xapp-1-vega-guard-001" ~bot_token:("xoxb-" ^ "vega-guard-001")
                   with
                   | Ok () -> ()
                   | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                  let assert_guard_skips_reconcile ~label ~channel_id ~with_guard =
                    (match
                       Channel_gate_slack_state.bind ~channel_id ~keeper_name:"vega"
                         ~actor_name:"dashboard"
                     with
                     | Ok _ -> ()
                     | Error err -> fail err);
                    let expected =
                      Slack_app.Not_started
                        (Slack_app.Rows_remain { channels = [ channel_id ]; direct_messages = [] })
                    in
                    with_guard (fun () ->
                      Slack_apps.upsert_keeper_app ~keeper_name:"vega"
                        (Slack_apps.Not_starting
                           (Slack_app.Rows_remain
                              { channels = [ channel_id ]; direct_messages = [] }));
                      let status, _, _ =
                        post_unbind
                          (Printf.sprintf {|{"channel_id":"%s","keeper_name":"vega"}|} channel_id)
                      in
                      check int (label ^ " unbind returns 200") 200 status;
                      check bool (label ^ " keeps vega paused in rows_remain") true
                        (Slack_apps.keeper_app ~keeper_name:"vega" = Some expected))
                  in
                  assert_guard_skips_reconcile ~label:"disabled Slack connector" ~channel_id:"C801"
                    ~with_guard:(fun f ->
                      Env_config_slack.configure_connector Env_config_slack.Disabled;
                      Fun.protect
                        ~finally:(fun () ->
                          Env_config_slack.configure_connector Env_config_slack.Enabled)
                        f);
                  assert_guard_skips_reconcile ~label:"shared startup_error" ~channel_id:"C802"
                    ~with_guard:(fun f ->
                      Channel_gate_slack_state.record_startup_error "invalid trigger_policy";
                      Fun.protect
                        ~finally:(fun () -> Channel_gate_slack_state.clear_startup_error ())
                        f);
                  assert_guard_skips_reconcile ~label:"discovery_pending" ~channel_id:"C803"
                    ~with_guard:(fun f ->
                      Slack_apps.begin_keeper_app_load ();
                      Fun.protect
                        ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] [])
                        f);

                  (* Undeclared/deleted Keeper: stale rows_remain entry is removed instead of
                     auto-starting a Socket Mode gateway for a nonexistent Keeper. *)
                  (match
                     Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"ghost"
                       ~app_token:"xapp-1-ghost-001" ~bot_token:("xoxb-" ^ "ghost-001")
                   with
                   | Ok () -> ()
                   | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C804" ~keeper_name:"ghost"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  Slack_apps.upsert_keeper_app ~keeper_name:"ghost"
                    (Slack_apps.Not_starting
                       (Slack_app.Rows_remain { channels = [ "C804" ]; direct_messages = [] }));
                  let status, _, _ =
                    post_unbind {|{"channel_id":"C804","keeper_name":"ghost"}|}
                  in
                  check int "unbind for deleted keeper returns 200" 200 status;
                  check bool "deleted keeper entry is removed rather than auto-started" true
                    (Option.is_none (Slack_apps.keeper_app ~keeper_name:"ghost"));

                  (* Broken symlink app file surfaces Refused (Invalid_file) rather than silently
                     removing the entry; truly absent ENOENT file removes it cleanly. *)
                  let linky_path = Slack_apps.app_file ~base_path:dir ~keeper_name:"linky" in
                  Unix.symlink "/nonexistent/slack-linky.toml" linky_path;
                  Fun.protect
                    ~finally:(fun () -> try Unix.unlink linky_path with Unix.Unix_error _ -> ())
                    (fun () ->
                      (match
                         Channel_gate_slack_state.bind ~channel_id:"C805" ~keeper_name:"linky"
                           ~actor_name:"dashboard"
                       with
                       | Ok _ -> ()
                       | Error err -> fail err);
                      Slack_apps.upsert_keeper_app ~keeper_name:"linky"
                        (Slack_apps.Not_starting
                           (Slack_app.Rows_remain { channels = [ "C805" ]; direct_messages = [] }));
                      let status, json, _ =
                        post_unbind {|{"channel_id":"C805","keeper_name":"linky"}|}
                      in
                      check int "unbind for broken symlink returns 200" 200 status;
                      (match find_keeper_app json "linky" with
                       | None -> fail "broken symlink must not silently remove keeper app entry"
                       | Some row ->
                         check string "broken symlink transitions to refused" "refused"
                           (row |> U.member "phase" |> U.to_string)));
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C806" ~keeper_name:"gone"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  Slack_apps.upsert_keeper_app ~keeper_name:"gone"
                    (Slack_apps.Not_starting
                       (Slack_app.Rows_remain { channels = [ "C806" ]; direct_messages = [] }));
                  let status, _, _ =
                    post_unbind {|{"channel_id":"C806","keeper_name":"gone"}|}
                  in
                  check int "unbind for genuinely absent file returns 200" 200 status;
                  check bool "genuinely absent app file removes stale entry" true
                    (Option.is_none (Slack_apps.keeper_app ~keeper_name:"gone"));
                  if Unix.geteuid () <> 0 then (
                    let locked_path = Slack_apps.app_file ~base_path:dir ~keeper_name:"locked" in
                    (match
                       Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"locked"
                         ~app_token:"xapp-1-locked-001" ~bot_token:("xoxb-" ^ "locked-001")
                     with
                     | Ok () -> ()
                     | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                    Unix.chmod locked_path 0o000;
                    Fun.protect
                      ~finally:(fun () ->
                        try Unix.chmod locked_path 0o600 with Unix.Unix_error _ -> ())
                      (fun () ->
                        (match
                           Channel_gate_slack_state.bind ~channel_id:"C807" ~keeper_name:"locked"
                             ~actor_name:"dashboard"
                         with
                         | Ok _ -> ()
                         | Error err -> fail err);
                        Slack_apps.upsert_keeper_app ~keeper_name:"locked"
                          (Slack_apps.Not_starting
                             (Slack_app.Rows_remain
                                { channels = [ "C807" ]; direct_messages = [] }));
                        let status, json, _ =
                          post_unbind {|{"channel_id":"C807","keeper_name":"locked"}|}
                        in
                        check int "unbind for EACCES file returns 200" 200 status;
                        (match find_keeper_app json "locked" with
                         | None -> fail "EACCES must not silently remove keeper app entry"
                         | Some row ->
                           check string "EACCES file transitions to refused" "refused"
                             (row |> U.member "phase" |> U.to_string))));

                  (* A rows_remain keeper whose saved file reuses the shared token is refused cleanly. *)
                  (match
                     Server_slack_keeper_apps.write_app_file ~base_path:dir ~keeper_name:"luna"
                       ~app_token:"xapp-shared-secret-000" ~bot_token:("xoxb-" ^ "luna-uniq-2")
                   with
                   | Ok () -> ()
                   | Error err -> fail (Server_slack_keeper_apps.write_error_to_string err));
                  (match
                     Channel_gate_slack_state.bind ~channel_id:"C999" ~keeper_name:"luna"
                       ~actor_name:"dashboard"
                   with
                   | Ok _ -> ()
                   | Error err -> fail err);
                  Slack_apps.upsert_keeper_app ~keeper_name:"luna"
                    (Slack_apps.Not_starting
                       (Slack_app.Rows_remain { channels = [ "C999" ]; direct_messages = [] }));
                  let status, json, _ =
                    post_unbind {|{"channel_id":"C999","keeper_name":"luna"}|}
                  in
                  check int "unbind for conflicting keeper returns 200" 200 status;
                  (match find_keeper_app json "luna" with
                   | None -> fail "expected luna row in slack_apps"
                   | Some row ->
                     check string "duplicate shared token transitions to refused" "refused"
                       (row |> U.member "phase" |> U.to_string)))))))))

let test_slack_enabled_route_requires_admin_session () =
  with_temp_base_path (fun env _dir state fx ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let admin_headers =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
      let worker_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
      let path = "/api/v1/gate/connector/slack/enabled" in
      let anon_status, _ =
        parse_http_response
          (dispatch_gate_route ~meth:"POST" ~body:{|{"enabled":false}|} ~sw ~clock state
             ~headers:[] path)
      in
      check int "anonymous 401" 401 anon_status;
      let worker_status, _ =
        parse_http_response
          (dispatch_gate_route ~meth:"POST" ~body:{|{"enabled":false}|} ~sw ~clock state
             ~headers:worker_pat path)
      in
      check int "worker PAT 403" 403 worker_status;
      let admin_pat_status, _ =
        parse_http_response
          (dispatch_gate_route ~meth:"POST" ~body:{|{"enabled":false}|} ~sw ~clock state
             ~headers:admin_pat path)
      in
      check int "admin PAT 403" 403 admin_pat_status;
      let admin_status, _ =
        parse_http_response
          (dispatch_gate_route ~meth:"POST" ~body:"{}" ~sw ~clock state
             ~headers:admin_headers path)
      in
      check int "admin session reaches validation 400" 400 admin_status))

let test_slack_enabled_route_persists_bool_and_hot_toggles () =
  init_runtime_default_for_tests ();
  let previous_connector = Env_config_slack.connector_state () in
  let previous_slack_policy = Runtime_params.get Connector_trigger_params.slack in
  let previous_discord_policy = Runtime_params.get Connector_trigger_params.discord in
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        with_env "SLACK_APP_TOKEN" None (fun () ->
          with_env "SLACK_BOT_TOKEN" None (fun () ->
            Channel_gate_connector.register (module Channel_gate_slack_state);
            Config_dir_resolver.reset ();
            let runtime_path =
              Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:dir
            in
            Fs_compat.mkdir_p (Filename.dirname runtime_path);
            (match Fs_compat.save_file_atomic runtime_path runtime_toml with
             | Ok () -> ()
             | Error msg -> Alcotest.failf "seed runtime.toml failed: %s" msg);
            Fun.protect
              ~finally:(fun () ->
                Env_config_slack.configure_connector previous_connector;
                Connector_trigger_params.set_slack_configured previous_slack_policy;
                Connector_trigger_params.set_discord_configured previous_discord_policy;
                Runtime_params.clear ~base_path:dir Connector_trigger_params.slack;
                Runtime_params.clear ~base_path:dir Connector_trigger_params.discord;
                Channel_gate_slack_state.clear_startup_error ();
                Slack_apps.set_keeper_apps ~folder_problems:[] [];
                Config_dir_resolver.reset ();
                init_runtime_default_for_tests ())
              (fun () ->
                let clock = Eio.Stdenv.clock env in
                Eio.Switch.run (fun sw ->
                  Env_config_slack.configure_connector Env_config_slack.Disabled;
                  Server_slack_in_process_gateway.start ~sw ~env ~state;
                  let headers =
                    Masc_test_rbac_fixture.admin_headers
                      ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
                  in
                  let post path body =
                    parse_http_response
                      (dispatch_gate_route ~meth:"POST" ~body ~sw ~clock state ~headers path)
                  in
                  let path = "/api/v1/gate/connector/slack/enabled" in
                  (* Validation rejects missing/non-bool/extra keys with 400 *)
                  let status, _ = post path "{}" in
                  check int "missing enabled -> 400" 400 status;
                  let status, _ = post path {|{"enabled":"true"}|} in
                  check int "string enabled -> 400" 400 status;
                  let status, _ = post path {|{"enabled":true,"extra":1}|} in
                  check int "unknown field -> 400" 400 status;
                  (* Hot-enable from Disabled boot state *)
                  let status, json = post path {|{"enabled":true}|} in
                  check int "hot-enable returns 200" 200 status;
                  check bool "hot-enable ok=true" true (json |> U.member "ok" |> U.to_bool);
                  check bool "hot-enable enabled=true" true
                    (json |> U.member "enabled" |> U.to_bool);
                  check string "hot-enable reload_scope=hot_reload" "hot_reload"
                    (json |> U.member "reload_scope" |> U.to_string);
                  check bool "Env_config_slack is Enabled" true
                    (Env_config_slack.connector_state () = Env_config_slack.Enabled);
                  (match Server_slack_connector_config.load ~path:runtime_path with
                   | Ok Env_config_slack.Enabled -> ()
                   | Ok (Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _)
                   | Error _ ->
                     fail "expected runtime.toml [slack] enabled = true");
                  check bool "status_json enabled=true" true
                    (Channel_gate_slack_state.status_json () |> U.member "enabled" |> U.to_bool);
                  (* Hot-disable back to Disabled *)
                  let status, json = post path {|{"enabled":false}|} in
                  check int "hot-disable returns 200" 200 status;
                  check bool "hot-disable enabled=false" false
                    (json |> U.member "enabled" |> U.to_bool);
                  check bool "Env_config_slack is Disabled" true
                    (Env_config_slack.connector_state () = Env_config_slack.Disabled);
                  (match Server_slack_connector_config.load ~path:runtime_path with
                   | Ok Env_config_slack.Disabled -> ()
                   | Ok (Env_config_slack.Enabled | Env_config_slack.Invalid_configuration _)
                   | Error _ ->
                     fail "expected runtime.toml [slack] enabled = false");
                  check bool "status_json enabled=false" false
                    (Channel_gate_slack_state.status_json () |> U.member "enabled" |> U.to_bool);
                  (* Concurrent reload_keeper_app while disabled must fail without reviving
                     a phantom Closed Gateway_unavailable entry in Slack_apps. *)
                  check bool "reload_keeper_app rejected while Slack is disabled" true
                    (Result.is_error
                       (Server_slack_in_process_gateway.reload_keeper_app ~state
                          ~keeper_name:"sol" ~app_token:"xapp-1-disabled-race"
                          ~bot_token:("xoxb-" ^ "disabled-race")));
                  check bool "disabled reload_keeper_app leaves no phantom Slack_apps entry" true
                    (Option.is_none (Slack_apps.keeper_app ~keeper_name:"sol"));
                  (* Poll lane short-circuits while hot-disabled without touching cursor disk state. *)
                  check bool "poll lane observes disabled connector state" false
                    (Server_slack_poll_lane.For_testing.is_connector_enabled ());
                  Server_slack_poll_lane.For_testing.poll_cycle ~clock
                    ~token:("xoxb-" ^ "disabled-poll-unused") ~bot_user_id:(Some "U_BOT")
                    ~base_dir:dir ~capacity:10 ();
                  check bool "disabled poll_cycle writes no poll-cursor.json" false
                    (Sys.file_exists
                       (Filename.concat
                          (Common.connector_state_dir_of_base ~base_path:dir Common.Connector_slack)
                          "poll-cursor.json"));
                  (* config/patch hot-syncs slack.trigger_policy and discord.trigger_policy *)
                  let config = Mcp_server.workspace_config state in
                  let current_sha =
                    match
                      Server_dashboard_http_candle_config.config_schema_json
                        ~base_path:dir
                        ~target:Server_dashboard_http_candle_config.Target_runtime ()
                    with
                    | Ok schema_json ->
                      schema_json |> U.member "data" |> U.member "file_sha256" |> U.to_string
                    | Error _ -> fail "expected runtime schema read to succeed"
                  in
                  let patch_body =
                    Printf.sprintf
                      {|{"target":"runtime","dry_run":false,"expected_sha256":%S,"changes":[
                        {"op":"set_bool","table":"slack","key":"enabled","value":true},
                        {"op":"set_scalar","table":"slack","key":"trigger_policy","value":"all"},
                        {"op":"set_scalar","table":"discord","key":"trigger_policy","value":"mention_only"}
                      ]}|}
                      current_sha
                  in
                  (match
                     Server_dashboard_http_candle_config.config_patch_json
                       ~config ~actor:"admin-test" ~caller:None ~body_str:patch_body ()
                   with
                   | Error (st, err_json) ->
                     Alcotest.failf "config_patch_json failed (HTTP %d): %s"
                       (Httpun.Status.to_code st) (Yojson.Safe.to_string err_json)
                   | Ok resp ->
                     check string "patch reload_scope is hot_reload" "hot_reload"
                       (resp |> U.member "data" |> U.member "reload_scope" |> U.to_string);
                     check bool "patch hot-enabled Slack" true
                       (Env_config_slack.connector_state () = Env_config_slack.Enabled);
                     check string "patch synced slack.trigger_policy" "all"
                       (Slack_gateway_state.trigger_policy_to_string
                          (Runtime_params.get Connector_trigger_params.slack));
                     check string "patch synced discord.trigger_policy" "mention_only"
                       (Discord_gateway_state.trigger_policy_to_string
                          (Runtime_params.get Connector_trigger_params.discord)));
                  (* A pending policy edit must clear the older override even
                     when a later enable has already read that policy. *)
                  let save text =
                    match Runtime.save_config_text ~runtime_config_path:runtime_path text with
                    | Ok receipt -> receipt.Runtime.order
                    | Error detail -> failf "could not save policy fixture: %s" detail
                  in
                  let policy_text = runtime_toml ^ "\n[slack]\ntrigger_policy = \"mention_only\"\n" in
                  let edit = save policy_text in
                  let enable = save (policy_text ^ "enabled = true\n") in
                  let override () =
                    check (result unit string) "override policy" (Ok ())
                      (Runtime_params.set ~base_path:dir Connector_trigger_params.slack
                         Slack_gateway_state.All)
                  in
                  let apply commit_order policy =
                    Server_slack_in_process_gateway.apply_trigger_policy ~commit_order
                      ~clear_override_for_base_path:dir policy
                  in
                  let expect label expected =
                    check string label expected (Slack_gateway_state.trigger_policy_to_string
                      (Runtime_params.get Connector_trigger_params.slack))
                  in
                  override ();
                  check (result unit string) "later enable" (Ok ())
                    (Server_slack_in_process_gateway.set_enabled ~commit_order:enable ~enabled:true ());
                  expect "enable preserves override" "all";
                  apply edit Slack_gateway_state.Mention_only;
                  expect "pending edit clears override" "mention_only";
                  let newer = save runtime_toml in
                  apply newer Slack_gateway_state.Mention_or_thread;
                  override ();
                  apply edit Slack_gateway_state.Mention_only;
                  expect "superseded edit cannot clear newer override" "all")))))))

let test_check_session_expiry () =
  let module Check = Server_mcp_catalog_check in
  let module Fx = Masc_test_rbac_fixture in
  let now = ref Fx.default_now_ms in
  Eio_main.run (fun env ->
    Fx.with_fixture ~now_ms:(fun () -> !now) ~operator_keepers:["probe-fixture"] (fun fx ->
      let trusted = Result.get_ok (Authz_zone.read fx.zone) in
      let session = Result.get_ok (Authz_browser_session.authenticate trusted ~now_ms:!now fx.admin_session) in
      let caller =
        { Masc.Auth_gate.principal = Authz_types.Principal.Human fx.admin_user_id
        ; binding = Masc.Auth_gate.Session session.session_id
        ; pat_binding = Authz_types.Pat_binding.Not_pat
        ; role = Masc_domain.Admin
        ; narrowing = Auth.Unnarrowed } in
      let config = Workspace.default_config fx.base_path in
      let target = Option.get (Check.parse {|{"account":"default","keeper":"probe-fixture","provider":"github"}|}) in
      let run () = Check.check ~clock:(Eio.Stdenv.clock env) ~config ~caller target in
      let response = Option.get (run ()) in
      check string "no stored account, no remote check" "not_attached" U.(member "status" response |> to_string);
      now := !now + Authz_session_state.lifetime_ms + 1;
      check bool "same caller snapshot after expiry cannot return a result" true (Option.is_none (run ()))))

let test_all_connector_admin_routes_rbac_credentials_toggle_and_imessage_config () =
  init_runtime_default_for_tests ();
  let prev_slack = Env_config_slack.connector_state () in
  let prev_discord = Env_config_discord.connector_state () in
  let prev_telegram = Env_config_telegram.connector_state () in
  let prev_imessage = Env_config_imessage.connector_state () in
  let prev_imessage_cfg = Env_config_imessage.runtime_config () in
  with_temp_base_path (fun env dir state fx ->
    with_env Env_config_core.base_path_env_key (Some dir) (fun () ->
      with_sidecar_paths "slack" dir (fun () ->
        with_sidecar_paths "discord" dir (fun () ->
          with_sidecar_paths "telegram" dir (fun () ->
            with_sidecar_paths "imessage" dir (fun () ->
              with_env "SLACK_APP_TOKEN" None (fun () ->
                with_env "SLACK_BOT_TOKEN" None (fun () ->
                  with_env "DISCORD_BOT_TOKEN" None (fun () ->
                    with_env "TELEGRAM_BOT_TOKEN" None (fun () ->
                      Channel_gate_connector.register (module Channel_gate_slack_state);
                      Channel_gate_connector.register (module Channel_gate_discord_state);
                      Channel_gate_connector.register (module Channel_gate_telegram_state);
                      Channel_gate_connector.register (module Channel_gate_imessage_state);
                      let runtime_path =
                        Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:dir
                      in
                      Fs_compat.mkdir_p (Filename.dirname runtime_path);
                      (match Fs_compat.save_file_atomic runtime_path runtime_toml with
                       | Ok () -> ()
                       | Error msg -> Alcotest.failf "seed runtime.toml failed: %s" msg);
                      Fun.protect
                        ~finally:(fun () ->
                          Env_config_slack.configure_connector prev_slack;
                          Env_config_slack.configure_shared_file_tokens None;
                          Env_config_discord.configure_connector prev_discord;
                          Env_config_discord.configure_file_token None;
                          Env_config_telegram.configure_connector prev_telegram;
                          Env_config_telegram.configure_file_token None;
                          Env_config_imessage.configure_connector prev_imessage;
                          Env_config_imessage.configure_runtime_config prev_imessage_cfg;
                          Channel_gate_slack_state.clear_startup_error ();
                          Channel_gate_discord_state.clear_startup_error ();
                          Channel_gate_imessage_state.clear_startup_error ();
                          Slack_apps.set_keeper_apps ~folder_problems:[] [];
                          init_runtime_default_for_tests ())
                        (fun () ->
                           let clock = Eio.Stdenv.clock env in
                           Eio.Switch.run (fun sw ->
                             Env_config_slack.configure_connector Env_config_slack.Disabled;
                             Env_config_discord.configure_connector Env_config_discord.Disabled;
                             Env_config_telegram.configure_connector (Invalid_configuration "invalid Telegram");
                             Env_config_imessage.configure_connector (Invalid_configuration "invalid Messages");
                             List.iter (fun descriptor ->
                               check bool "invalid switch is inactive" false U.(member "enabled" descriptor |> to_bool);
                               check string "invalid switch is distinct from an explicit disable" "invalid"
                                 U.(member "config_state" descriptor |> member "state" |> to_string))
                               [Channel_gate_telegram_state.connector_json ();
                                Channel_gate_imessage_state.connector_json ()];
                             Env_config_telegram.configure_connector Env_config_telegram.Disabled;
                             Env_config_imessage.configure_connector Env_config_imessage.Disabled;
                             Server_slack_in_process_gateway.start ~sw ~env ~state;
                             Server_discord_in_process_gateway.start ~sw ~env ~clock ~state;
                             Server_telegram_in_process_gateway.start ~sw ~env ~state;
                             Server_imessage_in_process_gateway.start ~sw ~env ~state;
                             let admin_headers =
                               Masc_test_rbac_fixture.admin_headers
                                 ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
                             in
                             let worker_pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
                             let req ~meth ?(headers = admin_headers) ?(body = "") path =
                               let raw =
                                 dispatch_gate_route ~meth ~body ~slack_app_token_check:slack_answers
                                   ~sw ~clock state ~headers path
                               in
                               let code, json = parse_http_response raw in
                               (code, json, raw)
                             in
                             (* 1. RBAC: all new endpoints reject anonymous (401) and worker PAT (403) *)
                             let shared_rbac_body =
                               Printf.sprintf {|{"app_token":%S,"bot_token":%S}|}
                                 "xapp-1-a" ("xoxb-" ^ "b")
                             in
                             List.iter
                               (fun (meth, path, body) ->
                                  let anon_code, _, _ = req ~meth ~headers:[] ~body path in
                                  check int (meth ^ " " ^ path ^ " anon 401") 401 anon_code;
                                  let worker_code, _, _ =
                                    req ~meth ~headers:worker_pat ~body path
                                  in
                                  check int (meth ^ " " ^ path ^ " worker 403") 403 worker_code)
                               [ "POST", "/api/v1/keepers/oauth/check-tools",
                                 {|{"keeper":"alpha","provider":"github","account":"default"}|}
                               ; "POST", "/api/v1/gate/connector/check", {|{"name":"discord"}|}
                               ; "POST", "/api/v1/gate/connector/discord/enabled", {|{"enabled":true}|}
                               ; "POST", "/api/v1/gate/connector/telegram/enabled", {|{"enabled":true}|}
                               ; "POST", "/api/v1/gate/connector/imessage/enabled", {|{"enabled":true}|}
                               ; "POST", "/api/v1/gate/connector/discord/credentials", {|{"bot_token":"t"}|}
                               ; "DELETE", "/api/v1/gate/connector/discord/credentials", "{}"
                               ; "POST", "/api/v1/gate/connector/telegram/credentials", {|{"bot_token":"t"}|}
                               ; "DELETE", "/api/v1/gate/connector/telegram/credentials", "{}"
                               ; "POST", "/api/v1/gate/connector/slack/shared-credentials", shared_rbac_body
                               ; "DELETE", "/api/v1/gate/connector/slack/shared-credentials", "{}"
                               ; "POST", "/api/v1/gate/connector/imessage/config", {|{"reply_mode":"self-chat"}|}
                               ];
                             let catalog body = req ~meth:"POST" ~body "/api/v1/keepers/oauth/check-tools" in
                             List.iter (fun body ->
                               let code, _, _ = catalog body in
                               check int "a catalog check requires one declared account" 400 code)
                               [{|{"keeper":"alpha","provider":"github"}|};
                                {|{"keeper":"alpha","provider":"github","account":"work"}|};
                                {|{"keeper":"alpha","provider":"atlassian","account":"default","account":"work"}|};
                                {|{"keeper":"alpha","provider":"atlassian","account":"work","tool":"run"}|}];
                             let probe body = req ~meth:"POST" ~body "/api/v1/gate/connector/check" in
                             let code, result, raw = probe {|{"name":"discord"}|} in
                             check int "operator can diagnose a disabled bot" 200 code;
                             check string "never contacts a disabled connector" "disabled"
                               U.(member "status" result |> to_string);
                             check bool "check is not cached" true (contains ~needle:"no-store" raw);
                             let code, _, _ = probe {|{"name":"discord","message":"test"}|} in
                             check int "no message input" 400 code;
                             (* 2. Discord / Telegram / iMessage enabled toggles persist & flip live *)
                             let code, json, _ =
                               req ~meth:"POST" ~body:{|{"enabled":true}|}
                                 "/api/v1/gate/connector/discord/enabled"
                             in
                             check int "discord enable 200" 200 code;
                             check bool "discord enabled=true" true
                               (json |> U.member "enabled" |> U.to_bool);
                             check bool "Env_config_discord is Enabled" true
                               (Env_config_discord.is_enabled ());
                             let code, _, _ =
                               req ~meth:"POST" ~body:{|{"enabled":false}|}
                                 "/api/v1/gate/connector/discord/enabled"
                             in
                             check int "discord disable 200" 200 code;
                             check bool "Env_config_discord is Disabled" false
                               (Env_config_discord.is_enabled ());
                             let code, _, _ =
                               req ~meth:"POST" ~body:{|{"enabled":true}|}
                                 "/api/v1/gate/connector/telegram/enabled"
                             in
                             check int "telegram enable 200" 200 code;
                             check bool "Env_config_telegram is Enabled" true
                               (Env_config_telegram.is_enabled ());
                             let code, _, _ =
                               req ~meth:"POST" ~body:{|{"enabled":false}|}
                                 "/api/v1/gate/connector/telegram/enabled"
                             in
                             check int "telegram disable 200" 200 code;
                             check bool "Env_config_telegram is Disabled" false
                               (Env_config_telegram.is_enabled ());
                             with_env "MASC_IMESSAGE_CHAT_DB_PATH"
                               (Some (Filename.concat dir "missing-chat.db"))
                               (fun () ->
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:{|{"enabled":true}|}
                                      "/api/v1/gate/connector/imessage/enabled"
                                  in
                                  check int "imessage enable 200" 200 code;
                                  check bool "Env_config_imessage is Enabled" true
                                    (Env_config_imessage.is_enabled ());
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:{|{"enabled":false}|}
                                      "/api/v1/gate/connector/imessage/enabled"
                                  in
                                  check int "imessage disable 200" 200 code;
                                  check bool "Env_config_imessage is Disabled" false
                                    (Env_config_imessage.is_enabled ()));
                             (* 3. Discord & Telegram 0600 credentials POST/DELETE (stay disabled to avoid live network) *)
                             let disc_tok = "discord-route-token-fixture" in
                             let code, json, raw =
                               req ~meth:"POST"
                                 ~body:(Printf.sprintf {|{"bot_token":%S}|} disc_tok)
                                 "/api/v1/gate/connector/discord/credentials"
                             in
                             check int "discord credentials POST 200" 200 code;
                             check string "discord credential_source=file" "file"
                               (json |> U.member "credential_source" |> U.to_string);
                             check bool "discord response never echoes token" false
                               (contains ~needle:disc_tok raw);
                             let code, json, _ =
                               req ~meth:"DELETE" ~body:"{}"
                                 "/api/v1/gate/connector/discord/credentials"
                             in
                             check int "discord credentials DELETE 200" 200 code;
                             check bool "discord delete removed=true" true
                               (json |> U.member "removed" |> U.to_bool);
                             check string "discord credential_source=none after delete" "none"
                               (json |> U.member "credential_source" |> U.to_string);
                             let tg_tok = "12345:telegram-route-token-fixture" in
                             let code, json, raw =
                               req ~meth:"POST"
                                 ~body:(Printf.sprintf {|{"bot_token":%S}|} tg_tok)
                                 "/api/v1/gate/connector/telegram/credentials"
                             in
                             check int "telegram credentials POST 200" 200 code;
                             check string "telegram credential_source=file" "file"
                               (json |> U.member "credential_source" |> U.to_string);
                             check bool "telegram response never echoes token" false
                               (contains ~needle:tg_tok raw);
                             check string "telegram status_json emits credential_source=file" "file"
                               (Channel_gate_telegram_state.status_json ()
                                |> U.member "credential_source" |> U.to_string);
                             let code, json, _ =
                               req ~meth:"DELETE" ~body:"{}"
                                 "/api/v1/gate/connector/telegram/credentials"
                             in
                             check int "telegram credentials DELETE 200" 200 code;
                             check bool "telegram delete removed=true" true
                               (json |> U.member "removed" |> U.to_bool);
                             (* 4. Slack shared-credentials conflict check (409) & CRUD *)
                             let keeper_app = "xapp-1-keeper-clash-app" in
                             let keeper_bot = "xoxb-" ^ "keeper-clash-bot" in
                             (match
                                Server_slack_keeper_apps.write_app_file ~base_path:dir
                                  ~keeper_name:"sol" ~app_token:keeper_app ~bot_token:keeper_bot
                              with
                              | Ok () -> ()
                              | Error err ->
                                fail (Server_slack_keeper_apps.write_error_to_string err));
                             let code, _, raw =
                               req ~meth:"POST"
                                 ~body:
                                   (Printf.sprintf {|{"app_token":%S,"bot_token":%S}|}
                                      keeper_app ("xoxb-" ^ "unique-shared-bot"))
                                 "/api/v1/gate/connector/slack/shared-credentials"
                             in
                             check int "slack shared colliding with keeper app returns 409" 409 code;
                             check bool "409 never echoes colliding token" false
                               (contains ~needle:keeper_app raw);
                             let shared_app = "xapp-1-unique-shared-app" in
                             let shared_bot = "xoxb-" ^ "unique-shared-bot-2" in
                             (* A token Slack does not accept is not saved, so the
                                running shared connection is not replaced. *)
                             let saved_shared_tokens () =
                               match
                                 Server_connector_credentials.read_slack_shared_tokens
                                   ~base_path:dir
                               with
                               | Ok tokens -> Option.is_some tokens
                               | Error detail -> fail detail
                             in
                             let code, json, raw =
                               req ~meth:"POST"
                                 ~body:
                                   (Printf.sprintf {|{"app_token":%S,"bot_token":%S}|}
                                      shared_app refused_bot_token)
                                 "/api/v1/gate/connector/slack/shared-credentials"
                             in
                             check int "a shared bot token Slack refuses returns 400" 400 code;
                             check string "400 says Slack refused it" "refused"
                               (json |> U.member "token_check" |> U.member "outcome" |> U.to_string);
                             check bool "a refused shared token is not saved" false
                               (saved_shared_tokens ());
                             check bool "400 never echoes the refused bot_token" false
                               (contains ~needle:refused_bot_token raw);
                             let code, json, _ =
                               req ~meth:"POST"
                                 ~body:
                                   (Printf.sprintf {|{"app_token":%S,"bot_token":%S}|}
                                      unanswered_app_token shared_bot)
                                 "/api/v1/gate/connector/slack/shared-credentials"
                             in
                             check int "no answer from Slack about a shared token returns 503" 503 code;
                             check string "503 says Slack gave no answer" "no_answer"
                               (json |> U.member "token_check" |> U.member "outcome" |> U.to_string);
                             check bool "an unchecked shared token is not saved" false
                               (saved_shared_tokens ());
                             let code, json, raw =
                               req ~meth:"POST"
                                 ~body:
                                   (Printf.sprintf {|{"app_token":%S,"bot_token":%S}|}
                                      shared_app shared_bot)
                                 "/api/v1/gate/connector/slack/shared-credentials"
                             in
                             check int "slack shared credentials POST 200" 200 code;
                             check string "slack shared credential_source=file" "file"
                               (json |> U.member "credential_source" |> U.to_string);
                             check bool "slack shared response never echoes app_token" false
                               (contains ~needle:shared_app raw);
                             check bool "slack shared response never echoes bot_token" false
                               (contains ~needle:shared_bot raw);
                             let code, json, _ =
                               req ~meth:"DELETE" ~body:"{}"
                                 "/api/v1/gate/connector/slack/shared-credentials"
                             in
                             check int "slack shared credentials DELETE 200" 200 code;
                             check bool "slack shared delete removed=true" true
                               (json |> U.member "removed" |> U.to_bool);
                             (* 5. iMessage config route validation, persistence, blank removal, and status JSON *)
                             with_envs
                               [ "MASC_IMESSAGE_REPLY_MODE"
                               ; "MASC_IMESSAGE_POLL_INTERVAL_SEC"
                               ; "MASC_IMESSAGE_CHAT_DB_PATH"
                               ; "MASC_IMESSAGE_SELF_CHAT_GUID"
                               ; "MASC_IMESSAGE_CURSOR_PATH"
                               ]
                               None
                               (fun () ->
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:"{}"
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage empty config -> 400" 400 code;
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:{|{"reply_mode":"bogus"}|}
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage invalid reply_mode -> 400" 400 code;
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:{|{"poll_interval_sec":0.1}|}
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage low poll_interval_sec -> 400" 400 code;
                                  let code, _, _ =
                                    req ~meth:"POST" ~body:{|{"unknown":1}|}
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage unknown key -> 400" 400 code;
                                  let code, json, _ =
                                    req ~meth:"POST"
                                      ~body:
                                        {|{"reply_mode":"source-chat","poll_interval_sec":5.5,"chat_db_path":"/tmp/test-chat.db"}|}
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage valid config -> 200" 200 code;
                                  check bool "imessage config ok=true" true
                                    (json |> U.member "ok" |> U.to_bool);
                                  let im_status = Channel_gate_imessage_state.status_json () in
                                  let im_cfg = im_status |> U.member "imessage_config" in
                                  check string "imessage_config.reply_mode" "source-chat"
                                    (im_cfg |> U.member "reply_mode" |> U.to_string);
                                  check (float 0.001) "imessage_config.poll_interval_sec" 5.5
                                    (im_cfg |> U.member "poll_interval_sec" |> U.to_float);
                                  check string "imessage_config.chat_db_path" "/tmp/test-chat.db"
                                    (im_cfg |> U.member "chat_db_path" |> U.to_string);
                                  check string "imessage_config.cursor_path unset -> empty" ""
                                    (im_cfg |> U.member "cursor_path" |> U.to_string);
                                  (* Sending empty string clears key from runtime.toml & live override *)
                                  let code, _, _ =
                                    req ~meth:"POST"
                                      ~body:{|{"reply_mode":"","chat_db_path":""}|}
                                      "/api/v1/gate/connector/imessage/config"
                                  in
                                  check int "imessage clear fields -> 200" 200 code;
                                  let im_cfg_after =
                                    Channel_gate_imessage_state.status_json ()
                                    |> U.member "imessage_config"
                                  in
                                  check string "reply_mode cleared to empty" ""
                                    (im_cfg_after |> U.member "reply_mode" |> U.to_string);
                                  check string "chat_db_path cleared to empty" ""
                                    (im_cfg_after |> U.member "chat_db_path" |> U.to_string))))))))))))))

let test_keeper_status_http_200_valid_keeper () =
  init_runtime_default_for_tests ();
  with_temp_base_path (fun env _dir state fx ->
    let config = Mcp_server.workspace_config state in
    let json =
      `Assoc
        [ ("name", `String "valid_keeper")
        ; ("trace_id", `String "trace-valid_keeper")
        ]
    in
    let meta =
      match Masc_test_deps.meta_of_json_fixture json with
      | Ok m -> m
      | Error err -> Alcotest.failf "meta_of_json_fixture failed: %s" err
    in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error err -> Alcotest.failf "replace_snapshot failed: %s" err);
    (* A keeper is two files. The snapshot above holds runtime state; config
       owns the sandbox_profile, and since #32078 a keeper without one has no
       effective meta. keeper_exists then answers Error and this route
       answers Service_unavailable -- which is the 503 this case read where
       it expected 200. *)
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path
        ~base_path:config.Workspace.base_path
    in
    Fs_compat.mkdir_p keepers_dir;
    Out_channel.with_open_bin
      (Filename.concat keepers_dir "valid_keeper.toml")
      (fun oc ->
        output_string
          oc
          "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"gate route fixture\"\n");
    let headers = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let pat_token = Authz_credential_token.Pat.to_string fx.worker_pat in
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let pool =
        Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env)
      in
      Executor_pool_ref.For_testing.with_pool pool (fun () ->
        let base = Unix.realpath config.Workspace.base_path in
        let root = Unix.realpath (Workspace.masc_dir config) in
        let encode = Uri.pct_encode ~component:`Query_value in
        let binding = "expected_base_path=" ^ encode base ^ "&expected_masc_root=" ^ encode root in
        let capture_request = Httpun.Request.create `GET
            ("/api/v1/gate/keeper-kata-name?name=valid_keeper&" ^ binding) in
        let captured = match Routes.Sandbox_read_for_testing.capture_workspace state capture_request with
          | Ok config -> config | Error _ -> fail "matching workspace was refused" in
        let replacement = {config with Workspace.workspace_path = config.workspace_path ^ "-replacement"} in
        (match Mcp_server.set_workspace_config state replacement with
         | Ok () -> () | Error _ -> fail "same-root config replacement failed");
        check string "admitted request retains captured workspace config"
          config.workspace_path captured.workspace_path;
        check string "replacement is current for future requests"
          replacement.workspace_path (Mcp_server.workspace_config state).workspace_path;
        (match Mcp_server.set_workspace_config state config with
         | Ok () -> () | Error _ -> fail "could not restore fixture config");
        let response = dispatch_gate_route ~sw ~clock state ~headers "/api/v1/gate/keeper-status?name=valid_keeper" in
        let status, json = parse_http_response response in
        check int "http status 200" 200 status;
        check string "keeper name in response" "valid_keeper" (json |> U.member "name" |> U.to_string);
        check bool "ordinary status retains its checkout projection" true
          (json |> U.member "execution_context" |> U.member "repository_checkouts" <> `Null);
        check bool "ordinary status does not request Kata name observation" true
          (json |> U.member "sandbox_live" |> U.member "kata_name_observation" = `Null);
        let router = Routes.add_routes ~sw ~clock (Http_server_eio.Router.create ()) in
        List.iter (fun path ->
          match Http_server_eio.Router.routes router
                |> List.find_opt (fun route -> String.equal route.Http_server_eio.Router.path path) with
          | Some route -> check bool "sandbox read registers the channel_gate observation boundary" true
              (route.access = Masc.Route_access.Tool_observation {tool_name = "channel_gate"})
          | None -> fail "sandbox read route is missing")
          ["/api/v1/gate/keeper-sandbox-status"; "/api/v1/gate/keeper-kata-name"];
        let quota_key = match Masc.Rate_limit.agent_key_of_token_or_name ~token:pat_token () with
          | Some key -> key | None -> fail "route bearer has no agent quota key" in
        (* [remaining] refills with time (agent rate 20/s), so comparing two
           readings fails when a refill crosses an integer between them. The
           stored bucket only changes when [check] runs for the key, so equal
           records mean neither route consumed or even checked the quota. *)
        let quota_before = match Masc.Rate_limit.For_testing.stored_agent_global_bucket ~key:quota_key with
          | Some bucket -> bucket
          | None -> fail "the status route did not charge the bearer's agent bucket" in
        let response = dispatch_gate_route ~sw ~clock state ~headers
            ("/api/v1/gate/keeper-sandbox-status?name=valid_keeper&" ^ binding) in
        let status, sandbox = parse_http_response response in
        check int "sandbox status 200" 200 status;
        check bool "status response attests admission" true
          (String.split_on_char '\n' response |> List.exists (fun line ->
            String.equal (String.lowercase_ascii (String.trim line)) "x-masc-workspace-read: matched-v1"));
        check bool "sandbox request uses the fast status projection" true
          (sandbox |> U.member "status_options" |> U.member "fast" |> U.to_bool);
        check bool "sandbox request disables checkout inspection" false
          (sandbox |> U.member "status_options" |> U.member "include_repository_checkouts" |> U.to_bool);
        check string "checkout not inspected" "not_inspected"
          (sandbox |> U.member "execution_context" |> U.member "repository_checkouts" |> U.member "state" |> U.to_string);
        check bool "inventory does not wait for name observation" false
          (sandbox |> U.member "status_options" |> U.member "include_kata_name_observation" |> U.to_bool);
        let response = dispatch_gate_route ~sw ~clock state ~headers
            ("/api/v1/gate/keeper-kata-name?name=valid_keeper&" ^ binding) in
        let status, name = parse_http_response response in
        check int "independent name status 200" 200 status;
        check bool "name response attests admission" true
          (String.split_on_char '\n' response |> List.exists (fun line ->
            String.equal (String.lowercase_ascii (String.trim line)) "x-masc-workspace-read: matched-v1"));
        check string "name response retains keeper" "valid_keeper" (name |> U.member "keeper" |> U.to_string);
        check bool "name response retains its observed network mode" true
          (match name |> U.member "network_mode" with `String value -> value <> "" | _ -> false);
        check string "non-Kata name observation" "not_applicable" (name |> U.member "state" |> U.to_string);
        check bool "non-Kata observation has no Kata selector verdict" true
          (name |> U.member "host_environment_alignment" = `Null);
        check bool "both independent routes preserve the operation bucket" true
          (Masc.Rate_limit.For_testing.stored_agent_global_bucket ~key:quota_key = Some quota_before);
        let status_unknown_name, unknown_name_json =
          parse_http_response
            (dispatch_gate_route ~sw ~clock state ~headers
               ("/api/v1/gate/keeper-kata-name?name=unregistered&" ^ binding))
        in
        check int "unknown keeper on kata-name returns 404" 404 status_unknown_name;
        check string "unknown keeper error matches status route"
          "unknown keeper: unregistered"
          (unknown_name_json |> U.member "error" |> U.to_string);
        List.iter (fun route ->
          let status, _ = parse_http_response (dispatch_gate_route ~sw ~clock state ~headers
              (route ^ "?name=unregistered")) in
          check int "unbound new route is refused" 400 status;
          let bad = "expected_base_path=" ^ encode (base ^ "-other") ^ "&expected_masc_root=" ^ encode root in
          let status, _ = parse_http_response (dispatch_gate_route ~sw ~clock state ~headers
              (route ^ "?name=unregistered&" ^ bad)) in
          check int "foreign workspace rejected before Keeper lookup" 409 status;
          let status, _ = parse_http_response (dispatch_gate_route ~sw ~clock state ~headers
              (route ^ "?name=valid_keeper&" ^ binding ^ "&expected_base_path=" ^ encode base)) in
          check int "duplicate workspace path rejected" 400 status)
          ["/api/v1/gate/keeper-sandbox-status"; "/api/v1/gate/keeper-kata-name"])))

let test_keeper_status_http_502_dispatch_failure () =
  with_temp_base_path (fun env _dir state fx ->
    let agents_dir = Workspace.agents_dir (Mcp_server.workspace_config state) in
    Fs_compat.mkdir_p agents_dir;
    let valid_path = Filename.concat agents_dir "valid_keeper.json" in
    let oc = open_out valid_path in
    output_string oc {|{"name":"analyst"}|};
    close_out oc;
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let req = Httpun.Request.create `GET "/api/v1/gate/keeper-status?name=valid_keeper" in
      let response_buf = Buffer.create 1024 in
      Server_auth.publish_server_state state;
      Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
        let conn =
          Httpun.Server_connection.create (fun reqd ->
            Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
              let args = `Assoc [ ("name", `String "analyst"); ("tail_order", `String "invalid_order_value") ] in
              Routes.respond_keeper_tool_json ~sw ~clock state req (Masc.Http_reqd.of_httpun reqd) ~tool_name:"masc_keeper_status" ~args))
        in
        let auth_headers =
          Masc_test_rbac_fixture.pat_headers fx.worker_pat
          |> List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v)
          |> String.concat ""
        in
        let request_str = Printf.sprintf "GET /api/v1/gate/keeper-status?name=valid_keeper HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nOrigin: http://127.0.0.1:8935\r\n%s\r\n" auth_headers in
        let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str in
        let rec feed off =
          let remaining = Bigstringaf.length bytes - off in
          if remaining > 0 then (
            let consumed = Httpun.Server_connection.read conn bytes ~off ~len:remaining in
            if consumed <= 0 then Alcotest.fail "httpun feed made no progress";
            feed (off + consumed))
        in
        feed 0;
        let rec flush () =
          match Httpun.Server_connection.next_write_operation conn with
          | `Write iovecs ->
              List.iter
                (fun (iov : Bigstringaf.t Httpun.IOVec.t) ->
                   Buffer.add_string response_buf
                     (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len))
                iovecs;
              let written =
                List.fold_left
                  (fun total (iov : Bigstringaf.t Httpun.IOVec.t) -> total + iov.len)
                  0 iovecs
              in
              Httpun.Server_connection.report_write_result conn (`Ok written);
              flush ()
          | `Yield | `Close _ -> ()
        in
        flush ();
        let status, json = parse_http_response (Buffer.contents response_buf) in
        check int "http status 502" 502 status;
        check bool "ok is false" false (json |> U.member "ok" |> U.to_bool);
        check bool "error contains message" true (String.length (json |> U.member "error" |> U.to_string) > 0))))

let test_sandbox_reads_share_a_single_worker_without_waiting_for_each_other () =
  with_temp_base_path (fun env _dir state _fx ->
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      let pool = Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Executor_pool_ref.For_testing.with_pool pool (fun () ->
        let config = Mcp_server.workspace_config state in
        let entered, enter = Eio.Promise.create () in
        let release, release_slow = Eio.Promise.create () in
        let fast, complete_fast = Eio.Promise.create () in
        let slow, complete_slow = Eio.Promise.create () in
        let run name fn = Server_dashboard_http_runtime_support.run_dashboard_compute
            ~sw ~clock ~config ~kind:Routes.Sandbox_read_for_testing.work_kind
            ~name (fun ~config:_ ~sw:_ -> fn ()) in
        Eio.Fiber.fork ~sw (fun () ->
          let result = run "sandbox-slow-fixture" (fun () ->
            Eio.Promise.resolve enter ();
            Eio.Promise.await release;
            "slow") in
          Eio.Promise.resolve complete_slow result);
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await entered);
        Eio.Fiber.fork ~sw (fun () ->
          Eio.Promise.resolve complete_fast (run "sandbox-fast-fixture" (fun () -> "fast")));
        let result = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await fast) in
        check string "other sandbox read completes before slow read" "fast" result;
        Eio.Promise.resolve release_slow ();
        check string "slow read still settles" "slow"
          (Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await slow)))))

let test_gate_message_http_status_codes () =
  let make_outbound status_opt : Channel_gate.outbound_message =
    { keeper_name = "luna"
    ; content = "accepted"
    ; structured = None
    ; turn_stats = None
    ; message_request =
        Option.map
          (fun status ->
             { Gate_protocol.request_id = "op-1"
             ; destination_type = "keeper"
             ; destination_id = "luna"
             ; channel = "discord"
             ; actor_id = Some "user-1"
             ; status
             ; modalities = [ "text" ]
             ; transport = Some "discord"
             ; metadata = []
             })
          status_opt
    }
  in
  check int "queued inbound turn answers 202 Accepted" 202
    (Routes.Sandbox_read_for_testing.http_status_code_of_outbound
       (make_outbound (Some Gate_protocol.Queued)));
  check int "running inbound turn answers 202 Accepted" 202
    (Routes.Sandbox_read_for_testing.http_status_code_of_outbound
       (make_outbound (Some Gate_protocol.Running)));
  check int "accepted inbound turn answers 202 Accepted" 202
    (Routes.Sandbox_read_for_testing.http_status_code_of_outbound
       (make_outbound (Some Gate_protocol.Accepted)));
  check int "completed turn answers 200 OK" 200
    (Routes.Sandbox_read_for_testing.http_status_code_of_outbound
       (make_outbound (Some Gate_protocol.Done)));
  check int "synchronous reply without message_request answers 200 OK" 200
    (Routes.Sandbox_read_for_testing.http_status_code_of_outbound
       (make_outbound None));
  check int "validation error answers 400 Bad Request" 400
    (Routes.Sandbox_read_for_testing.http_status_code_of_gate_error
       (Channel_gate.Validation Channel_gate.Empty_channel_user_id));
  check int "enqueue/keeper error answers 502 Bad Gateway" 502
    (Routes.Sandbox_read_for_testing.http_status_code_of_gate_error
       (Channel_gate.Keeper_error "store rejected"));
  check int "unavailable owner answers 503 Service Unavailable" 503
    (Routes.Sandbox_read_for_testing.http_status_code_of_gate_error
       Channel_gate.Dispatch_unavailable);
  check int "internal error answers 500 Internal Server Error" 500
    (Routes.Sandbox_read_for_testing.http_status_code_of_gate_error
       (Channel_gate.Internal "boom"))

let () =
  run "channel_gate_connector_routes"
    [
      ( "keeper_status_route_http_contract",
        [
          test_case "gate/message HTTP status mapping (202 vs 4xx/5xx)" `Quick
            test_gate_message_http_status_codes;
          test_case "error_json wire shape" `Quick
            test_error_json_wire_shape;
          test_case "unknown keeper error includes name" `Quick
            test_error_json_unknown_keeper_includes_name;
          test_case "HTTP 400 Bad Request on missing name" `Quick
            test_keeper_status_http_400_missing_name;
          test_case "HTTP 400 Bad Request on blank name" `Quick
            test_keeper_status_http_400_blank_name;
          test_case "HTTP 404 Not Found on unknown keeper" `Quick
            test_keeper_status_http_404_unknown_keeper;
          test_case "HTTP 503 Service Unavailable on corrupt meta read error" `Quick
            test_keeper_status_http_503_meta_read_error;
          test_case "HTTP 200 OK on valid keeper status dispatch" `Quick
            test_keeper_status_http_200_valid_keeper;
          test_case "HTTP 502 Bad Gateway on post-precheck dispatch failure" `Quick
            test_keeper_status_http_502_dispatch_failure;
          test_case "POST /api/v1/gate/connector/bind and unbind require admin session" `Quick
            test_connector_bind_unbind_requires_admin_session;
          test_case "Slack DM row binds and unbinds over the route" `Quick
            test_slack_direct_messages_bind_over_the_route;
          test_case "Slack bind returns 409 for Own_app keeper" `Quick
            test_slack_bind_refused_409_for_own_app_keeper;
          test_case "POST and DELETE /api/v1/gate/connector/slack/apps require admin session" `Quick
            test_slack_apps_routes_require_admin_session;
          test_case "Slack apps CRUD validates, checks conflicts/unbind_shared, writes 0o600, never echoes tokens" `Quick
            test_slack_apps_crud_validation_conflicts_unbind_and_no_token_echo;
          test_case "Slack unbind reconciles rows_remain keeper apps and auto-starts when cleared" `Quick
            test_slack_unbind_reconciles_rows_remain_keeper_app;
          test_case "POST /api/v1/gate/connector/slack/enabled requires admin session" `Quick
            test_slack_enabled_route_requires_admin_session;
          test_case "POST /api/v1/gate/connector/slack/enabled persists bool, hot-toggles, and config/patch syncs policies" `Quick
            test_slack_enabled_route_persists_bool_and_hot_toggles;
          test_case "Discord/Telegram/iMessage/Slack-shared admin routes enforce RBAC, 0600 credentials, 409 conflicts, and iMessage config hot-reload" `Quick
            test_all_connector_admin_routes_rbac_credentials_toggle_and_imessage_config;
          test_case "MCP check rechecks the session" `Quick test_check_session_expiry;
          test_case "sandbox reads do not monopolize one worker" `Quick
            test_sandbox_reads_share_a_single_worker_without_waiting_for_each_other;
        ] );

      ( "resolve_connector_status_name",
        [
          test_case "trims and lowercases the name" `Quick
            test_resolve_connector_status_name_trims_and_lowercases;
          test_case "ignores blank and absent input" `Quick
            test_resolve_connector_status_name_ignores_blank_inputs;
        ] );
      ( "sidecar_connector_state",
        [
          test_case "connector capability wire contract" `Quick
            test_connector_capability_wire_contract;
          test_case "slack bind persists binding and audit" `Quick
            test_slack_bind_persists_binding_and_audit;
          test_case "slack binding read errors are typed" `Quick
            test_slack_binding_store_error_is_typed;
          test_case "slack status surfaces binding read failure" `Quick
            test_slack_status_surfaces_binding_store_failure;
          test_case "slack default paths resolve under base path" `Quick
            test_slack_default_paths_resolve_under_base_path;
          test_case "telegram connector json reads runtime status" `Quick
            test_telegram_connector_json_reads_runtime_status;
          test_case "telegram status surfaces binding read failure" `Quick
            test_telegram_status_surfaces_binding_store_failure;
          test_case "slack connector json carries connector_id/display_name" `Quick
            test_slack_connector_json_carries_identity;
          test_case "slack credential error is a closed sum" `Quick
            test_slack_credential_error_is_a_closed_sum;
        ] );
    ]
