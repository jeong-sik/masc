open Masc
open Test_server_runtime_bootstrap_fixture

let test_health_json_surfaces_log_ring_summary () =
  Log.set_level Log.Info;
  Log.emit Log.Warn ~module_name:"HealthTest"
    "health-log-ring-summary-marker";
  let marker_seen =
    Log.Ring.recent ~limit:50 ~module_filter:"HealthTest" ()
    |> List.exists (fun (entry : Log.Ring.entry) ->
        entry.level = Log.Warn
        && String.equal entry.module_name "HealthTest"
        && String.equal entry.message "health-log-ring-summary-marker")
  in
  let request = Httpun.Request.create `GET "/health" in
  let json = Server_routes_http_runtime.make_health_json request in
  let open Yojson.Safe.Util in
  let logs = json |> member "logs" in
  let latest = logs |> member "latest" in
  Alcotest.(check string) "log ring active" "active"
    (logs |> member "status" |> to_string);
  Alcotest.(check bool) "total entries positive" true
    (logs |> member "total_entries" |> to_int > 0);
  Alcotest.(check bool) "retained entries positive" true
    (logs |> member "retained_entries" |> to_int > 0);
  Alcotest.(check bool) "recent window positive" true
    (logs |> member "recent_window" |> to_int > 0);
  Alcotest.(check bool) "recent warning count positive" true
    (logs |> member "recent_warnings" |> to_int > 0);
  Alcotest.(check bool) "warning marker retained in ring" true marker_seen;
  Alcotest.(check bool) "latest excludes message text" true
    (latest |> member "message" = `Null);
  Alcotest.(check bool) "latest excludes details payload" true
    (latest |> member "details" = `Null);
  ignore (logs |> member "file_sink" |> member "enabled" |> to_bool)

let check_otel_health_shape label json =
  let open Yojson.Safe.Util in
  let otel = json |> member "otel" in
  Alcotest.(check bool) (label ^ " otel object") true
    (match otel with `Assoc _ -> true | _ -> false);
  ignore (otel |> member "enabled" |> to_bool);
  Alcotest.(check bool) (label ^ " otel status bounded") true
    (List.mem
       (otel |> member "status" |> to_string)
       [ "ok"; "inactive"; "degraded"; "disabled" ]);
  (* Null until boot loads the OTel settings, which this test does not. *)
  Alcotest.(check bool) (label ^ " otel endpoint is a string or null") true
    (match otel |> member "endpoint" with `String _ | `Null -> true | _ -> false);
  ignore (otel |> member "service_name" |> to_string);
  ignore (otel |> member "exporter_active" |> to_bool);
  ignore (otel |> member "exporter_degraded" |> to_bool);
  ignore (otel |> member "consecutive_failures" |> to_int)
;;

let rec check_unique_object_keys path = function
  | `Assoc fields ->
    let keys = List.map fst fields in
    Alcotest.(check int)
      (Printf.sprintf "%s has unique object keys" path)
      (List.length keys)
      (List.length (List.sort_uniq String.compare keys));
    List.iter
      (fun (key, value) ->
        check_unique_object_keys (Printf.sprintf "%s.%s" path key) value)
      fields
  | `List values ->
    List.iteri
      (fun index value ->
        check_unique_object_keys (Printf.sprintf "%s[%d]" path index) value)
      values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> ()
;;

let full_phases = [ "health_response"; "json_serialize" ]

let timed_health_body ~expected ~listener request =
  let body, headers = Runtime_under_test.make_health_response_body ~listener
    ~request_authority:(test_request_authority ()) request in
  let timings = List.filter (fun (name, _) -> name = "server-timing") headers in
  Alcotest.(check int) "one lowercase timing header" 1 (List.length timings);
  check_health_request_timing ~expected (snd (List.hd timings));
  let json = Yojson.Safe.from_string body in
  check_unique_object_keys "$" json;
  Alcotest.(check string) "listener identity survives timed serialization" listener
    Yojson.Safe.Util.(json |> member "protocol" |> member "listener" |> to_string);
  json

let test_health_listener_label_names_the_request_protocol () =
  Alcotest.(check string) "an HTTP/1.1 request" "http/1.1"
    (Server_routes_http_runtime.listener_of_protocol Transport_metrics.H1);
  Alcotest.(check string) "an HTTP/2 request" "h2"
    (Server_routes_http_runtime.listener_of_protocol Transport_metrics.H2)

let test_health_request_timing_keeps_probe_shape () =
  List.iter (fun listener ->
    let request = Httpun.Request.create `GET "/health" in
    List.iter (fun () ->
      let json = timed_health_body ~expected:probe_phases ~listener request in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "timed default response remains a probe" "probe"
        (json |> member "health_detail" |> to_string);
      Alcotest.(check string) "full-health pointer remains unchanged" "/health?full=1"
        (json |> member "full_health_url" |> to_string);
      Alcotest.(check bool) "timings stay outside the JSON body" true
        (json |> member "server_timing" = `Null);
      Alcotest.(check bool) "probe does not gain full scans" true
        (json |> member "keeper_reaction_ledger" = `Null)) [(); ()])
    ["http/1.1"; "h2"]

let test_health_response_default_is_light_probe () =
  let request = Httpun.Request.create `GET "/health" in
  let json = Server_routes_http_runtime.make_health_response_json request in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "default health detail" "probe"
    (json |> member "health_detail" |> to_string);
  Alcotest.(check string) "full health pointer" "/health?full=1"
    (json |> member "full_health_url" |> to_string);
  Alcotest.(check bool) "startup stays on default health" true
    (match json |> member "startup" with `Assoc _ -> true | _ -> false);
  Alcotest.(check bool) "paths stay on default health" true
    (match json |> member "paths" with `Assoc _ -> true | _ -> false);
  check_otel_health_shape "default health" json;
  Alcotest.(check bool) "default health skips reaction ledger" true
    (json |> member "keeper_reaction_ledger" = `Null)

(* Nothing holds a full body: each request measures the sections itself, so a
   log line written after one answer is counted in the next. *)
let test_full_health_is_measured_when_it_is_asked () =
  with_temp_dir "health-full" (fun dir ->
      ignore (make_base_path_config_root dir);
      Adopted_workspace.with_adopted (Some dir) @@ fun () ->
      let previous_state = Server_auth.For_testing.snapshot_server_state () in
      Config_dir_resolver.reset ();
      Fun.protect
        ~finally:(fun () ->
          Server_auth.For_testing.restore_server_state previous_state;
          Config_dir_resolver.reset ())
        (fun () ->
          Server_auth.For_testing.restore_server_state
            (Some (Mcp_server.For_testing.create_state ~base_path:dir));
          let open Yojson.Safe.Util in
          let request = Httpun.Request.create `GET Server_health_paths.full in
          let logged json = json |> member "logs" |> member "total_entries" |> to_int in
          let first = Server_routes_http_runtime.make_health_response_json request in
          check_unique_object_keys "$" first;
          check_otel_health_shape "full health" first;
          Alcotest.(check string) "full health detail" "full"
            (first |> member "health_detail" |> to_string);
          Alcotest.(check string) "the waiting inventory's section"
            "masc.health.keeper_waiting_inventory.v1"
            (first |> member "keeper_waiting_inventory" |> member "schema" |> to_string);
          Alcotest.(check string) "the Skill catalog's section" "masc.skill_catalog.v1"
            (first |> member "skill_catalog" |> member "schema" |> to_string);
          let timed =
            first |> member "section_timings" |> to_list
            |> List.map (fun timing -> timing |> member "name" |> to_string)
          in
          (* A section with nothing to report is there as null. *)
          Alcotest.(check (list string)) "each timed section is in the body" []
            (List.filter (fun name -> not (List.mem name (keys first))) timed);
          Alcotest.(check bool) "the Memory writers' section is timed" true
            (List.mem "librarian" timed);
          Log.set_level Log.Info;
          Log.emit Log.Warn ~module_name:"HealthTest" "written between two answers";
          List.iter
            (fun listener ->
               let next = timed_health_body ~expected:full_phases ~listener request in
               Alcotest.(check string) "a timed answer keeps the full detail" "full"
                 (next |> member "health_detail" |> to_string);
               Alcotest.(check bool) "the next answer counts the new line" true
                 (logged next > logged first))
            [ "http/1.1"; "h2" ]))

let test_health_response_survives_deleted_cwd () =
  with_temp_dir "health-deleted-cwd" (fun dir ->
      let deleted_cwd = Filename.concat dir "deleted-cwd" in
      Unix.mkdir deleted_cwd 0o755;
      Adopted_workspace.with_adopted (Some dir) @@ fun () ->
      let saved_cwd = Sys.getcwd () in
      let expected_base_path =
        try Unix.realpath dir with
        | Unix.Unix_error _ -> dir
      in
      Config_dir_resolver.reset ();
      Unix.chdir deleted_cwd;
      Unix.rmdir deleted_cwd;
      Fun.protect
        ~finally:(fun () ->
          Unix.chdir saved_cwd;
          Config_dir_resolver.reset ())
        (fun () ->
          let request = Httpun.Request.create `GET "/health" in
          let json =
            Server_routes_http_runtime.make_health_response_json request
          in
          let open Yojson.Safe.Util in
          Alcotest.(check string)
            "deleted cwd health still returns probe"
            "probe"
            (json |> member "health_detail" |> to_string);
          Alcotest.(check string)
            "deleted cwd resolver falls back to base path"
            expected_base_path
            (json
             |> member "paths"
             |> member "effective_base_path"
             |> to_string)))

let test_startup_state_readiness_before_init () =
  Server_startup_state.reset ();
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "not ready before init" false current.state_ready;
  Alcotest.(check string) "phase is blocking" "blocking"
    (Server_startup_state.phase_to_string current.phase)

let test_startup_state_readiness_after_init () =
  Server_startup_state.reset ();
  Server_startup_state.mark_state_ready ()
  |> Result.get_ok;
  let current = Server_startup_state.snapshot () in
  Alcotest.(check bool) "ready after init" true current.state_ready;
  Alcotest.(check string) "phase is ready" "ready"
    (Server_startup_state.phase_to_string current.phase)

let startup_http_response ?(meth = "GET") ?(headers = []) router path =
  let output = Buffer.create 512 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  let header_lines =
    List.map (fun (name, value) -> Printf.sprintf "%s: %s\r\n" name value) headers
    |> String.concat ""
  in
  let wire =
    Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%s\r\n" meth path header_lines
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
  ignore
    (Httpun.Server_connection.read_eof connection input ~off:0
       ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
        let bytes =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output
                (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output

(* Pin host/base_url so the shell the test runs in decides nothing. *)
let with_health_posture f =
  with_env "MASC_HOST" (Some "127.0.0.1") @@ fun () ->
  Masc_test_deps.with_http_base_url (Some "http://127.0.0.1:8935") f

(* The OpenAPI document names the listener a request was admitted on. The TLS
   listener admits a port-less Host at the https default port, and the
   document it serves is dialled back over https; the cleartext listener keeps
   http (#50025). *)
let test_openapi_servers_url_follows_the_admitted_authority () =
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup)
    (fun () ->
       Eio_main.run @@ fun _env ->
       Masc_test_rbac_fixture.with_fixture @@ fun rbac ->
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state @@
         Some
           (Mcp_server.For_testing.create_state
              ~base_path:rbac.Masc_test_rbac_fixture.base_path);
       Server_startup_state.mark_state_ready () |> Result.get_ok;
       let cleartext_authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       let tls_authority =
         let trust_policy =
           match
             Server_request_authority.make_trust_policy
               ~bind_host:"127.0.0.1" ~bind_port:8935 ~https_port:(Some 443)
               ~explicit_base_url:None
           with
           | Ok policy -> policy
           | Error error ->
             Alcotest.fail (Server_request_authority.trust_policy_error_to_string error)
         in
         let request =
           Httpun.Request.create
             ~headers:(Httpun.Headers.of_list [ "host", "127.0.0.1" ])
             `GET "/api/v1/openapi.json"
         in
         match Server_request_authority.classify_http1_request ~trust_policy request with
         | Server_request_authority.Single authority -> authority
         | Server_request_authority.Missing | Server_request_authority.Multiple
         | Server_request_authority.Malformed | Server_request_authority.Untrusted ->
           Alcotest.fail "a port-less host on the TLS listener must be admitted"
       in
       let router =
         Server_routes_http_routes_frontend.add_routes (Http_server_eio.Router.create ())
       in
       let headers = Masc_test_rbac_fixture.admin_headers rbac in
       let document authority =
         Server_request_authority.with_current authority @@ fun () ->
         startup_http_response ~headers router "/api/v1/openapi.json"
       in
       let cleartext = document cleartext_authority in
       Alcotest.(check bool) "the cleartext document is served" true
         (String.starts_with ~prefix:"HTTP/1.1 200" cleartext);
       Alcotest.(check bool) "the cleartext document is dialled over http" true
         (String_util.contains_substring cleartext "\"url\":\"http://127.0.0.1:8935\"");
       let tls = document tls_authority in
       Alcotest.(check bool) "the TLS document is served" true
         (String.starts_with ~prefix:"HTTP/1.1 200" tls);
       Alcotest.(check bool) "the TLS document is dialled over https at the default port" true
         (String_util.contains_substring tls "\"url\":\"https://127.0.0.1:443\""))

let test_mcp_transport_requires_explicit_readiness () =
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup)
    (fun () ->
       Eio_main.run @@ fun _env ->
       Masc_test_rbac_fixture.with_fixture @@ fun rbac ->
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state @@
         Some
           (Mcp_server.For_testing.create_state
              ~base_path:rbac.Masc_test_rbac_fixture.base_path);
       let deps =
         Server_routes_http_common.mcp_transport_http_deps
           ~caller:(Masc_test_deps.operator_caller ()) ()
       in
       Alcotest.(check bool)
         "state publication alone does not admit MCP"
         false
         (deps.is_ready ());
       Alcotest.(check bool)
         "delayed owner readiness blocks public HTTP"
         false
         (Option.is_some (Server_auth.ready_server_state ()));
       Alcotest.(check bool)
         "state has been published before readiness"
         true
         (Result.is_ok (Server_routes_http_pages.get_server_state_result ()));
       Alcotest.(check bool)
         "unready response is not HTTP 200"
         true
         (Server_auth.not_initialized_status = `Service_unavailable);
       let authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       Server_request_authority.with_current authority @@ fun () ->
       let router =
         Server_routes_http_routes_frontend.add_routes
           (Http_server_eio.Router.create ())
       in
       let health = startup_http_response router "/health" in
       Alcotest.(check bool) "/health is live before readiness" true
         (String.starts_with ~prefix:"HTTP/1.1 200" health);
       Alcotest.(check bool) "/health reports Multi_account 4-key public probe before readiness" true
         (String_util.contains_substring health "\"account_mode\":\"Multi_account\""
          && String_util.contains_substring health "\"server\":\"masc\"");
       let readiness = startup_http_response router "/health/ready" in
       Alcotest.(check bool) "/health/ready rejects delayed owner" true
         (String.starts_with ~prefix:"HTTP/1.1 503" readiness
          && String_util.contains_substring readiness "\"ready\":false");
       let dashboard = startup_http_response router "/dashboard" in
       Alcotest.(check bool) "dashboard rejects delayed owner" true
         (String.starts_with ~prefix:"HTTP/1.1 503" dashboard);
       Alcotest.(check bool) "dashboard carries the typed startup refusal" true
         (String_util.contains_substring dashboard "\"code\":\"server_booting\"");
       Alcotest.(check bool) "dashboard gives retry hint" true
         (String_util.contains_substring (String.lowercase_ascii dashboard) "retry-after: 1");
       Server_startup_state.mark_state_ready ()
       |> Result.get_ok;
       Alcotest.(check bool)
         "explicit readiness admits MCP"
         true
         (deps.is_ready ());
       Alcotest.(check bool)
         "public HTTP admits published ready state"
         true
         (Option.is_some (Server_auth.ready_server_state ()));
       let readiness = startup_http_response router "/health/ready" in
       Alcotest.(check bool) "/health/ready admits published owner" true
         (String.starts_with ~prefix:"HTTP/1.1 200" readiness))

(* The health routes through the router, as the HTTP/1.1 listener runs them.
   [/health] answers one of three ways by who asks; the two sibling probes
   say the same to everyone. *)

let health_answer ?meth ?headers router path =
  let response = startup_http_response ?meth ?headers router path in
  let separator = "\r\n\r\n" in
  let head, body =
    let rec find from =
      if from + String.length separator > String.length response
      then Alcotest.failf "no complete response on %s: %S" path response
      else if String.equal (String.sub response from (String.length separator)) separator
      then
        ( String.sub response 0 from
        , String.sub response (from + String.length separator)
            (String.length response - from - String.length separator) )
      else find (from + 1)
    in
    find 0
  in
  match String.split_on_char '\n' head |> List.map String.trim with
  | [] -> Alcotest.failf "no status line on %s" path
  | status_line :: header_lines ->
    let status =
      match String.split_on_char ' ' status_line with
      | _ :: code :: _ ->
        (match int_of_string_opt code with
         | Some code -> code
         | None -> Alcotest.failf "unreadable status line on %s: %S" path status_line)
      | _ -> Alcotest.failf "unreadable status line on %s: %S" path status_line
    in
    let header line =
      match String.index_opt line ':' with
      | None -> None
      | Some colon ->
        Some
          ( String.lowercase_ascii (String.sub line 0 colon)
          , String.trim (String.sub line (colon + 1) (String.length line - colon - 1)) )
    in
    status, List.filter_map header header_lines, body
;;

let health_json path body =
  match Yojson.Safe.from_string body with
  | json -> json
  | exception Yojson.Json_error error ->
    Alcotest.failf "the body of %s is not JSON (%s): %S" path error body
;;

let json_keys = function
  | `Assoc fields -> List.sort String.compare (List.map fst fields)
  | json -> Alcotest.failf "expected a JSON object, got %s" (Yojson.Safe.to_string json)
;;

let public_health_keys =
  [ "account_mode"; "auth_methods"; "server"; "version" ]

let bearer token = [ "Authorization", "Bearer " ^ token ]

let server_timing_header = "server-timing"

type health_routes =
  { health_base_path : string
  ; health_router : Http_server_eio.Router.t
  ; rbac : Masc_test_rbac_fixture.t
  }

(* A published, ready Multi_account workspace with Admin, Worker, and Player
   credentials and the production table of the health routes. *)
let with_health_routes f =
  Masc_test_rbac_fixture.with_fixture_eio @@ fun rbac ->
  let dir = rbac.Masc_test_rbac_fixture.base_path in
  ignore (make_base_path_config_root dir);
  Adopted_workspace.with_adopted (Some dir) @@ fun () ->
  with_health_posture @@ fun () ->
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Server_startup_state.For_testing.restore previous_startup;
      Config_dir_resolver.reset ())
    (fun () ->
       let state = Mcp_server.For_testing.create_state ~base_path:dir in
       ignore (Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
       Server_startup_state.reset ();
       Server_startup_state.mark_blocking ();
       Server_auth.For_testing.restore_server_state (Some state);
       Server_startup_state.mark_state_ready () |> Result.get_ok;
       let authority =
         match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
         | Ok authority -> authority
         | Error `Malformed -> Alcotest.fail "fixture authority must be valid"
       in
       Server_request_authority.with_current authority @@ fun () ->
       f
         { health_base_path = dir
         ; health_router =
             Server_routes_http_routes_frontend.add_routes (Http_server_eio.Router.create ())
         ; rbac
         })
;;

let check_public_health ~name (status, headers, body) =
  let open Yojson.Safe.Util in
  let json = health_json name body in
  Alcotest.(check int) (name ^ ": status") 200 status;
  Alcotest.(check (list string)) (name ^ ": the public keys") public_health_keys
    (json_keys json);
  Alcotest.(check string) (name ^ ": server") "masc" (json |> member "server" |> to_string);
  Alcotest.(check string) (name ^ ": version") Build_version.current
    (json |> member "version" |> to_string);
  Alcotest.(check string) (name ^ ": account_mode") "Multi_account"
    (json |> member "account_mode" |> to_string);
  (match json |> member "auth_methods" with
   | `Assoc _ -> ()
   | other -> Alcotest.failf "%s: auth_methods is %s" name (Yojson.Safe.to_string other));
  Alcotest.(check bool) (name ^ ": no timing header") false
    (List.mem_assoc server_timing_header headers)
;;

let test_health_says_only_the_public_probe_without_a_credential () =
  with_health_routes @@ fun routes ->
  check_public_health ~name:Server_health_paths.health
    (health_answer routes.health_router Server_health_paths.health);
  let full_status, (_ : (string * string) list), (_ : string) =
    health_answer routes.health_router Server_health_paths.full
  in
  Alcotest.(check int) "/health?full=1 without credential requires Admin (401)" 401 full_status
;;

let test_health_answers_a_reader_in_full () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  let readers =
    [ "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac, true
    ; "a worker browser session", Masc_test_rbac_fixture.worker_headers routes.rbac, false
    ; "a worker PAT", Masc_test_rbac_fixture.pat_headers routes.rbac.worker_pat, false
    ; "an admin PAT", Masc_test_rbac_fixture.pat_headers routes.rbac.admin_pat, false
    ]
  in
  List.iter
    (fun (who, headers, is_admin_session) ->
       let status, response_headers, body =
         health_answer ~headers routes.health_router Server_health_paths.health
       in
       let json = health_json who body in
       Alcotest.(check int) (who ^ ": status") 200 status;
       Alcotest.(check string) (who ^ ": names the served workspace")
         (Unix.realpath routes.health_base_path)
         (Unix.realpath (json |> member "paths" |> member "effective_base_path" |> to_string));
       Alcotest.(check bool) (who ^ ": startup section") true
         (json |> member "startup" |> member "state_ready" |> to_bool);
       Alcotest.(check string) (who ^ ": status field") "ok"
         (json |> member "status" |> to_string);
       Alcotest.(check bool) (who ^ ": timing header") true
         (List.mem_assoc server_timing_header response_headers);
       Alcotest.(check (option string)) (who ^ ": the command line reads its version")
         (Some Build_version.current)
         (Server_upgrade_preparation.compact_health_version body);
       let full_status, (_ : (string * string) list), full_body =
         health_answer ~headers routes.health_router Server_health_paths.full
       in
       if is_admin_session
       then (
         let full = health_json who full_body in
         Alcotest.(check int) (who ^ ": full status") 200 full_status;
         Alcotest.(check string) (who ^ ": full detail") "full"
           (full |> member "health_detail" |> to_string);
         Alcotest.(check bool) (who ^ ": the full body carries the rollup") true
           (List.mem "overall_status" (json_keys full)))
       else
         Alcotest.(check int) (who ^ ": /health?full=1 requires Admin session (403)") 403 full_status)
    readers
;;

let test_health_refuses_a_credential_it_cannot_accept () =
  with_health_routes @@ fun routes ->
  let refused ~who ~expected headers =
    let status, (_ : (string * string) list), body =
      health_answer ~headers routes.health_router Server_health_paths.health
    in
    Alcotest.(check int) (who ^ ": status") expected status;
    (match health_json who body with
     | `Assoc fields ->
       List.iter
         (fun key ->
            Alcotest.(check bool) (who ^ ": no " ^ key) false (List.mem_assoc key fields))
         ("paths" :: "build" :: "startup" :: public_health_keys)
     | json -> Alcotest.failf "%s: the refusal is %s" who (Yojson.Safe.to_string json));
    Alcotest.(check bool) (who ^ ": does not name the workspace") false
      (String_util.contains_substring body routes.health_base_path)
  in
  refused ~who:"a header that is not a bearer" ~expected:401 [ "Authorization", "Basic x" ];
  refused ~who:"an unknown bearer" ~expected:401 (bearer "no-such-token");
  refused ~who:"a player session that may not read state" ~expected:403
    (Masc_test_rbac_fixture.player_session_headers routes.rbac);
  refused ~who:"a player credential that may not read state" ~expected:403
    (Masc_test_rbac_fixture.player_credential_headers routes.rbac.player_credential)
;;

let test_the_sibling_probes_say_the_same_to_everyone () =
  with_health_routes @@ fun routes ->
  List.iter
    (fun (who, headers) ->
       let live_status, (_ : (string * string) list), live_body =
         health_answer ~headers routes.health_router Server_health_paths.liveness
       in
       Alcotest.(check int) (who ^ ": liveness status") 200 live_status;
       Alcotest.(check (list string)) (who ^ ": liveness keys") [ "live" ]
         (json_keys (health_json who live_body));
       let ready_status, (_ : (string * string) list), ready_body =
         health_answer ~headers routes.health_router Server_health_paths.readiness
       in
       Alcotest.(check int) (who ^ ": readiness status") 200 ready_status;
       Alcotest.(check (list string)) (who ^ ": readiness keys") [ "phase"; "ready" ]
         (json_keys (health_json who ready_body)))
    [ "no credential", []
    ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
    ; "an unknown bearer", bearer "no-such-token"
    ]
;;

(* HEAD runs the GET route of each of the three paths (#51921) and is
   answered with the status of GET and no content, so it carries neither the
   public probe nor the reader's body, nor the body of a refusal. *)
let test_head_on_a_health_route_carries_no_body () =
  with_health_routes @@ fun routes ->
  List.iter
    (fun path ->
       List.iter
         (fun (who, headers) ->
            let name = Printf.sprintf "%s, HEAD %s" who path in
            let get_status, (_ : (string * string) list), (_ : string) =
              health_answer ~headers routes.health_router path
            in
            let status, (_ : (string * string) list), body =
              health_answer ~meth:"HEAD" ~headers routes.health_router path
            in
            Alcotest.(check int) (name ^ ": the status of GET") get_status status;
            Alcotest.(check string) (name ^ ": no body") "" body)
         [ "no credential", []
         ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
         ; "an unknown bearer", bearer "no-such-token"
         ])
    [ Server_health_paths.health; Server_health_paths.liveness; Server_health_paths.readiness ]
;;

let test_health_before_the_workspace_is_published_is_the_public_probe () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  Server_auth.For_testing.restore_server_state None;
  List.iter
    (fun (who, headers) ->
       check_public_health ~name:who
         (health_answer ~headers routes.health_router Server_health_paths.health);
       let status, (_ : (string * string) list), body =
         health_answer ~headers routes.health_router Server_health_paths.readiness
       in
       let json = health_json who body in
       Alcotest.(check int) (who ^ ": readiness status") 503 status;
       Alcotest.(check (list string)) (who ^ ": readiness keys")
         [ "phase"; "ready"; "step" ] (json_keys json);
       Alcotest.(check string) (who ^ ": the boot step is one fixed word")
         "initializing" (json |> member "step" |> to_string);
       Alcotest.(check bool) (who ^ ": not ready") false (json |> member "ready" |> to_bool))
    [ "no credential", []
    ; "an admin browser session", Masc_test_rbac_fixture.admin_headers routes.rbac
    ]
;;

let test_public_ready_follows_the_readiness_probe () =
  let open Yojson.Safe.Util in
  with_health_routes @@ fun routes ->
  let state = Server_auth.For_testing.snapshot_server_state () in
  Server_startup_state.reset ();
  Server_startup_state.mark_blocking ();
  Server_auth.For_testing.restore_server_state state;
  let readiness_probe () =
    let status, (_ : (string * string) list), body =
      health_answer routes.health_router Server_health_paths.readiness
    in
    status, health_json "readiness" body
  in
  check_public_health ~name:"published, before readiness"
    (health_answer routes.health_router Server_health_paths.health);
  let before_status, before_json = readiness_probe () in
  Alcotest.(check int) "readiness refuses before the startup flag" 503 before_status;
  Alcotest.(check bool) "readiness reports ready=false before startup flag" false
    (before_json |> member "ready" |> to_bool);
  Alcotest.(check string) "readiness reports blocking phase before startup flag" "blocking"
    (before_json |> member "phase" |> to_string);
  Server_startup_state.mark_state_ready () |> Result.get_ok;
  check_public_health ~name:"published and ready"
    (health_answer routes.health_router Server_health_paths.health);
  let after_status, after_json = readiness_probe () in
  Alcotest.(check int) "readiness admits after the startup flag" 200 after_status;
  Alcotest.(check bool) "readiness reports ready=true after startup flag" true
    (after_json |> member "ready" |> to_bool);
  Alcotest.(check string) "readiness reports ready phase after startup flag" "ready"
    (after_json |> member "phase" |> to_string)
;;

let suites =
  [ ( "probes"
    , [ Alcotest.test_case "health json surfaces log ring summary" `Quick
            test_health_json_surfaces_log_ring_summary
      ; Alcotest.test_case "default health response is light probe" `Quick
            test_health_response_default_is_light_probe
      ; Alcotest.test_case "listener label names the request protocol" `Quick
            test_health_listener_label_names_the_request_protocol
      ; Alcotest.test_case "request timings retain probe shape" `Quick
            test_health_request_timing_keeps_probe_shape
      ; Alcotest.test_case "full health is measured when it is asked" `Quick
            test_full_health_is_measured_when_it_is_asked
      ; Alcotest.test_case "health response survives deleted cwd" `Quick
            test_health_response_survives_deleted_cwd
      ; Alcotest.test_case "readiness false before init" `Quick
            test_startup_state_readiness_before_init
      ; Alcotest.test_case "readiness true after init" `Quick
            test_startup_state_readiness_after_init
      ; Alcotest.test_case "MCP requires explicit readiness" `Quick
            test_mcp_transport_requires_explicit_readiness
      ; Alcotest.test_case "OpenAPI servers url follows the admitted authority" `Quick
            test_openapi_servers_url_follows_the_admitted_authority
      ; Alcotest.test_case
            "health says only the public probe without a credential"
            `Quick
            test_health_says_only_the_public_probe_without_a_credential
      ; Alcotest.test_case "health answers a reader in full" `Quick
            test_health_answers_a_reader_in_full
      ; Alcotest.test_case "health refuses a credential it cannot accept" `Quick
            test_health_refuses_a_credential_it_cannot_accept
      ; Alcotest.test_case "the sibling probes say the same to everyone" `Quick
            test_the_sibling_probes_say_the_same_to_everyone
      ; Alcotest.test_case "HEAD on a health route carries no body" `Quick
            test_head_on_a_health_route_carries_no_body
      ; Alcotest.test_case
            "health before the workspace is published is the public probe" `Quick
            test_health_before_the_workspace_is_published_is_the_public_probe
      ; Alcotest.test_case "public ready follows the readiness probe" `Quick
            test_public_ready_follows_the_readiness_probe
      ] )
  ]
