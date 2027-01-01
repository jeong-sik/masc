(** Test suite for Mcp_server_eio module

    Tests the Eio-native MCP server implementation.
    Uses Eio_main.run for async test context.
*)

module Mcp_eio = Masc.Mcp_server_eio
module Mcp = Masc.Mcp_server
module Mcp_server = Masc.Mcp_server
module Client_registry_eio = Masc.Client_registry_eio
module Tool_result = Tool_result
module Keeper_types = Keeper_types
module Keeper_registry = Masc.Keeper_registry
module Keeper_lifecycle_reservation = Masc.Keeper_lifecycle_reservation
module Masc_log = Log

let () =
  Mirage_crypto_rng_unix.use_default ();
  let (_operator_force_link : unit) = Operator_tool.force_link in
  Atomic.set
    Workspace_hooks.get_verifier_exact_lane_slots_fn
    (fun () -> Ok (List.map (fun id -> id, Types_core.Catalog_slot) [ "test.local" ]))

let () =
  (* These process-global registries are installed by module initializers in the
     production server path.  Force them in this standalone test executable so
     profile-specific fixtures do not depend on link/load order. *)
  ignore (Operator_tool.remote_tool_names : string list)

(* ===== Test Helpers ===== *)

let temp_dir () =
  let dir = Filename.temp_file "test_mcp_eio_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

(* [Board_dispatch] auto-inits the process-wide Board backend against the
   workspace of the first call that reaches it, and [Board_dispatch.init_jsonl]
   refuses a different workspace while one is bound. A test case that reaches
   the board binds the global to its temporary directory and then removes the
   directory, so the next board call fails with "Board BasePath is missing"
   (run 41827897543, eio #54: tools/call logs structured MCP details). Every
   test that can reach the board starts with no Board bound and leaves none
   behind, as test_server_runtime_bootstrap does with with_server_state_dir. *)
let reset_board_test_globals () =
  Masc.Board.reset_global_for_test ();
  Masc.Board_dispatch.reset_for_test ()

(* [transport.list_page_size] reaches the reader through the boot store,
   where the runtime.toml load leaves it; the process environment does not. *)
let with_list_page_size size f =
  Masc_test_deps.with_file_owned_values
    [ Env_config_runtime.Tools.list_page_size_env, string_of_int size ]
    f

let write_text_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let test_agent_identity ~uuid ~session_key : Masc.Client_identity.t =
  {
    uuid;
    session_key;
    agent_name = "";
    agent_name_origin = `System_fallback;
    channel = None;
    user_id = None;
    capabilities = [];
    registered_at = 0.;
    last_seen = 0.;
    metadata = [];
  }

let make_keeper_meta name =
  let json =
    `Assoc
      [
         ("name", `String name);
         ("trace_id", `String ("trace-test-" ^ name));
       ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("make_keeper_meta failed: " ^ err)

let tools_list_response ~clock ~sw ?profile ?cursor state =
  let params =
    match cursor with
    | Some cursor -> `Assoc [ ("cursor", `String cursor) ]
    | None -> `Assoc []
  in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2);
          ("method", `String "tools/list");
          ("params", params);
        ])
  in
  match profile with
  | Some profile -> Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~profile state (Mcp_request_body.parse request)
  | None -> Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request)

let tools_from_response response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> (
          match List.assoc_opt "tools" result_fields with
          | Some (`List tools) -> tools
          | _ -> Alcotest.fail "tools not a list")
      | _ -> Alcotest.fail "result not an object")
  | _ -> Alcotest.fail "response not an object"

let result_fields_exn response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> result_fields
      | _ -> Alcotest.fail "result not an object")
  | _ -> Alcotest.fail "response not an object"

let next_cursor_of_response response =
  match List.assoc_opt "nextCursor" (result_fields_exn response) with
  | Some (`String cursor) -> Some cursor
  | Some _ -> Alcotest.fail "nextCursor not a string"
  | None -> None

(* Paging facts live under this server's own [_meta] key rather than as bare
   [_meta] members, where a later spec key could take one of the names. *)
let tools_list_meta_exn response =
  match List.assoc_opt "_meta" (result_fields_exn response) with
  | Some (`Assoc fields) -> (
    match List.assoc_opt Masc.Mcp_server.list_page_meta_key fields with
    | Some (`Assoc page) -> page
    | _ -> Alcotest.fail "list page meta missing")
  | _ -> Alcotest.fail "_meta not an object"

let int_field_exn label fields name =
  match List.assoc_opt name fields with
  | Some (`Int value) -> value
  | _ -> Alcotest.failf "%s missing int field %s" label name

let latest_log_seq () =
  match Masc_log.Ring.recent ~limit:1 () with
  | (entry : Masc_log.Ring.entry) :: _ -> entry.seq
  | [] -> -1

let json_string_field_exn label json field =
  match Yojson.Safe.Util.(json |> member field |> to_string_option) with
  | Some value -> value
  | None ->
      Alcotest.failf "%s missing string field %s: %s" label field
        (Yojson.Safe.to_string json)

let log_detail_string (entry : Masc_log.Ring.entry) field =
  match Yojson.Safe.Util.member field entry.details with
  | `String value | `Intlit value -> Some value
  | `Int value -> Some (string_of_int value)
  | `Null -> None
  | _ -> None

let find_mcp_tool_log_exn ~phase ~tool_name ~request_id entries =
  match
    List.find_opt
      (fun entry ->
        Option.equal String.equal (log_detail_string entry "phase") (Some phase)
        && Option.equal String.equal
             (log_detail_string entry "tool_name")
             (Some tool_name)
        && Option.equal String.equal
             (log_detail_string entry "request_id")
             (Some request_id))
      entries
  with
  | Some entry -> entry
  | None ->
      Alcotest.failf "MCP tool log missing phase=%s tool=%s request_id=%s"
        phase tool_name request_id

let rec collect_tools ~clock ~sw ?profile ?cursor state acc =
  let response = tools_list_response ~clock ~sw ?profile ?cursor state in
  let tools = tools_from_response response in
  match next_cursor_of_response response with
  | Some next -> collect_tools ~clock ~sw ?profile ~cursor:next state (acc @ tools)
  | None -> acc @ tools

let tools_list_all ~clock ~sw ?profile state =
  collect_tools ~clock ~sw ?profile state []

let resources_list_response ~clock ~sw ?cursor state =
  let params =
    match cursor with
    | Some cursor -> `Assoc [ ("cursor", `String cursor) ]
    | None -> `Assoc []
  in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 23);
          ("method", `String "resources/list");
          ("params", params);
        ])
  in
  Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request)

let resources_from_response response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> (
          match List.assoc_opt "resources" result_fields with
          | Some (`List resources) -> resources
          | _ -> Alcotest.fail "resources not a list")
      | _ -> Alcotest.fail "result not an object")
  | _ -> Alcotest.fail "response not an object"

let rec resources_list_all ~clock ~sw ?cursor state acc =
  let response = resources_list_response ~clock ~sw ?cursor state in
  let resources = resources_from_response response in
  match next_cursor_of_response response with
  | Some next -> resources_list_all ~clock ~sw ~cursor:next state (acc @ resources)
  | None -> acc @ resources
let find_tool_exn tools name =
  match
    List.find_map
      (function
        | `Assoc fields as tool -> (
            match List.assoc_opt "name" fields with
            | Some (`String n) when String.equal n name -> Some tool
            | _ -> None)
        | _ -> None)
      tools
  with
  | Some tool -> tool
  | None -> Alcotest.failf "tool missing: %s" name

let tool_string_field tool field =
  match tool with
  | `Assoc fields -> (
      match List.assoc_opt field fields with
      | Some (`String value) -> value
      | _ -> Alcotest.failf "tool field missing: %s" field)
  | _ -> Alcotest.fail "tool is not an object"

(* The envelope moved under the server's own [_meta] key: [CallToolResult]
   defines no member to hang it off. *)
let result_envelope_exn response =
  match List.assoc_opt "_meta" (result_fields_exn response) with
  | Some (`Assoc meta) -> (
    match List.assoc_opt Masc.Mcp_server.tool_call_meta_key meta with
    | Some (`Assoc call) -> (
      match List.assoc_opt "envelope" call with
      | Some (`Assoc fields) -> fields
      | _ -> Alcotest.fail "call envelope missing")
    | _ -> Alcotest.fail "tool call meta missing")
  | _ -> Alcotest.fail "result _meta missing"

let structured_content_exn response =
  match List.assoc_opt "structuredContent" (result_fields_exn response) with
  | Some json -> json
  | None -> Alcotest.fail "structuredContent missing"

let workflow_next_step_names response =
  match List.assoc_opt "workflow_guidance" (result_envelope_exn response) with
  | Some (`Assoc fields) -> (
      match List.assoc_opt "next_steps" fields with
      | Some (`List steps) ->
          steps
          |> List.filter_map (function
               | `Assoc step_fields -> List.assoc_opt "tool" step_fields
               | _ -> None)
          |> List.filter_map (function `String value -> Some value | _ -> None)
      | _ -> [])
  | Some `Null | None -> []
  | _ -> Alcotest.fail "workflow_guidance malformed"

let error_code_exn response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "error" fields with
      | Some (`Assoc error_fields) -> (
          match List.assoc_opt "code" error_fields with
          | Some (`Int value) -> value
          | _ -> Alcotest.fail "error code missing")
      | _ -> Alcotest.fail "error object missing")
  | _ -> Alcotest.fail "response not an object"

let error_message_exn response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "error" fields with
      | Some (`Assoc error_fields) -> (
          match List.assoc_opt "message" error_fields with
          | Some (`String value) -> value
          | _ -> Alcotest.fail "error message missing")
      | _ -> Alcotest.fail "error object missing")
  | _ -> Alcotest.fail "response not an object"

let resource_content_exn response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> (
          match List.assoc_opt "contents" result_fields with
          | Some (`List (`Assoc content_fields :: _)) -> content_fields
          | _ -> Alcotest.fail "resource contents missing")
      | _ -> Alcotest.fail "result not an object")
  | _ -> Alcotest.fail "response not an object"

let resource_text_exn response =
  match List.assoc_opt "text" (resource_content_exn response) with
  | Some (`String value) -> value
  | _ -> Alcotest.fail "resource text missing"

let resource_mime_type_exn response =
  match List.assoc_opt "mimeType" (resource_content_exn response) with
  | Some (`String value) -> value
  | _ -> Alcotest.fail "resource mime type missing"

(* ===== Unit Tests for Type Re-exports ===== *)

let test_create_state () =
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  Alcotest.(check string) "base_path preserved"
    base_path (Mcp_server.workspace_config state).base_path;
  cleanup_dir base_path

let test_type_compatibility () =
  (* Verify Mcp_server_eio.server_state is same type as Mcp_server.server_state *)
  let base_path = temp_dir () in
  let state : Mcp_eio.server_state = Mcp_eio.For_testing.create_state ~base_path () in
  let state2 : Mcp.server_state = state in  (* Type unification at compile time *)
  (* Verify the unified type preserves field access *)
  Alcotest.(check string) "base_path via unified type" base_path (Mcp_server.workspace_config state2).base_path;
  cleanup_dir base_path

let test_eio_context_delegation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Mcp_eio.set_net net;
  Mcp_eio.set_clock clock;
  let delegated_net = Eio_context.get_net_opt () in
  (* Compare the underlying clock resource, not the Result wrappers.
     Each call to get_clock allocates a fresh [Ok _] box, so
     [Ok a] == [Ok b] is always false even when [a == b]. See #9709. *)
  let direct_clock = Eio_context.get_clock () in
  let alias_clock = Mcp_eio.get_clock () in
  let clock_delegated =
    match direct_clock, alias_clock with
    | Ok a, Ok b -> a == b
    | _, _ -> false
  in
  Alcotest.(check bool) "net delegated to shared Eio_context" true
    (Option.is_some delegated_net);
  Alcotest.(check bool) "clock delegated to shared Eio_context" true
    clock_delegated

let option_ref_equal left right =
  match left, right with
  | None, None -> true
  | Some l, Some r -> l == r
  | None, Some _ | Some _, None -> false

let test_eio_context_with_test_env_restores () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let mono_clock = Eio.Stdenv.mono_clock env in
  let before_net = Eio_context.get_net_opt () in
  let before_clock = Eio_context.get_clock_opt () in
  let before_mono_clock = Eio_context.get_mono_clock_opt () in
  let before_switch = Eio_context.get_switch_opt () in
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net ~clock ~mono_clock ~sw (fun () ->
    Alcotest.(check bool) "scoped net set" true
      (Option.is_some (Eio_context.get_net_opt ()));
    Alcotest.(check bool) "scoped clock set" true
      (Option.is_some (Eio_context.get_clock_opt ()));
    Alcotest.(check bool) "scoped mono_clock set" true
      (Option.is_some (Eio_context.get_mono_clock_opt ()));
    Alcotest.(check bool) "scoped switch set" true
      (Option.is_some (Eio_context.get_switch_opt ())));
  Alcotest.(check bool) "net restored" true
    (option_ref_equal before_net (Eio_context.get_net_opt ()));
  Alcotest.(check bool) "clock restored" true
    (option_ref_equal before_clock (Eio_context.get_clock_opt ()));
  Alcotest.(check bool) "mono_clock restored" true
    (option_ref_equal before_mono_clock (Eio_context.get_mono_clock_opt ()));
  Alcotest.(check bool) "switch restored" true
    (option_ref_equal before_switch (Eio_context.get_switch_opt ()))

(* ===== Unit Tests for Protocol Helpers ===== *)

let test_is_jsonrpc_v2 () =
  let valid = `Assoc [("jsonrpc", `String "2.0"); ("method", `String "test")] in
  let invalid = `Assoc [("jsonrpc", `String "1.0")] in
  let no_version = `Assoc [("method", `String "test")] in
  Alcotest.(check bool) "valid 2.0" true (Mcp_transport_protocol.is_jsonrpc_v2 valid);
  Alcotest.(check bool) "invalid 1.0" false (Mcp_transport_protocol.is_jsonrpc_v2 invalid);
  Alcotest.(check bool) "no version" false (Mcp_transport_protocol.is_jsonrpc_v2 no_version)

let test_jsonrpc_request_parsing () =
  let json = `Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 1);
    ("method", `String "initialize");
    ("params", `Assoc []);
  ] in
  match Mcp_transport_protocol.jsonrpc_request_of_yojson json with
  | Ok req ->
      Alcotest.(check string) "method" "initialize" req.method_;
      Alcotest.(check bool) "has id" true (req.id <> None)
  | Error msg ->
      Alcotest.fail ("Parse failed: " ^ msg)

let test_is_notification () =
  let with_id = `Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 1);
    ("method", `String "test");
  ] in
  let without_id = `Assoc [
    ("jsonrpc", `String "2.0");
    ("method", `String "notifications/initialized");
  ] in
  (match Mcp_transport_protocol.jsonrpc_request_of_yojson with_id with
   | Ok req -> Alcotest.(check bool) "with id" false (Mcp_transport_protocol.is_notification req)
   | Error _ -> Alcotest.fail "parse error");
  (match Mcp_transport_protocol.jsonrpc_request_of_yojson without_id with
   | Ok req -> Alcotest.(check bool) "without id" true (Mcp_transport_protocol.is_notification req)
   | Error _ -> Alcotest.fail "parse error")

let test_protocol_version () =
  let params = Some (`Assoc [("protocolVersion", `String "2025-06-18")]) in
  let version = Mcp_transport_protocol.protocol_version_from_params params in
  Alcotest.(check string) "version extracted" "2025-06-18" version

(* ===== Unit Tests for Response Builders ===== *)

let test_make_response () =
  let response = Mcp_transport_protocol.make_response ~id:(`Int 42) (`String "result") in
  match response with
  | `Assoc fields ->
      let id = List.assoc "id" fields in
      let result = List.assoc "result" fields in
      Alcotest.(check bool) "has jsonrpc" true (List.mem_assoc "jsonrpc" fields);
      Alcotest.(check bool) "id is 42" true (id = `Int 42);
      Alcotest.(check bool) "result is string" true (result = `String "result")
  | _ -> Alcotest.fail "not an object"

let test_make_error () =
  let response = Mcp_transport_protocol.make_error ~id:(`Int 1) (-32600) "Invalid Request" in
  match response with
  | `Assoc fields ->
      let error = List.assoc "error" fields in
      (match error with
       | `Assoc error_fields ->
           let code = List.assoc "code" error_fields in
           Alcotest.(check bool) "error code" true (code = `Int (-32600))
       | _ -> Alcotest.fail "error not an object")
  | _ -> Alcotest.fail "not an object"

(* ===== Eio Integration Tests ===== *)

let test_handle_request_initialize () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in

  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 1);
    ("method", `String "initialize");
    ("params", `Assoc [
      ("protocolVersion", `String "2025-06-18");
      ("capabilities", `Assoc []);
      ("clientInfo", `Assoc [
        ("name", `String "test");
        ("version", `String "1.0");
      ]);
    ]);
  ]) in

  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in

  (match response with
   | `Assoc fields ->
       Alcotest.(check bool) "has result" true (List.mem_assoc "result" fields);
       (match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) ->
            Alcotest.(check (option string)) "echoes requested protocol version"
              (Some "2025-06-18")
              (match List.assoc_opt "protocolVersion" result_fields with
               | Some (`String version) -> Some version
               | _ -> None);
            Alcotest.(check bool) "has serverInfo" true
              (List.mem_assoc "serverInfo" result_fields);
            Alcotest.(check bool) "has capabilities" true
              (List.mem_assoc "capabilities" result_fields)
        | _ -> Alcotest.fail "result not an object")
   | _ -> Alcotest.fail "response not an object");

  cleanup_dir base_path

let test_handle_request_initialize_counteroffers_legacy_version () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in

  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 101);
    ("method", `String "initialize");
    ("params", `Assoc [
      ("protocolVersion", `String "2099-01-01");
      ("capabilities", `Assoc []);
      ("clientInfo", `Assoc [
        ("name", `String "test");
        ("version", `String "1.0");
      ]);
    ]);
  ]) in

  let expect_legacy response =
    Alcotest.(check (option string)) "counter-offers latest legacy version"
      (Some "2025-11-25")
      (match List.assoc_opt "protocolVersion" (result_fields_exn response) with
       | Some (`String version) -> Some version
       | Some _ | None -> None)
  in
  expect_legacy (Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request));
  let modern_request =
    Yojson.Safe.from_string request
    |> (function
        | `Assoc fields ->
          `Assoc (List.map (function
            | "params", `Assoc params ->
              "params", `Assoc (List.map (function
                | "protocolVersion", _ -> "protocolVersion", `String "2026-07-28"
                | field -> field) params)
            | field -> field) fields)
        | json -> json)
    |> Yojson.Safe.to_string
  in
  expect_legacy (Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse modern_request));

  cleanup_dir base_path

let test_handle_request_server_discover_2026 () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `String "discover-1");
          ("method", `String "server/discover");
          ( "params",
            `Assoc
              [
                ( "_meta",
                  `Assoc
                    [
                      ( Mcp_transport_protocol.protocol_version_meta_key,
                        `String "2026-07-28" );
                      ( "io.modelcontextprotocol/clientInfo",
                        `Assoc
                          [ ("name", `String "test"); ("version", `String "0.1") ]
                      );
                      ("io.modelcontextprotocol/clientCapabilities", `Assoc []);
                    ] );
              ] );
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let result = result_fields_exn response in
  Alcotest.(check (option string)) "complete result"
    (Some "complete")
    (match List.assoc_opt "resultType" result with
     | Some (`String value) -> Some value
     | _ -> None);
  (match List.assoc_opt "supportedVersions" result with
   | Some (`List versions) ->
       let versions =
         List.filter_map
           (function
             | `String value -> Some value
             | _ -> None)
           versions
       in
       Alcotest.(check bool) "advertises 2026-07-28" true
         (List.mem "2026-07-28" versions);
       Alcotest.(check bool) "keeps 2025-11-25 compatibility" true
         (List.mem "2025-11-25" versions)
   | _ -> Alcotest.fail "supportedVersions not a list");
  Alcotest.(check bool) "has serverInfo" true
    (List.mem_assoc "serverInfo" result);
  Alcotest.(check bool) "announces the task extension" true
    (match List.assoc_opt "capabilities" result with
     | Some capabilities ->
       Yojson.Safe.Util.member "extensions" capabilities
       = `Assoc [ "io.modelcontextprotocol/tasks", `Assoc [] ]
     | None -> false);
  cleanup_dir base_path

let stdio_modern_params ?(version = "2026-07-28") () =
  `Assoc [ "_meta", `Assoc
    [ Mcp_transport_protocol.protocol_version_meta_key, `String version
    ; Mcp_transport_protocol.client_capabilities_meta_key, `Assoc [] ] ]

let stdio_listen_params () =
  match stdio_modern_params () with
  | `Assoc fields -> `Assoc (("notifications", `Assoc []) :: fields)
  | other -> other

let stdio_request ?id ?params method_ =
  `Assoc
    ([ "jsonrpc", `String "2.0"; "method", `String method_ ]
     @ (match id with Some value -> [ "id", value ] | None -> [])
     @ (match params with Some value -> [ "params", value ] | None -> []))

let run_stdio_messages ?(on_handled = fun _ _ _ -> ()) ~clock ~sw state messages =
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  let input, input_writer = Eio_unix.pipe sw in
  let output, output_writer = Eio_unix.pipe sw in
  let env = object
    method clock = clock
    method stdin = input
    method stdout = output_writer
  end in
  let handle_request ~clock ~sw ~task_sw ~mcp_session_id state request =
    let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state request in
    on_handled mcp_session_id request response;
    response
  in
  let finished, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Fun.protect
      ~finally:(fun () -> Eio.Flow.close output_writer; Eio.Promise.resolve finish ())
      (fun () -> Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env state));
  let reader = Eio.Buf_read.of_flow output ~max_size:(1024 * 1024) in
  let input_open = ref true in
  let close_input () =
    if !input_open then (input_open := false; Eio.Flow.close input_writer) in
  let expects_response = function
    | `Assoc fields ->
      List.assoc_opt "jsonrpc" fields <> Some (`String "2.0")
      || List.mem_assoc "id" fields
    | _ -> true in
  Fun.protect
    ~finally:(fun () -> close_input (); if not was_ready then Eio_guard.disable ())
    (fun () ->
      let responses = List.filter_map (fun message ->
        Eio.Flow.copy_string (Yojson.Safe.to_string message ^ "\n") input_writer;
        if expects_response message then
          Some (Eio.Time.with_timeout_exn clock 5. (fun () ->
            Yojson.Safe.from_string (Eio.Buf_read.line reader)))
        else None) messages in
      close_input ();
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished);
      (match Eio.Buf_read.line reader with
       | exception End_of_file -> ()
       | _ -> Alcotest.fail "unexpected trailing stdio response");
      responses)

let test_stdio_admission_and_subscription_cancellation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let modern = stdio_modern_params () in
    let listen = stdio_listen_params () in
    let cancelled = `Assoc [ "requestId", `Int 3 ] in
    let malformed_cancel = `Assoc
      [ "jsonrpc", `String "1.0"; "method", `String "notifications/cancelled"
      ; "params", cancelled ] in
    let initialize = `Assoc
      [ "protocolVersion", `String "2026-07-28"; "capabilities", `Assoc []
      ; "clientInfo", `Assoc [ "name", `String "test"; "version", `String "1" ] ] in
    let responses = run_stdio_messages ~clock ~sw state
      [ stdio_request ~id:(`Int 1) "server/discover"
      ; stdio_request ~id:(`Int 2) ~params:(stdio_modern_params ~version:"2099-01-01" ()) "server/discover"
      ; stdio_request ~params:listen "subscriptions/listen"
      ; stdio_request ~id:`Null ~params:listen "subscriptions/listen"
      ; stdio_request ~id:(`Bool true) ~params:listen "subscriptions/listen"
      ; stdio_request ~id:(`Int 3) ~params:listen "subscriptions/listen"
      ; malformed_cancel
      ; stdio_request ~params:(`Assoc [ "requestId", `Int 3; "reason", `Int 42 ]) "notifications/cancelled"
      ; stdio_request ~params:(`Assoc [ "requestId", `Int 3; "requestId", `Int 3 ]) "notifications/cancelled"
      ; stdio_request ~id:(`Int 3) ~params:modern "server/discover"
      ; stdio_request ~params:cancelled "notifications/cancelled"
      ; stdio_request ~id:(`Int 3) ~params:modern "server/discover"
      ; stdio_request ~id:(`Int 4) ~params:initialize "initialize"
      ; stdio_request "notifications/initialized"
      ; stdio_request ~id:(`Int 5) "unknown/method"
      ; stdio_request ~id:(`Int 6) ~params:modern "resources/subscribe"
      ] in
    let nth = List.nth responses in
    Alcotest.(check int) "only requests and acknowledgement produce messages" 11
      (List.length responses);
    Alcotest.(check int) "missing modern metadata" (-32602) (error_code_exn (nth 0));
    Alcotest.(check int) "unsupported modern version" (-32022) (error_code_exn (nth 1));
    Alcotest.(check bool) "unsupported version echoes request ID" true
      (Yojson.Safe.Util.member "id" (nth 1) = `Int 2);
    Alcotest.(check int) "null request ID is not a notification" (-32600) (error_code_exn (nth 2));
    Alcotest.(check int) "invalid request ID" (-32600) (error_code_exn (nth 3));
    Alcotest.(check bool) "subscription acknowledged" true
      (Yojson.Safe.Util.member "method" (nth 4) = `String "notifications/subscriptions/acknowledged");
    Alcotest.(check int) "malformed cancellation rejected" (-32600) (error_code_exn (nth 5));
    Alcotest.(check int) "active subscription ID is not reused" (-32600) (error_code_exn (nth 6));
    Alcotest.(check bool) "duplicate error cannot end active subscription" true
      (Yojson.Safe.Util.member "id" (nth 6) = `Null);
    Alcotest.(check bool) "cancel frees ID without sending a response" true
      (Yojson.Safe.Util.member "id" (nth 7) = `Int 3
       && Yojson.Safe.Util.member "result" (nth 7) <> `Null);
    Alcotest.(check bool) "initialize counter-offers legacy" true
      (Yojson.Safe.Util.(member "protocolVersion" (member "result" (nth 8))) = `String "2025-11-25");
    Alcotest.(check int) "legacy request reaches dispatcher" (-32601) (error_code_exn (nth 9));
    Alcotest.(check int) "removed 2026 method rejected" (-32601) (error_code_exn (nth 10));
    Alcotest.(check int) "no subscription remains after EOF" 0 (Mcp_subscriptions.count ()))

(* A stdio server whose tools/call parks until [release] resolves; every other
   request takes the real handler. [run_stdio_messages] sends one message and
   reads its answer before the next, so it cannot show a ping answered while a
   call is in flight. [with_concurrent_stdio] writes without waiting. *)
let parked_tool_call ~release ~on_enter ~on_cancel ~clock ~sw ~task_sw ~mcp_session_id state request =
  match Mcp_request_body.field "method" request with
  | Some (`String "tools/call") ->
    on_enter ();
    (try Eio.Promise.await release
     with Eio.Cancel.Cancelled _ as exn -> on_cancel (); raise exn);
    `Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", Option.value (Mcp_request_body.field "id" request) ~default:`Null
      ; "result", `Assoc [] ]
  | _ -> Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state request

(* A legacy session, so a legacy [ping] (no [_meta]) is admitted and answers
   with a result. *)
let stdio_legacy_initialize_params =
  `Assoc
    [ "protocolVersion", `String "2025-11-25"
    ; "capabilities", `Assoc []
    ; "clientInfo", `Assoc [ "name", `String "test"; "version", `String "1" ] ]

let with_concurrent_stdio ~clock ~sw ~handle_request state f =
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  let input, input_writer = Eio_unix.pipe sw in
  let output, output_writer = Eio_unix.pipe sw in
  let env = object
    method clock = clock
    method stdin = input
    method stdout = output_writer
  end in
  let finished, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Fun.protect
      ~finally:(fun () -> Eio.Flow.close output_writer; Eio.Promise.resolve finish ())
      (fun () -> Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env state));
  let reader = Eio.Buf_read.of_flow output ~max_size:(1024 * 1024) in
  let input_open = ref true in
  let close_input () =
    if !input_open then (input_open := false; Eio.Flow.close input_writer) in
  let send message =
    Eio.Flow.copy_string (Yojson.Safe.to_string message ^ "\n") input_writer in
  let read_response () =
    Eio.Time.with_timeout_exn clock 5. (fun () ->
      Yojson.Safe.from_string (Eio.Buf_read.line reader)) in
  Fun.protect
    ~finally:(fun () -> close_input (); if not was_ready then Eio_guard.disable ())
    (fun () ->
      f ~send ~read_response;
      close_input ();
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished);
      (match Eio.Buf_read.line reader with
       | exception End_of_file -> ()
       | _ -> Alcotest.fail "unexpected trailing stdio response"))

let test_stdio_ping_is_answered_during_a_long_tool_call () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let modern = stdio_modern_params () in
    let release, resolve_release = Eio.Promise.create () in
    let entered, resolve_entered = Eio.Promise.create () in
    let handle_request =
      parked_tool_call ~release
        ~on_enter:(fun () -> Eio.Promise.resolve resolve_entered ())
        ~on_cancel:(fun () -> ()) in
    with_concurrent_stdio ~clock ~sw ~handle_request state (fun ~send ~read_response ->
      send (stdio_request ~id:(`Int 10) ~params:stdio_legacy_initialize_params "initialize");
      let opened = read_response () in
      Alcotest.(check bool) "the legacy session opens" true
        (Yojson.Safe.Util.member "id" opened = `Int 10
         && Yojson.Safe.Util.member "error" opened = `Null);
      send (stdio_request ~id:(`Int 1) ~params:modern "tools/call");
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await entered);
      send (stdio_request ~id:(`Int 2) "ping");
      let ping = read_response () in
      Alcotest.(check bool) "ping is answered with its result while the call is parked" true
        (Yojson.Safe.Util.member "id" ping = `Int 2
         && Yojson.Safe.Util.member "result" ping = `Assoc []);
      Eio.Promise.resolve resolve_release ();
      let call = read_response () in
      Alcotest.(check bool) "the call answers once released" true
        (Yojson.Safe.Util.member "id" call = `Int 1)))

let test_stdio_cancellation_stops_a_running_tool_call () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let modern = stdio_modern_params () in
    let release, _ = Eio.Promise.create () in
    let entered, resolve_entered = Eio.Promise.create () in
    let cancelled, resolve_cancelled = Eio.Promise.create () in
    let handle_request =
      parked_tool_call ~release
        ~on_enter:(fun () -> Eio.Promise.resolve resolve_entered ())
        ~on_cancel:(fun () -> Eio.Promise.resolve resolve_cancelled ()) in
    with_concurrent_stdio ~clock ~sw ~handle_request state (fun ~send ~read_response ->
      send (stdio_request ~id:(`Int 10) ~params:stdio_legacy_initialize_params "initialize");
      let opened = read_response () in
      Alcotest.(check bool) "the legacy session opens" true
        (Yojson.Safe.Util.member "id" opened = `Int 10
         && Yojson.Safe.Util.member "error" opened = `Null);
      send (stdio_request ~id:(`Int 1) ~params:modern "tools/call");
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await entered);
      send (stdio_request ~params:(`Assoc [ "requestId", `Int 1 ]) "notifications/cancelled");
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await cancelled);
      send (stdio_request ~id:(`Int 2) "ping");
      let next = read_response () in
      Alcotest.(check bool) "the cancelled call wrote nothing and the loop still answers" true
        (Yojson.Safe.Util.member "id" next = `Int 2
         && Yojson.Safe.Util.member "result" next = `Assoc [])))

(* Over stdio the request's switch ends with its answer, so the call behind a
   taskId has to run somewhere else, and still end with the server. *)
let test_stdio_task_outlives_its_request_but_not_the_server () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let store = Filename.concat (Filename.concat base_path ".masc") "mcp-tasks" in
  let modern =
    ( "_meta"
    , `Assoc
        [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
        ; ( Mcp_transport_protocol.client_capabilities_meta_key
          , `Assoc [ "extensions", `Assoc [ Masc.Mcp_task_methods.extension_id, `Assoc [] ] ] )
        ] )
  in
  let result_field name response =
    Yojson.Safe.Util.(response |> member "result" |> member name) in
  let run ~after_sec f =
    let entered, set_entered = Eio.Promise.create () in
    let cancelled, set_cancelled = Eio.Promise.create () in
    let released, set_released = Eio.Promise.create () in
    let handle_call_tool_eio ~sw:_ ~clock:_ ~profile:_ ~protocol:_ ?mcp_session_id:_
          ~bearer:_ _state id _request =
      Eio.Promise.resolve set_entered ();
      (try Eio.Promise.await released
       with Eio.Cancel.Cancelled _ as exn -> Eio.Promise.resolve set_cancelled (); raise exn);
      Mcp_transport_protocol.make_response ~id (`Assoc [ "content", `List [] ])
    in
    let handle_request ~clock ~sw ~task_sw ~mcp_session_id state request =
      Masc.Mcp_server_eio_protocol.handle_request ~handle_call_tool_eio
        ~handle_read_resource_eio:(fun ~sender:_ _ _ _ -> `Assoc [])
        ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state
        request
    in
    Masc_test_deps.with_file_owned_values
      [ Env_config_runtime.Transport.mcp_task_after_store_name, string_of_float after_sec ]
      (fun () ->
        with_concurrent_stdio ~clock ~sw ~handle_request state (fun ~send ~read_response ->
          send
            (stdio_request ~id:(`Int 1)
               ~params:(`Assoc [ "name", `String "masc_status"; modern ]) "tools/call");
          Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await entered);
          f ~send ~read_response
            ~release:(fun () -> Eio.Promise.resolve set_released ())
            ~await_cancel:(fun () ->
              Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await cancelled))))
  in
  run ~after_sec:60. (fun ~send ~read_response:_ ~release:_ ~await_cancel ->
    send (stdio_request ~params:(`Assoc [ "requestId", `Int 1 ]) "notifications/cancelled");
    await_cancel ());
  Alcotest.(check bool) "a cancel before the task id leaves no task" false
    (Sys.file_exists store);
  run ~after_sec:0.01 (fun ~send ~read_response ~release ~await_cancel:_ ->
    let task_id = result_field "taskId" (read_response ()) in
    let status () =
      send (stdio_request ~id:(`Int 2) ~params:(`Assoc [ "taskId", task_id; modern ]) "tasks/get");
      result_field "status" (read_response ())
    in
    Alcotest.(check bool) "the call goes on after its request ended" true
      (status () = `String "working");
    release ();
    let rec settle () =
      match status () with
      | `String "working" -> Eio.Time.sleep clock 0.005; settle ()
      | status -> status
    in
    Alcotest.(check bool) "and completes" true (settle () = `String "completed"));
  let left = ref "" in
  run ~after_sec:0.01 (fun ~send:_ ~read_response ~release:_ ~await_cancel:_ ->
    left := Yojson.Safe.Util.to_string (result_field "taskId" (read_response ())));
  let record = Yojson.Safe.from_file (Filename.concat store (!left ^ ".json")) in
  Alcotest.(check bool) "a task the server left behind is failed" true
    (Yojson.Safe.Util.(record |> member "status" |> member "kind") = `String "failed")

(* A sink that pauses either before or after its first byte. In both cases the
   response has committed under the output lock; the second response is still
   waiting for that lock. No wall-clock delay decides the ordering. *)
module Stdio_partial_sink = struct
  type t =
    { output : Buffer.t
    ; first_byte : unit Eio.Promise.u
    ; release : unit Eio.Promise.t
    ; write_first_byte : bool
    ; mutable began : bool
    }

  let single_write t bufs =
    let bytes = String.concat "" (List.map Cstruct.to_string bufs) in
    if not t.began then (
      t.began <- true;
      Eio.Promise.resolve t.first_byte ();
      if t.write_first_byte then (Buffer.add_char t.output bytes.[0]; 1)
      else (
        Eio.Promise.await t.release;
        Buffer.add_string t.output bytes;
        String.length bytes))
    else (
      Eio.Promise.await t.release;
      Buffer.add_string t.output bytes;
      String.length bytes)

  let copy t ~src = Eio.Flow.Pi.simple_copy ~single_write t ~src
end

let test_stdio_requires_enabled_guard () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let was_ready = Eio_guard.is_ready () in
  Fun.protect
    ~finally:(fun () ->
      if was_ready then Eio_guard.enable () else Eio_guard.disable ();
      cleanup_dir base_path)
    (fun () ->
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      Eio_guard.disable ();
      let handle_request ~clock:_ ~sw:_ ~task_sw:_ ~mcp_session_id:_ _ _ =
        Alcotest.fail "request handler must not run" in
      Alcotest.check_raises "guard checked before reading stdin"
        (Invalid_argument "run_stdio requires Eio_guard.enable () for its entire lifetime")
        (fun () -> Masc.Mcp_server_eio_protocol.run_stdio
          ~handle_request ~sw ~env state))

let test_stdio_eof_drains_committed_response () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let was_ready = Eio_guard.is_ready () in
    Fun.protect ~finally:(fun () -> if was_ready then Eio_guard.enable () else Eio_guard.disable ()) (fun () ->
      Eio_guard.enable ();
        List.iter (fun (framed, write_first_byte) ->
        let input, input_writer = Eio_unix.pipe sw in
        let first_byte, signal_first = Eio.Promise.create () in
        let release, signal_release = Eio.Promise.create () in
        let parked, signal_parked = Eio.Promise.create () in
        let waiting_output, signal_waiting_output = Eio.Promise.create () in
        let cancelled, signal_cancelled = Eio.Promise.create () in
        let finished, signal_finished = Eio.Promise.create () in
        let output = Buffer.create 128 in
        let sink_state : Stdio_partial_sink.t =
          { output; first_byte = signal_first; release; write_first_byte; began = false } in
        let stdout = Eio.Resource.T (sink_state, Eio.Flow.Pi.sink (module Stdio_partial_sink)) in
        let stdio_env = object
          method clock = clock
          method stdin = input
          method stdout = stdout
        end in
        let response = `Assoc
          [ "jsonrpc", `String "2.0"; "id", `Int 1; "result", `Assoc [] ] in
        let handle_request ~clock:_ ~sw:_ ~task_sw:_ ~mcp_session_id:_ _state request =
          let id = Option.value (Mcp_request_body.field "id" request) ~default:`Null in
          match id with
          | `Int 1 -> response
          | `Int 3 ->
            Eio.Promise.resolve signal_waiting_output ();
            `Assoc [ "jsonrpc", `String "2.0"; "id", `Int 3; "result", `Assoc [] ]
          | `Int 2 ->
            Eio.Promise.resolve signal_parked ();
            (try Eio.Promise.await (fst (Eio.Promise.create ())) with
             | Eio.Cancel.Cancelled _ as exn ->
               Eio.Promise.resolve signal_cancelled ();
               raise exn)
          | _ -> Alcotest.fail "unexpected test request" in
        Eio.Fiber.fork ~sw (fun () ->
          Fun.protect ~finally:(fun () -> Eio.Promise.resolve signal_finished ())
            (fun () -> Masc.Mcp_server_eio_protocol.run_stdio
              ~handle_request ~sw ~env:stdio_env state));
        let send id =
          let request = stdio_request ~id:(`Int id) ~params:(stdio_modern_params ()) "tools/call"
            |> Yojson.Safe.to_string in
          let message = if framed then
              Printf.sprintf "Content-Length: %d\r\n\r\n%s" (String.length request) request
            else request ^ "\n" in
          Eio.Flow.copy_string message input_writer in
        send 1;
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await first_byte);
        (* This handler is done, but its response is waiting for the first
           writer's output lock and has not committed. *)
        send 3;
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await waiting_output);
        send 2;
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await parked);
        Eio.Flow.close input_writer;
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await cancelled);
        Alcotest.(check bool) "committed output keeps shutdown pending" false
          (Eio.Promise.is_resolved finished);
        Eio.Promise.resolve signal_release ();
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished);
        let body = Yojson.Safe.to_string response in
        let expected = if framed then
            Printf.sprintf "Content-Length: %d\r\n\r\n%s" (String.length body) body
          else body ^ "\n" in
        Alcotest.(check string) "committed response is whole; parked call emits nothing"
          expected (Buffer.contents output))
        [ false, false; false, true; true, false; true, true ]))

(* A sink that fails once after accepting one byte, but would accept later
   writes. This detects attempts to append a second frame after corruption. *)
module Stdio_failing_sink = struct
  type t =
    { output : Buffer.t
    ; first_byte : unit Eio.Promise.u
    ; fail_now : unit Eio.Promise.t
    ; mutable writes : int
    }

  let single_write t bufs =
    let bytes = String.concat "" (List.map Cstruct.to_string bufs) in
    t.writes <- t.writes + 1;
    match t.writes with
    | 1 ->
      Buffer.add_char t.output bytes.[0];
      Eio.Promise.resolve t.first_byte ();
      1
    | 2 -> Eio.Promise.await t.fail_now; failwith "injected stdout failure"
    | _ -> Buffer.add_string t.output bytes; String.length bytes

  let copy t ~src = Eio.Flow.Pi.simple_copy ~single_write t ~src
end

let test_stdio_write_failure_never_appends_another_frame () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let was_ready = Eio_guard.is_ready () in
    Eio_guard.enable ();
    Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ()) (fun () ->
      List.iter (fun (framed, synchronous) ->
        let input, input_writer = Eio_unix.pipe sw in
        let started, signal_started = Eio.Promise.create () in
        let fail_now, signal_failure = Eio.Promise.create () in
        let second, signal_second = Eio.Promise.create () in
        let finished, signal_finished = Eio.Promise.create () in
        let output = Buffer.create 128 in
        let sink_state : Stdio_failing_sink.t =
          { output; first_byte = signal_started; fail_now; writes = 0 } in
        let stdout = Eio.Resource.T (sink_state, Eio.Flow.Pi.sink (module Stdio_failing_sink)) in
        let stdio_env = object
          method clock = clock
          method stdin = input
          method stdout = stdout
        end in
        let handle_request ~clock:_ ~sw:_ ~task_sw:_ ~mcp_session_id:_ _state request =
          let id = Option.value (Mcp_request_body.field "id" request) ~default:`Null in
          if id = `Int 2 then Eio.Promise.resolve signal_second ();
          `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", `Assoc [] ] in
        Eio.Fiber.fork ~sw (fun () ->
          let error =
            try Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env:stdio_env state; None
            with Eio.Cancel.Cancelled _ as exn -> raise exn | exn -> Some exn in
          Eio.Promise.resolve signal_finished error);
        let send id =
          let method_ = if synchronous then "server/discover" else "tools/call" in
          let request = stdio_request ~id:(`Int id) ~params:(stdio_modern_params ()) method_
            |> Yojson.Safe.to_string in
          let message = if framed then
              Printf.sprintf "Content-Length: %d\r\n\r\n%s" (String.length request) request
            else request ^ "\n" in
          Eio.Flow.copy_string message input_writer in
        send 1;
        Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
        if not synchronous then (
          send 2;
          Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await second));
        Eio.Promise.resolve signal_failure ();
        let error = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished) in
        Eio.Flow.close input_writer;
        let rec contains_sink_failure = function
          | Failure message -> String.equal message "injected stdout failure"
          | Eio.Exn.Multiple failures -> List.exists (fun (exn, _) -> contains_sink_failure exn) failures
          | _ -> false in
        Alcotest.(check bool) "transport retains the original sink failure" true
          (Option.fold ~none:false ~some:contains_sink_failure error);
        Alcotest.(check int) "no later sink write was attempted" 2 sink_state.writes;
        Alcotest.(check int) "no second frame was appended" 1 (Buffer.length output))
        [ false, false; false, true; true, false; true, true ]))

(* The acknowledgement goes through first. Once armed, a notification writes
   one byte and blocks, modelling a publisher owned by another request fiber. *)
module Stdio_subscription_sink = struct
  type t =
    { output : Buffer.t
    ; acknowledged : unit Eio.Promise.u
    ; notification_started : unit Eio.Promise.u
    ; release : unit Eio.Promise.t
    ; fail_after_release : bool
    ; armed : bool Atomic.t
    ; mutable began : bool
    }

  let single_write t bufs =
    let bytes = String.concat "" (List.map Cstruct.to_string bufs) in
    if not (Atomic.get t.armed) then (
      Buffer.add_string t.output bytes;
      if String.contains bytes '\n' then ignore (Eio.Promise.try_resolve t.acknowledged ());
      String.length bytes)
    else if not t.began then (
      t.began <- true;
      Buffer.add_char t.output bytes.[0];
      Eio.Promise.resolve t.notification_started ();
      1)
    else (
      Eio.Promise.await t.release;
      if t.fail_after_release then failwith "injected subscription stdout failure";
      Buffer.add_string t.output bytes;
      String.length bytes)

  let copy t ~src = Eio.Flow.Pi.simple_copy ~single_write t ~src
end

exception Test_stdio_parent_cancel

let test_stdio_parent_cancel_drains_external_subscription_send () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let was_ready = Eio_guard.is_ready () in
    Fun.protect ~finally:(fun () -> if was_ready then Eio_guard.enable () else Eio_guard.disable ()) (fun () ->
      Eio_guard.enable ();
      let other_deliveries = Atomic.make 0 in
      let filter = { Mcp_transport_protocol.empty_subscription_filter with tools_list_changed = true } in
      let other = Mcp_subscriptions.register ~subscription_id:(`Int 43) ~filter
          ~send:(fun _ -> ignore (Atomic.fetch_and_add other_deliveries 1); true) in
      Fun.protect ~finally:(fun () -> Mcp_subscriptions.unregister other) (fun () ->
      let before = Mcp_subscriptions.count () in
      let input, input_writer = Eio_unix.pipe sw in
      let ack, signal_ack = Eio.Promise.create () in
      let started, signal_started = Eio.Promise.create () in
      let never_release, _ = Eio.Promise.create () in
      let owner, signal_owner = Eio.Promise.create () in
      let stopped, signal_stopped = Eio.Promise.create () in
      let published, signal_published = Eio.Promise.create () in
      let sink_state : Stdio_subscription_sink.t =
        { output = Buffer.create 128; acknowledged = signal_ack;
          notification_started = signal_started; release = never_release;
          fail_after_release = false; armed = Atomic.make false; began = false } in
      let stdout = Eio.Resource.T (sink_state, Eio.Flow.Pi.sink (module Stdio_subscription_sink)) in
      let stdio_env = object
        method clock = clock
        method stdin = input
        method stdout = stdout
      end in
      let handle_request ~clock ~sw ~task_sw ~mcp_session_id state request =
        Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state request in
      Eio.Fiber.fork ~sw (fun () ->
        let cancelled =
          try Eio.Cancel.sub (fun context ->
            Eio.Promise.resolve signal_owner context;
            Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env:stdio_env state);
            false
          with Eio.Cancel.Cancelled Test_stdio_parent_cancel -> true in
        Eio.Promise.resolve signal_stopped cancelled);
      let params = match stdio_modern_params () with
        | `Assoc fields -> `Assoc (("notifications", `Assoc [ "toolsListChanged", `Bool true ]) :: fields)
        | _ -> assert false in
      let request = stdio_request ~id:(`Int 42) ~params "subscriptions/listen" in
      Eio.Flow.copy_string (Yojson.Safe.to_string request ^ "\n") input_writer;
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await ack);
      Atomic.set sink_state.armed true;
      let owner_domain = Domain.self () in
      Eio.Fiber.fork ~sw (fun () ->
        let ran_elsewhere = Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
          let ran_elsewhere = Domain.self () <> owner_domain in
          Mcp_subscriptions.notify_tools_list_changed (`Assoc []);
          ran_elsewhere) in
        Eio.Promise.resolve signal_published ran_elsewhere);
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
      Eio.Flow.close input_writer;
      let rec wait_until_retired () =
        if Mcp_subscriptions.count () <> before then (Eio.Fiber.yield (); wait_until_retired ()) in
      Eio.Time.with_timeout_exn clock 5. wait_until_retired;
      Alcotest.(check bool) "EOF waits for the committed external send" false
        (Eio.Promise.is_resolved stopped);
      Eio.Cancel.cancel (Eio.Promise.await owner) Test_stdio_parent_cancel;
      let cancelled = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await stopped) in
      Alcotest.(check bool) "original parent cancellation propagates" true cancelled;
      let ran_elsewhere = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await published) in
      Alcotest.(check bool) "publisher ran on another domain" true ran_elsewhere;
      Alcotest.(check int) "other subscribers still receive the event" 1 (Atomic.get other_deliveries);
      Alcotest.(check int) "the subscriber is retired and drained" before (Mcp_subscriptions.count ())))
      )

exception Test_stdio_earlier_cancel

module Stdio_early_failure_source = struct
  type t =
    { request : string
    ; fail_now : unit Eio.Promise.t
    ; waiting : unit Eio.Promise.u
    ; mutable offset : int
    }

  let read_methods = []
  let single_read t target =
    let remaining = String.length t.request - t.offset in
    if remaining > 0 then (
      let n = min remaining (Cstruct.length target) in
      Cstruct.blit_from_string t.request t.offset target 0 n;
      t.offset <- t.offset + n;
      n)
    else (
      ignore (Eio.Promise.try_resolve t.waiting ());
      Eio.Promise.await t.fail_now;
      raise (Eio.Cancel.Cancelled Test_stdio_earlier_cancel))
end

let test_stdio_prior_failure_precedes_drain_cancellation () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let was_ready = Eio_guard.is_ready () in
    Eio_guard.enable ();
    Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ()) (fun () ->
      let before = Mcp_subscriptions.count () in
      let params = match stdio_modern_params () with
        | `Assoc fields -> `Assoc (("notifications", `Assoc [ "toolsListChanged", `Bool true ]) :: fields)
        | _ -> assert false in
      let request = stdio_request ~id:(`Int 42) ~params "subscriptions/listen"
        |> Yojson.Safe.to_string in
      let fail_now, signal_failure = Eio.Promise.create () in
      let waiting, signal_waiting = Eio.Promise.create () in
      let source : Stdio_early_failure_source.t =
        { request = request ^ "\n"; fail_now; waiting = signal_waiting; offset = 0 } in
      let stdin = Eio.Resource.T (source, Eio.Flow.Pi.source (module Stdio_early_failure_source)) in
      let ack, signal_ack = Eio.Promise.create () in
      let started, signal_started = Eio.Promise.create () in
      let never_release, _ = Eio.Promise.create () in
      let owner, signal_owner = Eio.Promise.create () in
      let finished, signal_finished = Eio.Promise.create () in
      let published, signal_published = Eio.Promise.create () in
      let sink : Stdio_subscription_sink.t =
        { output = Buffer.create 128; acknowledged = signal_ack;
          notification_started = signal_started; release = never_release;
          fail_after_release = false; armed = Atomic.make false; began = false } in
      let stdout = Eio.Resource.T (sink, Eio.Flow.Pi.sink (module Stdio_subscription_sink)) in
      let stdio_env = object
        method clock = clock
        method stdin = stdin
        method stdout = stdout
      end in
      let handle_request ~clock ~sw ~task_sw ~mcp_session_id state request =
        Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state request in
      Eio.Fiber.fork ~sw (fun () ->
        let error =
          try Eio.Cancel.sub (fun context ->
            Eio.Promise.resolve signal_owner context;
            Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env:stdio_env state); None
          with exn -> Some exn in
        Eio.Promise.resolve signal_finished error);
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await ack);
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await waiting);
      Atomic.set sink.armed true;
      Eio.Fiber.fork ~sw (fun () ->
        Mcp_subscriptions.notify_tools_list_changed (`Assoc []);
        Eio.Promise.resolve signal_published ());
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
      Eio.Promise.resolve signal_failure ();
      let rec wait_until_retired () =
        if Mcp_subscriptions.count () <> before then (Eio.Fiber.yield (); wait_until_retired ()) in
      Eio.Time.with_timeout_exn clock 5. wait_until_retired;
      Eio.Cancel.cancel (Eio.Promise.await owner) Test_stdio_parent_cancel;
      let error = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished) in
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await published);
      Alcotest.(check bool) "earlier failure takes precedence over drain cancellation" true
        (match error with Some (Eio.Cancel.Cancelled Test_stdio_earlier_cancel) -> true
         | Some _ | None -> false)))

let test_stdio_eof_reports_external_send_failure () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let was_ready = Eio_guard.is_ready () in
    Eio_guard.enable ();
    Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ()) (fun () ->
      let before = Mcp_subscriptions.count () in
      let input, input_writer = Eio_unix.pipe sw in
      let ack, signal_ack = Eio.Promise.create () in
      let started, signal_started = Eio.Promise.create () in
      let release, signal_release = Eio.Promise.create () in
      let finished, signal_finished = Eio.Promise.create () in
      let published, signal_published = Eio.Promise.create () in
      let sink_state : Stdio_subscription_sink.t =
        { output = Buffer.create 128; acknowledged = signal_ack;
          notification_started = signal_started; release;
          fail_after_release = true; armed = Atomic.make false; began = false } in
      let stdout = Eio.Resource.T (sink_state, Eio.Flow.Pi.sink (module Stdio_subscription_sink)) in
      let stdio_env = object
        method clock = clock
        method stdin = input
        method stdout = stdout
      end in
      let handle_request ~clock ~sw ~task_sw ~mcp_session_id state request =
        Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~task_sw ?mcp_session_id state request in
      Eio.Fiber.fork ~sw (fun () ->
        let error =
          try Masc.Mcp_server_eio_protocol.run_stdio ~handle_request ~sw ~env:stdio_env state; None
          with Eio.Cancel.Cancelled _ as exn -> raise exn | exn -> Some exn in
        Eio.Promise.resolve signal_finished error);
      let params = match stdio_modern_params () with
        | `Assoc fields -> `Assoc (("notifications", `Assoc [ "toolsListChanged", `Bool true ]) :: fields)
        | _ -> assert false in
      let request = stdio_request ~id:(`Int 42) ~params "subscriptions/listen" in
      Eio.Flow.copy_string (Yojson.Safe.to_string request ^ "\n") input_writer;
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await ack);
      Atomic.set sink_state.armed true;
      Eio.Fiber.fork ~sw (fun () ->
        Mcp_subscriptions.notify_tools_list_changed (`Assoc []);
        Eio.Promise.resolve signal_published ());
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
      Eio.Flow.close input_writer;
      let rec wait_until_retired () =
        if Mcp_subscriptions.count () <> before then (Eio.Fiber.yield (); wait_until_retired ()) in
      Eio.Time.with_timeout_exn clock 5. wait_until_retired;
      Eio.Promise.resolve signal_release ();
      let error = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await finished) in
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await published);
      Alcotest.(check bool) "owner retains the original sink failure after EOF" true
        (match error with Some (Failure message) ->
           String.equal message "injected subscription stdout failure"
         | Some _ | None -> false)))

let test_subscription_retirement_keeps_drain_authority () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ()) (fun () ->
    let before = Mcp_subscriptions.count () in
    let started, signal_started = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    let removed, signal_removed = Eio.Promise.create () in
    let owner_drained, signal_owner_drained = Eio.Promise.create () in
    let published, signal_published = Eio.Promise.create () in
    let filter = { Mcp_transport_protocol.empty_subscription_filter with tools_list_changed = true } in
    let token = Mcp_subscriptions.register ~subscription_id:(`Int 44) ~filter
        ~send:(fun _ -> Eio.Promise.resolve signal_started (); Eio.Promise.await release; true) in
    Eio.Fiber.fork ~sw (fun () ->
      Mcp_subscriptions.notify_tools_list_changed (`Assoc []);
      Eio.Promise.resolve signal_published ());
    Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
    Eio.Fiber.fork ~sw (fun () ->
      Mcp_subscriptions.unregister token;
      Eio.Promise.resolve signal_removed ());
    let rec wait_until_removed () =
      if Mcp_subscriptions.count () <> before then (Eio.Fiber.yield (); wait_until_removed ()) in
    Eio.Time.with_timeout_exn clock 5. wait_until_removed;
    (* Another publisher already removed the registry entry. The owner token
       must still name the same send lock and not falsely report a drain. *)
    let retired = Mcp_subscriptions.retire token in
    Eio.Fiber.fork ~sw (fun () ->
      Mcp_subscriptions.await_retired retired;
      Eio.Promise.resolve signal_owner_drained ());
    Alcotest.(check bool) "owner drain waits for the removed entry" false
      (Eio.Promise.is_resolved owner_drained);
    Alcotest.(check bool) "other unregister also waits" false (Eio.Promise.is_resolved removed);
    Eio.Promise.resolve signal_release ();
    Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await owner_drained);
    Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await removed);
    Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await published);
    Alcotest.(check int) "entry remains absent" before (Mcp_subscriptions.count ()))

let test_task_subscribers_hear_every_tool_that_writes_the_backlog () =
  Eio_main.run @@ fun _env ->
  let task_uris = [ "masc://tasks"; "masc://tasks.json" ] in
  let told = ref [] in
  let filter =
    { Mcp_transport_protocol.empty_subscription_filter with resource_subscriptions = task_uris } in
  let token = Mcp_subscriptions.register ~subscription_id:(`String "task-list") ~filter
      ~send:(function
        | Mcp_subscriptions.Notification message ->
          told := Yojson.Safe.Util.(message |> member "params" |> member "uri" |> to_string) :: !told;
          true
        | Mcp_subscriptions.Closing _ -> true) in
  Fun.protect ~finally:(fun () -> Mcp_subscriptions.unregister token) (fun () ->
    let hears expected tool =
      let tool_name = Tool_name.Task_name.to_string tool in
      told := [];
      Masc.Mcp_server_eio_protocol.maybe_emit_resource_notifications ~success:true ~tool_name;
      Alcotest.(check (list string)) tool_name expected (List.sort String.compare !told) in
    List.iter (hears task_uris)
      Tool_name.Task_name.[ Add_task; Batch_add_tasks; Transition; Update_priority ];
    List.iter (hears []) Tool_name.Task_name.[ Tasks; Task_history; Task_set_goal ])

(* Shutdown takes the subscription out of the registry at once, waits for the
   delivery already being written to it, and hands it the closing after that
   delivery: the cancellation, then the completion result. A notification
   published after the shutdown reaches nobody. *)
let test_subscription_shutdown_follows_the_delivery_in_flight () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect
    ~finally:(fun () ->
      Mcp_subscriptions.reset_for_test ();
      if not was_ready then Eio_guard.disable ())
    (fun () ->
      let before = Mcp_subscriptions.count () in
      let started, signal_started = Eio.Promise.create () in
      let release, signal_release = Eio.Promise.create () in
      let shut, signal_shut = Eio.Promise.create () in
      let written = ref [] in
      let label message =
        match Yojson.Safe.Util.member "method" message, Yojson.Safe.Util.member "result" message with
        | `String name, _ -> name
        | _, `Assoc _ -> "result"
        | _, _ -> "other"
      in
      let filter = { Mcp_transport_protocol.empty_subscription_filter with tools_list_changed = true } in
      let _token : Mcp_subscriptions.token =
        Mcp_subscriptions.register ~subscription_id:(`Int 45) ~filter
          ~send:(function
            | Mcp_subscriptions.Notification _ ->
              Eio.Promise.resolve signal_started ();
              Eio.Promise.await release;
              written := !written @ [ "notification" ];
              true
            | Mcp_subscriptions.Closing messages ->
              written := !written @ List.map label messages;
              true)
      in
      Eio.Fiber.fork ~sw (fun () -> Mcp_subscriptions.notify_tools_list_changed (`Assoc []));
      Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await started);
      Eio.Fiber.fork ~sw (fun () ->
        Eio.Promise.resolve signal_shut (Mcp_subscriptions.shut_down ~reason:"test shutdown"));
      let rec wait_until_taken () =
        if Mcp_subscriptions.count () <> before then (Eio.Fiber.yield (); wait_until_taken ())
      in
      Eio.Time.with_timeout_exn clock 5. wait_until_taken;
      Alcotest.(check bool) "shutdown waits for the delivery being written" false
        (Eio.Promise.is_resolved shut);
      Mcp_subscriptions.notify_tools_list_changed (`Assoc []);
      Eio.Promise.resolve signal_release ();
      let ended = Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await shut) in
      Alcotest.(check int) "the stream took the closing" 1 ended.Mcp_subscriptions.closed;
      Alcotest.(check (list string)) "the closing follows the delivery in flight"
        [ "notification"; "notifications/cancelled"; "result" ] !written)

let test_stdio_legacy_ping_and_modern_removal () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let initialize = `Assoc
      [ "protocolVersion", `String "2025-11-25"; "capabilities", `Assoc []
      ; "clientInfo", `Assoc [ "name", `String "test"; "version", `String "1" ] ] in
    let responses = run_stdio_messages ~clock ~sw state
      [ stdio_request ~id:(`Int 21) ~params:initialize "initialize"
      ; stdio_request ~id:(`Int 22) "ping"
      ; stdio_request "notifications/initialized"
      ; stdio_request ~id:(`Int 23) "ping"
      ; stdio_request ~id:(`Int 24) ~params:(stdio_modern_params ()) "ping"
      ; stdio_request ~id:(`Int 25) ~params:`Null "ping"
      ; stdio_request ~id:(`Int 26) ~params:(`List []) "ping"
      ; stdio_request ~id:(`Int 27) ~params:(`Bool true) "ping"
      ; stdio_request ~id:(`Int 28) ~params:(`Assoc [ "_meta", `Null ]) "ping"
      ; stdio_request ~id:(`Int 29) ~params:(`Assoc [ "_meta", `Assoc [ "progressToken", `Bool true ] ]) "ping"
      ; stdio_request ~id:(`Int 30) ~params:(`Assoc [ "_meta", `Assoc [ "progressToken", `String "p" ]; "extra", `Int 1 ]) "ping" ] in
    match responses with
    | [ _; before_ready; after_ready; modern; null_params; list_params; bool_params;
        bad_meta; bad_token; valid_meta ] ->
      List.iter2 (fun id response ->
        Alcotest.(check bool) "legacy ping returns an empty result with its ID" true
          (Yojson.Safe.Util.member "id" response = `Int id
           && Yojson.Safe.Util.member "result" response = `Assoc []))
        [ 22; 23 ] [ before_ready; after_ready ];
      Alcotest.(check int) "modern ping was removed" (-32601) (error_code_exn modern);
      Alcotest.(check bool) "modern error preserves ID" true
        (Yojson.Safe.Util.member "id" modern = `Int 24);
      List.iter2 (fun id response ->
        Alcotest.(check int) "invalid ping params rejected" (-32602) (error_code_exn response);
        Alcotest.(check bool) "ping error preserves ID" true
          (Yojson.Safe.Util.member "id" response = `Int id))
        [ 25; 26; 27; 28; 29 ] [ null_params; list_params; bool_params; bad_meta; bad_token ];
      Alcotest.(check bool) "legacy metadata and extensions are accepted" true
        (Yojson.Safe.Util.member "id" valid_meta = `Int 30
         && Yojson.Safe.Util.member "result" valid_meta = `Assoc [])
    | _ -> Alcotest.fail "expected initialize and nine ping responses")

let test_stdio_rejects_unissued_modern_continuations () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let params field name continuation =
      match stdio_modern_params () with
      | `Assoc fields -> `Assoc ((field, `String name) :: continuation :: fields)
      | _ -> assert false in
    let cases =
      [ 31, "tools/call", "name", "masc_status", ("requestState", `String "opaque")
      ; 32, "tools/call", "name", "masc_status", ("inputResponses", `Assoc [])
      ; 33, "resources/read", "uri", "masc://status", ("requestState", `String "opaque")
      ; 34, "resources/read", "uri", "masc://status", ("inputResponses", `Assoc [])
      ; 35, "prompts/get", "name", "tool_help", ("requestState", `String "opaque")
      ; 36, "prompts/get", "name", "tool_help", ("inputResponses", `Assoc []) ] in
    let messages = List.map (fun (id, method_, field, name, continuation) ->
      stdio_request ~id:(`Int id) ~params:(params field name continuation) method_) cases in
    let responses = run_stdio_messages ~clock ~sw state messages in
    Alcotest.(check int) "one error per request" (List.length cases) (List.length responses);
    List.iter2 (fun (id, _, _, _, _) response ->
      Alcotest.(check int) "unissued continuation is invalid" (-32602) (error_code_exn response);
      Alcotest.(check bool) "original ID is preserved" true
        (Yojson.Safe.Util.member "id" response = `Int id)) cases responses)

let test_stdio_modern_calls_do_not_reuse_legacy_identity () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
    let before = Client_registry_eio.total_count () in
    let observed = ref [] in
    let on_handled session request _response =
      let method_ = Option.value (Mcp_request_body.field "method" request) ~default:`Null in
      let subscribed = match session with
        | None -> false
        | Some session_id ->
          Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
            ~session_id ~uri:"masc://status" in
      observed := (method_, session, Client_registry_eio.total_count (), subscribed) :: !observed
    in
    let modern_call arguments =
      match stdio_modern_params () with
      | `Assoc fields -> `Assoc (("name", `String "masc_status") :: ("arguments", arguments) :: fields)
      | _ -> assert false
    in
    let initialize = `Assoc
      [ "protocolVersion", `String "2025-11-25"; "capabilities", `Assoc []
      ; "clientInfo", `Assoc [ "name", `String "test"; "version", `String "1" ] ] in
    let uri = `Assoc [ "uri", `String "masc://status" ] in
    let responses = run_stdio_messages ~on_handled ~clock ~sw state
      [ stdio_request ~id:(`Int 1) ~params:(modern_call (`Assoc [ "_agent_name", `String "alice" ])) "tools/call"
      ; stdio_request ~id:(`Int 2) ~params:(modern_call (`Assoc [])) "tools/call"
      ; stdio_request ~id:(`Int 3) ~params:initialize "initialize"
      ; stdio_request "notifications/initialized"
      ; stdio_request ~id:(`Int 6) ~params:(`Assoc
          [ "name", `String "masc_status"; "arguments", `Assoc [ "_agent_name", `String "legacy-alice" ] ]) "tools/call"
      ; stdio_request ~id:(`Int 4) ~params:uri "resources/subscribe"
      ; stdio_request ~id:(`Int 5) ~params:uri "resources/unsubscribe"
      ; stdio_request ~id:(`Int 7) ~params:uri "resources/subscribe" ] in
    let seen = List.rev !observed in
    (match seen with
     | [ (`String "tools/call", None, count1, _); (`String "tools/call", None, count2, _)
       ; (`String "initialize", Some session1, _, _); (`String "notifications/initialized", Some session2, _, _)
       ; (`String "tools/call", Some session3, legacy_count, _)
       ; (`String "resources/subscribe", Some session4, _, true)
       ; (`String "resources/unsubscribe", Some session5, _, false)
       ; (`String "resources/subscribe", Some session6, _, true) ] ->
       Alcotest.(check int) "first modern call does not cache its caller" before count1;
       Alcotest.(check int) "second modern call has no prior caller cache" before count2;
       Alcotest.(check int) "legacy call registered an identity" (before + 1) legacy_count;
       Alcotest.(check bool) "legacy lifecycle keeps one connection session" true
         (String.equal session1 session2 && String.equal session2 session3 && String.equal session3 session4
          && String.equal session4 session5 && String.equal session5 session6);
       Alcotest.(check bool) "stdio EOF removes the remaining legacy subscription" false
         (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
            ~session_id:session1 ~uri:"masc://status")
     | _ -> Alcotest.fail "unexpected modern or legacy session admission");
    Alcotest.(check int) "all requests returned one response" 7 (List.length responses);
    List.iter (fun response ->
      Alcotest.(check bool) "tool and legacy subscription requests reached their handler" true
        (Yojson.Safe.Util.member "result" response <> `Null)) responses;
    Alcotest.(check int) "stdio EOF removed legacy identity" before (Client_registry_eio.total_count ()))

let test_stdio_forwards_external_credential () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect ~finally:(fun () ->
    if not was_ready then Eio_guard.disable ();
    cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    Masc_test_rbac_fixture.with_fixture ~base_path ~now_ms:(fun () -> int_of_float (Eio.Time.now env#clock *. 1000.0)) (fun fx ->
      let token = Authz_credential_token.Pat.to_string fx.worker_pat in
      let service = Authz_credential_token.Service_credential.to_string fx.service_credential in
      let player = Authz_credential_token.Player_credential.to_string fx.player_credential in
      let execute ?auth_token ?request () =
        let input, input_writer = Eio_unix.pipe sw in
        let output, output_writer = Eio_unix.pipe sw in
        let stdio_env : Eio_unix.Stdenv.base = object
          method stdin = input
          method stdout = output_writer
          method stderr = env#stderr
          method net = env#net
          method domain_mgr = env#domain_mgr
          method process_mgr = env#process_mgr
          method clock = env#clock
          method mono_clock = env#mono_clock
          method fs = env#fs
          method cwd = env#cwd
          method secure_random = env#secure_random
          method debug = env#debug
          method backend_id = env#backend_id
        end in
        let finished, finish = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          Fun.protect
            ~finally:(fun () -> Eio.Flow.close output_writer; Eio.Promise.resolve finish ())
            (fun () -> Mcp_eio.run_stdio ~zone:fx.zone ?auth_token ~sw ~env:stdio_env state));
        let request =
          match request with
          | Some req -> req
          | None -> stdio_request ~id:(`Int 10) ~params:(stdio_modern_params ()) "resources/list"
        in
        Eio.Flow.copy_string (Yojson.Safe.to_string request ^ "\n") input_writer;
        let response = Eio.Buf_read.of_flow output ~max_size:(1024 * 1024) |> Eio.Buf_read.line in
        Eio.Flow.close input_writer;
        Eio.Promise.await finished;
        Yojson.Safe.from_string response
      in
      Alcotest.(check int) "missing credential rejected" (-32001) (error_code_exn (execute ()));
      Alcotest.(check int) "invalid credential rejected" (-32001)
        (error_code_exn (execute ~auth_token:"invalid" ()));
      Alcotest.(check int) "player cannot read full workspace resources" (-32001)
        (error_code_exn (execute ~auth_token:player ()));
      Alcotest.(check bool) "explicit PAT caller credential admitted" true
        (Yojson.Safe.Util.member "result" (execute ~auth_token:token ()) <> `Null);
      Alcotest.(check bool) "explicit service credential admitted" true
        (Yojson.Safe.Util.member "result" (execute ~auth_token:service ()) <> `Null);
      (* Scoped PAT enforcement over stdio: a Read_state-only PAT (without
         Use_tool) may read resources/list, but MUST be refused fail-closed on
         a Worker mutation tools/call (e.g. masc_board_post). *)
      let read_only_pat =
        match
          Authz_pat.issue
            fx.zone
            ~user_id:fx.worker_user_id
            ~draw:(fun () -> "pat-stdio-read-only-1")
            ~scope:
              { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
              ; channels = Authz_types.Channel_scope.all
              ; allowed_effects =
                  Authz_types.Effect_scope.only
                    (Authz_types.Effect.Set.singleton Authz_types.Effect.Read_state)
              }
            ~expires_at_ms:None
        with
        | Ok pat -> Authz_credential_token.Pat.to_string pat
        | Error err -> Alcotest.fail ("issue read-only PAT failed: " ^ Authz_write.error_to_string err)
      in
      Alcotest.(check bool) "Read_state-only PAT can read resources/list over stdio" true
        (Yojson.Safe.Util.member "result" (execute ~auth_token:read_only_pat ()) <> `Null);
      let mutation_call_params =
        match stdio_modern_params () with
        | `Assoc fields ->
          `Assoc
            (("name", `String "masc_board_post")
             :: ("arguments", `Assoc [ "title", `String "denied"; "content", `String "no-use-tool" ])
             :: fields)
        | other -> other
      in
      let mutation_request =
        stdio_request ~id:(`Int 11) ~params:mutation_call_params "tools/call"
      in
      let mutation_resp = execute ~auth_token:read_only_pat ~request:mutation_request () in
      Alcotest.(check bool) "Read_state-only PAT mutation tools/call is rejected over stdio" true
        Yojson.Safe.Util.(mutation_resp |> member "result" |> member "isError" |> to_bool);
      Alcotest.(check string) "Read_state-only PAT rejection reports insufficient_role"
        "insufficient_role"
        Yojson.Safe.Util.(
          mutation_resp |> member "result" |> member "structuredContent"
          |> member "auth_error_code" |> to_string);
      (* The credential names the caller over stdio as over HTTP: a post's
         author is the account's id, whatever name the call carries (RFC
         keeper-events-reach-their-readers D7). *)
      Eio_context.set_switch sw;
      reset_board_test_globals ();
      Fun.protect ~finally:reset_board_test_globals (fun () ->
        ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
        let author_of_post ~id arguments =
          let params =
            match stdio_modern_params () with
            | `Assoc fields ->
              `Assoc (("name", `String "masc_board_post") :: ("arguments", `Assoc arguments) :: fields)
            | other -> other
          in
          let response =
            execute ~auth_token:token ~request:(stdio_request ~id:(`Int id) ~params "tools/call") ()
          in
          Yojson.Safe.Util.(structured_content_exn response |> member "author" |> to_string)
        in
        let account = Authz_types.User_id.to_string fx.worker_user_id in
        Alcotest.(check string) "a name the client chose does not author the post" account
          (author_of_post ~id:12
             [ "_agent_name", `String "someone-else"
             ; "author", `String "someone-else"
             ; "content", `String "posted over stdio"
             ]);
        Alcotest.(check string) "an unnamed call authors as the account, as over HTTP" account
          (author_of_post ~id:13 [ "content", `String "posted over stdio without a name" ]))))

let test_handle_request_tools_list () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let first_page = tools_list_response ~clock ~sw state in

  let tools = tools_list_all ~clock ~sw state in

  let names =
    tools
    |> List.filter_map (function
         | `Assoc fields -> List.assoc_opt "name" fields
         | _ -> None)
    |> List.filter_map (function `String s -> Some s | _ -> None)
  in
  (* Public MCP surface: only allowlisted tools are visible. *)
  Alcotest.(check bool)
    "contains masc_status (public surface)"
    true
    (List.mem "masc_status" names);
  Alcotest.(check bool)
    "contains masc_board_post (public surface)"
    true
    (List.mem "masc_board_post" names);
  Alcotest.(check bool)
    "omits masc_voice_agent (public surface)"
    false
    (List.mem "masc_voice_agent" names);
  Alcotest.(check bool)
    "omits masc_voice_speak (public surface)"
    false
    (List.mem "masc_voice_speak" names);
  Alcotest.(check bool)
    "omits masc_voice_ping_pong (public surface)"
    false
    (List.mem "masc_voice_ping_pong" names);
  Alcotest.(check bool)
    "contains masc_board_search (public surface)"
    true
    (List.mem "masc_board_search" names);
  Alcotest.(check bool)
    "contains masc_task_history (public surface)"
    true
    (List.mem "masc_task_history" names);
  Alcotest.(check bool)
    "contains masc_keeper_delegate_status (public surface)"
    true
    (List.mem "masc_keeper_delegate_status" names);
  Alcotest.(check bool)
    "contains masc_keeper_msg (public surface)"
    true
    (List.mem "masc_keeper_msg" names);
  Alcotest.(check bool)
    "removed experiment_start absent from list"
    false
    (List.mem "experiment_start" names);
  Alcotest.(check bool)
    "named workspace list hidden from list"
    false
    (List.mem "masc_workspaces_list" names);
  Alcotest.(check bool)
    "named workspace create hidden from list"
    false
    (List.mem "masc_workspace_create" names);
  Alcotest.(check bool)
    "named workspace enter hidden from list"
    false
    (List.mem "masc_workspace_enter" names);
  Alcotest.(check bool)
    "removed ghost tool absent from list"
    false
    (List.mem "masc_post_create" names);
  Alcotest.(check bool) "first page non-empty" true (names <> []);
  let meta = tools_list_meta_exn first_page in
  let total_count = int_field_exn "tools/list _meta" meta "totalCount" in
  let page_size = int_field_exn "tools/list _meta" meta "pageSize" in
  let result_fields = result_fields_exn first_page in
  Alcotest.(check (option int)) "tools/list ttlMs"
    (Some 5000)
    (match List.assoc_opt "ttlMs" result_fields with
     | Some (`Int value) -> Some value
     | _ -> None);
  Alcotest.(check (option string)) "tools/list cacheScope"
    (Some "private")
    (match List.assoc_opt "cacheScope" result_fields with
     | Some (`String value) -> Some value
     | _ -> None);
  Alcotest.(check bool) "next cursor matches totalCount/pageSize"
    (total_count > page_size)
    (Option.is_some (next_cursor_of_response first_page));

  cleanup_dir base_path

let test_handle_request_tools_list_operator_profile () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 12);
    ("method", `String "tools/list");
    ("params", `Assoc []);
  ]) in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~profile:Mcp_eio.Operator_remote state (Mcp_request_body.parse request)
  in
  (match response with
   | `Assoc fields ->
       (match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) ->
            (match List.assoc_opt "tools" result_fields with
             | Some (`List tools) ->
                 let names =
                   tools
                   |> List.filter_map (function
                        | `Assoc fields -> List.assoc_opt "name" fields
                        | _ -> None)
                   |> List.filter_map (function `String s -> Some s | _ -> None)
                 in
                 Alcotest.(check (list string)) "operator-only tools"
                   [
                     "masc_operator_action";
                     "masc_operator_confirm";
                     "masc_operator_digest";
                     "masc_operator_snapshot";
                     "masc_operator_task_recovery_resolve";
                   ]
                   names;
                 let find_tool name =
                   List.find_map
                     (function
                       | `Assoc fields as tool -> (
                           match List.assoc_opt "name" fields with
                           | Some (`String n) when String.equal n name -> Some tool
                           | _ -> None)
                       | _ -> None)
                     tools
                 in
                 let snapshot_tool =
                   match find_tool "masc_operator_snapshot" with
                   | Some tool -> tool
                   | None -> Alcotest.fail "snapshot tool missing"
                 in
                 let action_tool =
                   match find_tool "masc_operator_action" with
                   | Some tool -> tool
                   | None -> Alcotest.fail "action tool missing"
                 in
                 let digest_tool =
                   match find_tool "masc_operator_digest" with
                   | Some tool -> tool
                   | None -> Alcotest.fail "digest tool missing"
                 in
                 Alcotest.(check bool) "snapshot has title" true
                   (Yojson.Safe.Util.member "title" snapshot_tool <> `Null);
                 (* The tool icon was derived from the read-only capability
                    asserted two lines down, so it shipped no information the
                    same object did not already carry. *)
                 Alcotest.(check bool) "snapshot carries no derived icon" true
                   (Yojson.Safe.Util.member "icons" snapshot_tool = `Null);
                 Alcotest.(check bool) "snapshot readonly hint" true
                   (snapshot_tool |> Yojson.Safe.Util.member "annotations"
                    |> Yojson.Safe.Util.member "readOnlyHint"
                    |> Yojson.Safe.Util.to_bool);
                 Alcotest.(check bool) "digest readonly hint" true
                   (digest_tool |> Yojson.Safe.Util.member "annotations"
                    |> Yojson.Safe.Util.member "readOnlyHint"
                    |> Yojson.Safe.Util.to_bool);
                 Alcotest.(check bool) "action readonly hint" false
                   (action_tool |> Yojson.Safe.Util.member "annotations"
                    |> Yojson.Safe.Util.member "readOnlyHint"
                    |> Yojson.Safe.Util.to_bool);
                 (* Subjective open-world/destructive hints are omitted; the
                    profile exposes only objective typed metadata. *)
                 Alcotest.(check bool) "snapshot omits openWorld hint" true
                   (snapshot_tool |> Yojson.Safe.Util.member "annotations"
                    |> Yojson.Safe.Util.member "openWorldHint" = `Null);
                 Alcotest.(check bool) "digest omits openWorld hint" true
                   (digest_tool |> Yojson.Safe.Util.member "annotations"
                    |> Yojson.Safe.Util.member "openWorldHint" = `Null)
             | _ -> Alcotest.fail "tools not a list")
        | _ -> Alcotest.fail "result not an object")
   | _ -> Alcotest.fail "response not an object");
  cleanup_dir base_path

let test_handle_request_tools_list_managed_profile () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 112);
    ("method", `String "tools/list");
    ("params", `Assoc []);
  ]) in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~profile:Mcp_eio.Managed_agent state (Mcp_request_body.parse request)
  in
  (match response with
   | `Assoc fields ->
       (match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) ->
            (match List.assoc_opt "tools" result_fields with
             | Some (`List tools) ->
                 let names =
                   tools
                   |> List.filter_map (function
                        | `Assoc fields -> List.assoc_opt "name" fields
                        | _ -> None)
                   |> List.filter_map (function `String s -> Some s | _ -> None)
                 in
                 Alcotest.(check bool) "has canonical managed status" true
                   (List.mem "masc_status" names);
                 Alcotest.(check bool) "has canonical managed tasks" true
                   (List.mem "masc_tasks" names);
                 Alcotest.(check bool) "has canonical managed transition" true
                   (List.mem "masc_transition" names);
                 Alcotest.(check bool) "omits managed project status alias" false
                   (List.mem "masc_workspace_status" names);
                 Alcotest.(check bool) "omits managed list tasks alias" false
                   (List.mem "masc_list_tasks" names);
                 Alcotest.(check bool) "omits managed release alias" false
                   (List.mem "masc_release_task" names);
                 Alcotest.(check bool) "omits managed cancel alias" false
                   (List.mem "masc_cancel_task" names);
                 Alcotest.(check bool) "hides managed claim alias" false
                   (List.mem "masc_claim_task" names);
                 Alcotest.(check bool) "omits managed voice agent" false
                   (List.mem "masc_voice_agent" names);
                 Alcotest.(check bool) "omits managed voice speak" false
                   (List.mem "masc_voice_speak" names);
                 Alcotest.(check bool) "omits managed voice ping pong" false
                   (List.mem "masc_voice_ping_pong" names)
             | _ -> Alcotest.fail "tools not a list")
        | _ -> Alcotest.fail "result not an object")
   | _ -> Alcotest.fail "response not an object");
  cleanup_dir base_path

let test_handle_request_tools_call_managed_profile_rejects_hidden_claim_alias () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let sid = "mcp-managed-alias-claim" in
  let init_result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:Masc_test_deps.operator_principal
      ~mcp_session_id:sid state
      ~name:"masc_init" ~arguments:(`Assoc [])
  in
  (* masc_init and setup join are not under test here; initialise the workspace
     fixture directly so downstream managed-profile assertions are isolated. *)
  Alcotest.(check bool) "init returns failure (tool pruned)" false (Tool_result.is_success init_result);
  let _ = Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
  let _bound =
    Masc.Workspace.bind_session (Mcp_server.workspace_config state) ~agent_name:"codex" ~capabilities:[] ()
  in
  let _added =
    Masc_test_deps.add_task (Mcp_server.workspace_config state) ~title:"managed-claim"
      ~priority:2 ~description:""
  in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 113);
    ("method", `String "tools/call");
    ("params", `Assoc [
      ("name", `String "masc_claim_task");
      ("arguments", `Assoc [ ("task_id", `String "task-001") ]);
    ]);
  ]) in
  let metric_name = Otel_genai.Mcp_metric_name.server_operation_duration in
  let labels =
    [
      Otel_genai.Mcp_attr_key.mcp_method_name,
      Otel_genai.Mcp_value.tools_call_method;
      Otel_genai.Attr_key.gen_ai_operation_name, "execute_tool";
      Otel_genai.Attr_key.gen_ai_tool_name, "masc_claim_task";
      Otel_genai.Mcp_attr_key.mcp_protocol_version, "2025-06-18";
      Otel_genai.Mcp_attr_key.network_protocol_name, "http";
      Otel_genai.Mcp_attr_key.network_protocol_version, "2";
      Otel_genai.Mcp_attr_key.network_transport, "tcp";
      Otel_genai.Mcp_attr_key.error_type, Otel_genai.Mcp_value.tool_error_type;
    ]
  in
  let before_count =
    Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
  in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~profile:Mcp_eio.Managed_agent
      ~mcp_session_id:sid
      ~otel_mcp_protocol_version:"2025-06-18"
      ~otel_transport_context:(Otel_dispatch_hook.http_transport_context ~protocol_version:"2")
      state (Mcp_request_body.parse request)
  in
  let response_text = Yojson.Safe.to_string response in
  Alcotest.(check bool) "removed alias rejected" true
    (String_util.contains_substring response_text
       "Tool 'masc_claim_task' is not available on this MCP endpoint");
  Alcotest.(check (float 0.0001)) "rejected tools/call records duration count"
    1.0
    (Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
     -. before_count);
  cleanup_dir base_path

let test_handle_request_tools_call_missing_params_records_duration () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let sid = "mcp-missing-params-duration" in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 114
        ; "method", `String "tools/call"
        ])
  in
  let metric_name = Otel_genai.Mcp_metric_name.server_operation_duration in
  let labels =
    [ Otel_genai.Mcp_attr_key.mcp_method_name, Otel_genai.Mcp_value.tools_call_method
    ; Otel_genai.Attr_key.gen_ai_operation_name, "execute_tool"
    ; Otel_genai.Mcp_attr_key.mcp_protocol_version, "2025-06-18"
    ; Otel_genai.Mcp_attr_key.network_protocol_name, "http"
    ; Otel_genai.Mcp_attr_key.network_protocol_version, "2"
    ; Otel_genai.Mcp_attr_key.network_transport, "tcp"
    ; Otel_genai.Mcp_attr_key.error_type, Otel_genai.Mcp_value.tool_error_type
    ]
  in
  let before_count =
    Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
  in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal
      ~clock
      ~sw
      ~profile:Mcp_eio.Managed_agent
      ~mcp_session_id:sid
      ~otel_mcp_protocol_version:"2025-06-18"
      ~otel_transport_context:(Otel_dispatch_hook.http_transport_context ~protocol_version:"2")
      state
      (Mcp_request_body.parse request)
  in
  let response_text = Yojson.Safe.to_string response in
  Alcotest.(check bool) "missing params rejected" true
    (String_util.contains_substring response_text "Missing params");
  Alcotest.(check (float 0.0001)) "missing params records duration count"
    1.0
    (Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
     -. before_count);
  cleanup_dir base_path

let test_handle_request_tools_call_managed_invalid_arguments_records_duration () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let sid = "mcp-managed-translation-duration" in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 115
        ; "method", `String "tools/call"
        ; ( "params"
          , `Assoc
              [ "name", `String "masc_add_task"
              ; "arguments", `String "not-an-object"
              ] )
        ])
  in
  let metric_name = Otel_genai.Mcp_metric_name.server_operation_duration in
  let labels =
    [ Otel_genai.Mcp_attr_key.mcp_method_name, Otel_genai.Mcp_value.tools_call_method
    ; Otel_genai.Attr_key.gen_ai_operation_name, "execute_tool"
    ; Otel_genai.Attr_key.gen_ai_tool_name, "masc_add_task"
    ; Otel_genai.Mcp_attr_key.mcp_protocol_version, "2025-06-18"
    ; Otel_genai.Mcp_attr_key.network_protocol_name, "http"
    ; Otel_genai.Mcp_attr_key.network_protocol_version, "2"
    ; Otel_genai.Mcp_attr_key.network_transport, "tcp"
    ; Otel_genai.Mcp_attr_key.error_type, Otel_genai.Mcp_value.tool_error_type
    ]
  in
  let before_count =
    Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
  in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal
      ~clock
      ~sw
      ~profile:Mcp_eio.Managed_agent
      ~mcp_session_id:sid
      ~otel_mcp_protocol_version:"2025-06-18"
      ~otel_transport_context:(Otel_dispatch_hook.http_transport_context ~protocol_version:"2")
      state
      (Mcp_request_body.parse request)
  in
  let response_text = Yojson.Safe.to_string response in
  Alcotest.(check bool) "invalid arguments are rejected at admission" true
    (String_util.contains_substring response_text "arguments must be an object");
  Alcotest.(check (float 0.0001)) "admission error records duration count"
    1.0
    (Masc.Otel_metric_store.metric_value_or_zero (metric_name ^ "_count") ~labels ()
     -. before_count);
  cleanup_dir base_path

let test_handle_request_tools_call_transition_claim_guidance () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let sid = "mcp-transition-claim-guidance" in
  let init_result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:Masc_test_deps.operator_principal
      ~mcp_session_id:sid state
      ~name:"masc_init" ~arguments:(`Assoc [])
  in
  (* masc_init and setup join are not under test here; initialise the workspace
     fixture directly so transition guidance assertions are isolated. *)
  Alcotest.(check bool) "init returns failure (tool pruned)" false (Tool_result.is_success init_result);
  let _ = Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
  let _bound =
    Masc.Workspace.bind_session (Mcp_server.workspace_config state) ~agent_name:"codex" ~capabilities:[] ()
  in
  ignore
    (Masc_test_deps.add_task (Mcp_server.workspace_config state) ~title:"transition-claim"
       ~priority:2 ~description:"");
  let config = Mcp_server.workspace_config state in
  let base = Unix.realpath config.base_path in
  let workspace path =
    `Assoc ["base_path", `String path; "masc_root", `String (Unix.realpath (Masc.Workspace.masc_dir config))]
  in
  let call ?(stateless = false) id path action =
    let meta =
      if stateless then
        ["_meta", `Assoc [
          Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28";
          Mcp_transport_protocol.client_capabilities_meta_key, `Assoc [];
        ]]
      else []
    in
    let request =
      Yojson.Safe.to_string
        (`Assoc [
          "jsonrpc", `String "2.0";
          "id", `Int id;
          "method", `String "tools/call";
          "params", `Assoc (meta @ [
            "name", `String "masc_transition";
            "arguments", `Assoc [
              "_agent_name", `String "codex";
              "task_id", `String "task-001";
              "action", `String action;
              "expected_workspace", workspace path;
            ];
          ]);
        ])
    in
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw
      ~mcp_session_id:sid state (Mcp_request_body.parse request)
  in
  let receipt response =
    let open Yojson.Safe.Util in
    `Assoc (result_fields_exn response)
    |> member "_meta" |> member Masc.Mcp_server.tool_call_meta_key
    |> member "metadata" |> member "task_transition"
  in
  let check_outcome response action noop =
    let open Yojson.Safe.Util in
    let result = receipt response in
    Alcotest.(check string) "task" "task-001" (member "task_id" result |> to_string);
    Alcotest.(check string) "action" action (member "action" result |> to_string);
    Alcotest.(check bool) "no-op" noop (member "noop" result |> to_bool);
    Alcotest.(check bool) "checked workspace" true
      (Yojson.Safe.equal (workspace base) (member "workspace" result))
  in
  let version () = (Masc.Workspace.read_backlog config).version in
  let before = version () in
  let refused = call 112 (base ^ "-other") "claim" in
  Alcotest.(check bool) "workspace mismatch rejected" true
    (List.assoc_opt "isError" (result_fields_exn refused) = Some (`Bool true));
  Alcotest.(check int) "refusal did not change backlog" before (version ());
  let response = call 114 base "claim" in
  check_outcome response "claim" false;
  Alcotest.(check bool) "backlog advanced" true (version () > before);
  let steps = workflow_next_step_names response in
  Alcotest.(check (option string)) "claim binds current_task" (Some "task-001")
    (Masc.Task.Planning_eio.get_current_task (Mcp_server.workspace_config state)
       ~agent_name:(Masc.Workspace.resolve_agent_name (Mcp_server.workspace_config state) "codex"));
  Alcotest.(check bool) "claim guidance omits plan_set_task" false
    (List.mem "masc_plan_set_task" steps);
  let claimed = version () in
  let release id noop =
    let open Yojson.Safe.Util in
    let response = call ~stateless:true id base "release" in
    check_outcome response "release" noop;
    let result = `Assoc (result_fields_exn response) in
    let text = result |> member "content" |> index 0 |> member "text" |> to_string in
    Alcotest.(check bool) "a human-readable transition" true (String.trim text <> "");
    Alcotest.(check string) "stateless content agrees with the structured answer"
      text (structured_content_exn response |> to_string);
    Alcotest.(check string) "completed call" "ok"
      (`Assoc (result_envelope_exn response) |> member "status" |> to_string)
  in
  release 115 false;
  let released = version () in
  Alcotest.(check bool) "first release advanced backlog" true (released > claimed);
  release 116 true;
  Alcotest.(check int) "repeat release wrote nothing" released (version ());
  cleanup_dir base_path

let test_handle_request_tools_call_transition_claim_requires_action () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let sid = "mcp-deprecated-claim-alias" in
  let _ = Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
  let _bound =
    Masc.Workspace.bind_session (Mcp_server.workspace_config state) ~agent_name:"codex" ~capabilities:[] ()
  in
  ignore
    (Masc_test_deps.add_task (Mcp_server.workspace_config state) ~title:"deprecated-claim"
       ~priority:2 ~description:"");
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 116);
          ("method", `String "tools/call");
          ( "params",
            `Assoc
              [
                ("name", `String "masc_transition");
                ( "arguments",
                  `Assoc
                    [
                      ("task_id", `String "task-001");
                    ] );
              ] );
        ])
  in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~mcp_session_id:sid state (Mcp_request_body.parse request)
  in
  let response_text = Yojson.Safe.to_string response in
  Alcotest.(check bool) "missing action rejected" true
    (String_util.contains_substring response_text "action"
     && String_util.contains_substring response_text "MISSING");
  cleanup_dir base_path

let test_handle_request_tools_call_operator_profile_rejects_non_operator () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 13);
    ("method", `String "tools/call");
    ("params", `Assoc [
      ("name", `String "masc_status");
      ("arguments", `Assoc []);
    ]);
  ]) in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~profile:Mcp_eio.Operator_remote state (Mcp_request_body.parse request)
  in
  (match response with
   | `Assoc fields ->
       (match List.assoc_opt "error" fields with
        | Some (`Assoc error_fields) ->
            Alcotest.(check bool) "method not available" true
              (match List.assoc_opt "message" error_fields with
               | Some (`String msg) ->
                   String_util.contains_substring msg "not available on this MCP endpoint"
               | _ -> false)
        | _ -> Alcotest.fail "error missing")
   | _ -> Alcotest.fail "response not an object");
  cleanup_dir base_path

let test_handle_request_tools_list_rejects_nonstandard_names_filter () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 120);
    ("method", `String "tools/list");
    ("params", `Assoc [
      ("names", `List [ `String "masc_messages"; `String "masc_status" ]);
    ]);
  ]) in
  let response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request)
  in
  let tools = tools_from_response response in
  let names =
    tools
    |> List.filter_map (function
         | `Assoc fields -> List.assoc_opt "name" fields
         | _ -> None)
    |> List.filter_map (function `String s -> Some s | _ -> None)
  in
  Alcotest.(check (list string)) "requested tools only"
    [ "masc_messages"; "masc_status" ] names;
  cleanup_dir base_path

let test_handle_request_tools_list_include_hidden_metadata () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let tools = tools_list_all ~clock ~sw state in
  let status_tool = find_tool_exn tools "masc_status" in
  Alcotest.(check bool) "standard tools expose title" true
    (tool_string_field status_tool "title" <> "");
  Alcotest.(check bool) "standard tools carry no derived icon" true
    (Yojson.Safe.Util.member "icons" status_tool = `Null);
  Alcotest.(check bool) "standard tools expose annotations" true
    (Yojson.Safe.Util.member "annotations" status_tool <> `Null);
  Alcotest.(check bool) "standard tools do not advertise outputSchema prematurely"
    true
    (Yojson.Safe.Util.member "outputSchema" status_tool = `Null);
  (* Catalog facts are this server's own, so they live under its [_meta] key
     rather than beside the fields [Tool] defines. *)
  let status_catalog =
    status_tool
    |> Yojson.Safe.Util.member "_meta"
    |> Yojson.Safe.Util.member Masc.Mcp_server.tool_catalog_meta_key
  in
  Alcotest.(check bool) "catalog metadata is not a top-level tool field" true
    (Yojson.Safe.Util.member "visibility" status_tool = `Null);
  Alcotest.(check bool) "visibility metadata exposed" true
    (Yojson.Safe.Util.member "visibility" status_catalog <> `Null);
  Alcotest.(check bool) "implementation status exposed" true
    (Yojson.Safe.Util.member "implementationStatus" status_catalog <> `Null);
  Alcotest.(check bool) "removed ghost tool absent" false
    (List.exists
       (function
         | `Assoc fields -> List.assoc_opt "name" fields = Some (`String "masc_post_create")
         | _ -> false)
       tools);

  cleanup_dir base_path

let _test_handle_request_tools_list_hides_internal_tool_by_default () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let tools = tools_list_all ~clock ~sw state in
  Alcotest.(check bool) "internal tool hidden from public surface" false
    (List.exists
       (function
         | `Assoc fields -> (
             match List.assoc_opt "name" fields with
             | Some (`String "tool_search_files") -> true
             | _ -> false)
         | _ -> false)
       tools);
  cleanup_dir base_path

let test_handle_request_tools_list_include_usage_metadata () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let config = Masc.Mcp_server.workspace_config state in
  let store = Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace_utils.dated_store_root config) Dated_jsonl.Store.Root.Telemetry) in
  let tool_name = "masc_status" in
  let previous_call success =
    Dated_jsonl.append store
      (`Assoc [ "timestamp", `Float (Time_compat.now ());
                "event", `List [ `String "Tool_called"; `Assoc
                  [ "tool_name", `String tool_name; "success", `Bool success; "duration_ms", `Int 2 ] ] ])
  in
  previous_call true;
  previous_call false;
  Masc.Telemetry_eio.track_tool_called config ~tool_name ~duration_ms:1
    ~disposition:Tool_measurement.Deferred ();
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 121);
    ("method", `String "tools/list");
    ("params", `Assoc [ ("include_usage", `Bool true) ]);
  ]) in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let result_fields = result_fields_exn response in
  let result_usage =
    `Assoc result_fields
    |> Yojson.Safe.Util.member "_meta"
    |> Yojson.Safe.Util.member Masc.Mcp_server.tool_usage_meta_key
  in
  Alcotest.(check bool) "usage counters are not result members" true
    (not (List.mem_assoc "usageTotalCalls" result_fields));
  let field key = Yojson.Safe.Util.member key result_usage in
  Alcotest.(check bool) "not a complete observation" false
    (Yojson.Safe.Util.to_bool (field "usageTelemetryAvailable"));
  Alcotest.(check string) "coverage reaches tools/list" "partial"
    (Yojson.Safe.Util.to_string (field "usageCoverage"));
  Alcotest.(check int) "unreadable rows are counted" 2
    (Yojson.Safe.Util.to_int (field "usageSkippedRows"));
  Alcotest.(check int) "new call is counted once" 1
    (Yojson.Safe.Util.to_int (field "usageTotalCalls"));
  let first_tool =
    match tools_from_response response with
    | tool :: _ -> tool
    | [] -> Alcotest.fail "tools list empty"
  in
  let first_tool_usage =
    first_tool
    |> Yojson.Safe.Util.member "_meta"
    |> Yojson.Safe.Util.member Masc.Mcp_server.tool_usage_meta_key
  in
  Alcotest.(check string) "the tool marks its counts as partial too" "partial"
    Yojson.Safe.Util.(first_tool_usage |> member "usageCoverage" |> to_string);
  Alcotest.(check bool) "per-tool usage count exposed" true
    (Yojson.Safe.Util.member "usageCount" first_tool_usage <> `Null);
  (* Present-but-null when the tool was never called, so this asserts the key
     rather than the value. *)
  Alcotest.(check bool) "per-tool last-used field present" true
    (match first_tool_usage with
     | `Assoc fields -> List.mem_assoc "usageLastUsedAt" fields
     | _ -> false);
  cleanup_dir base_path

let test_tools_list_resolves_execution_receipts () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let config = Masc.Mcp_server.workspace_config state in
  let observe () =
    let request = {|{"jsonrpc":"2.0","id":41,"method":"tools/list","params":{"include_usage":true}}|} in
    let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal
      ~clock ~sw state (Mcp_request_body.parse request) in
    let meta json = Yojson.Safe.Util.(json |> member "_meta"
      |> member Masc.Mcp_server.tool_usage_meta_key) in
    let first = match tools_from_response response with
      | tool :: _ -> tool
      | [] -> Alcotest.fail "empty tools list"
    in
    Yojson.Safe.Util.(first |> member "name" |> to_string),
    meta (`Assoc (result_fields_exn response)), meta first
  in
  let name, _, _ = observe () in
  let emit ?(agent_id="keeper-a") ?(tool_name=name) ?execution_id disposition =
    Masc.Telemetry_eio.track_tool_called config ~tool_name ~duration_ms:1
      ~agent_id ?execution_id ~disposition ()
  in
  let counts ~coverage ~total ~conflicts ~unattributed expected =
    let actual, all, tool = observe () in
    Alcotest.(check string) "same first tool" name actual;
    let number json key = Yojson.Safe.Util.(json |> member key |> to_int) in
    Alcotest.(check string) "global coverage" coverage
      Yojson.Safe.Util.(all |> member "usageCoverage" |> to_string);
    Alcotest.(check bool) "availability tracks gaps" (coverage = "complete")
      Yojson.Safe.Util.(all |> member "usageTelemetryAvailable" |> to_bool);
    Alcotest.(check (list int)) "total, conflicts, unattributed"
      [total; conflicts; unattributed]
      (List.map (number all) ["usageTotalCalls"; "usageConflictingExecutions"; "usageUnattributedCalls"]);
    Alcotest.(check (list int)) "calls, completed, deferred, failed, unknown" expected
      (List.map (number tool)
        ["usageCount"; "usageSuccessCount"; "usageDeferredCount"; "usageFailureCount"; "usageUnknownCount"])
  in
  emit ~execution_id:"done" Completed;
  emit ~execution_id:"later" Deferred;
  emit ~execution_id:"error" Failed;
  counts ~coverage:"complete" ~total:3 ~conflicts:0 ~unattributed:0 [3;1;1;1;0];
  emit ~execution_id:"later" Completed;
  emit ~execution_id:"done" Completed;
  emit ~execution_id:"later" Deferred;
  counts ~coverage:"complete" ~total:3 ~conflicts:0 ~unattributed:0 [3;2;0;1;0];
  emit ~agent_id:"keeper-b" ~execution_id:"done" Failed;
  emit Deferred;
  emit Deferred;
  counts ~coverage:"complete" ~total:6 ~conflicts:0 ~unattributed:0 [6;2;2;2;0];
  emit ~execution_id:"error" Completed;
  emit ~execution_id:"error" Failed;
  counts ~coverage:"partial" ~total:6 ~conflicts:1 ~unattributed:0 [6;2;2;1;1];
  emit ~execution_id:"later" ~tool_name:(name ^ "_other") Completed;
  emit ~execution_id:"later" Completed;
  counts ~coverage:"partial" ~total:6 ~conflicts:2 ~unattributed:1 [5;1;2;1;1];
  emit ~execution_id:"  " Completed;
  let _, all, _ = observe () in
  Alcotest.(check int) "blank IDs are damaged records" 1
    Yojson.Safe.Util.(all |> member "usageSkippedRows" |> to_int);
  let open Masc.Telemetry_eio in
  let calls = List.filter (fun record ->
    match record.event with
    | Tool_called _ -> true
    | Task_completed _ | Task_started _ | Agent_session_bound _ | Error_occurred _ -> false)
    (read_all_events config) in
  Alcotest.(check int) "all readable receipts remain in the raw log" 13 (List.length calls)
;;

let test_execute_tool_explicit_agent_name_not_overridden () =
  let base_path = temp_dir () in
  let config = Masc.Workspace.default_config base_path in
  let identity =
    test_agent_identity
      ~uuid:"explicit-agent-identity-test"
      ~session_key:"explicit-agent-session"
  in
  let resolve arguments =
    Masc.Mcp_server_eio_caller_identity.resolve ~config
      ~tool_name:"masc_bind" ~arguments ~identity
      ~cached_resolved_agent:(Some ("cached-stale-nickname", false))
      ~bearer:Masc_test_deps.operator_principal
      ~direct_call_authority:Masc.Mcp_server_eio_caller_identity.Catalog_policy
      ~workspace_initialized:(fun () -> false)
      ~log_mcp_exn:(fun ~label:_ _ -> ())
  in
  let codex =
    resolve (`Assoc [ ("agent_name", `String "codex") ])
  in
  Alcotest.(check string)
    "tool-domain agent_name does not override cached caller"
    "cached-stale-nickname" codex.agent_name;
  let gemini =
    resolve (`Assoc [ ("_agent_name", `String "gemini"); ("agent_name", `String "codex") ])
  in
  Alcotest.(check string)
    "internal _agent_name is caller over tool-domain agent_name"
    "gemini" gemini.agent_name;
  let cached = resolve (`Assoc []) in
  Alcotest.(check string)
    "cached session identity wins over generated fallback"
    "cached-stale-nickname"
    cached.agent_name;

  cleanup_dir base_path

let test_execute_tool_domain_agent_name_does_not_reuse_joined_nickname () =
  let base_path = temp_dir () in
  let config = Masc.Workspace.default_config base_path in
  let _ = Masc.Workspace.init config ~agent_name:None in
  let _ = Masc.Workspace.bind_session config ~agent_name:"alpha-agent" ~capabilities:[] () in
  let joined_nickname = Masc.Workspace.resolve_agent_name config "alpha-agent" in
  let identity =
    test_agent_identity
      ~uuid:"explicit-alias-reuse-test"
      ~session_key:"explicit-alias-session"
  in
  let resolved =
    Masc.Mcp_server_eio_caller_identity.resolve ~config
      ~tool_name:"masc_transition"
      ~arguments:(`Assoc [ ("agent_name", `String "alpha-agent") ])
      ~identity ~cached_resolved_agent:None
      ~bearer:Masc_test_deps.operator_principal
      ~direct_call_authority:Masc.Mcp_server_eio_caller_identity.Catalog_policy
      ~workspace_initialized:(fun () -> true)
      ~log_mcp_exn:(fun ~label:_ _ -> ())
  in
  Alcotest.(check string)
    "tool-domain agent_name does not name the caller; the credential owner does"
    "test-operator" resolved.agent_name;
  Alcotest.(check bool) "joined nickname differs from the caller" true
    (not (String.equal joined_nickname resolved.agent_name));

  cleanup_dir base_path

let test_execute_tool_generated_agent_name_uses_the_credential_identity () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in

  let status_result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "stable-admin") state
      ~name:"masc_auth_status"
      ~arguments:(`Assoc [("agent_name", `String "dashboard-eager-manta")])
  in
  (* masc_auth_status tool pruned from registry; dispatch should fail. *)
  Alcotest.(check bool) "auth status fails (tool pruned)" false (Tool_result.is_success status_result);

  cleanup_dir base_path

let test_execute_tool_internal_agent_name_is_caller_identity () =
  let resolve args =
    Masc.Mcp_server_eio_caller_identity.caller_agent_name_from_arguments
      args
  in
  Alcotest.(check (option string))
    "_agent_name is caller over tool-domain agent_name"
    (Some "stable-admin")
    (resolve
       (`Assoc
         [
           ("_agent_name", `String "stable-admin");
           ("agent_name", `String "claude");
         ]));
  Alcotest.(check (option string))
    "agent_name is not caller fallback"
    None
    (resolve (`Assoc [ ("agent_name", `String "claude") ]));
  Alcotest.(check (option string))
    "unknown internal marker does not fall back to agent_name"
    None
    (resolve
       (`Assoc
         [
           ("_agent_name", `String "unknown");
           ("agent_name", `String "claude");
         ]))

let check_task_still_todo config task_id =
  match
    Masc.Workspace.get_tasks_raw config
    |> List.find_opt (fun (task : Masc_domain.task) -> task.id = task_id)
  with
  | Some { Masc_domain.task_status = Masc_domain.Todo; _ } -> ()
  | Some task ->
      Alcotest.failf "expected %s to remain todo, got %s" task_id
        (Masc_domain.task_status_to_string task.task_status)
  | None -> Alcotest.failf "expected task %s to exist" task_id

let check_rejected_without_mutation ~tool_name ok msg =
  Alcotest.(check bool) (tool_name ^ " rejected before mutation") false ok;
  Alcotest.(check bool) (tool_name ^ " reports rejection detail") true
    (String.trim msg <> "")

let test_execute_tool_explicit_generated_alias_claim_next_not_rewritten_by_credential () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
  ignore (Masc.Workspace.bind_session (Mcp_server.workspace_config state) ~agent_name:"stable-admin" ~capabilities:[] ());
  ignore
    (Masc_test_deps.add_task (Mcp_server.workspace_config state) ~title:"explicit-alias-claim-next"
       ~priority:2 ~description:"");
  let result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "stable-admin") state
      ~name:"keeper_task_claim"
      ~arguments:(`Assoc [ ("_agent_name", `String "dashboard-eager-manta") ])
  in
  check_rejected_without_mutation ~tool_name:"keeper_task_claim"
    (Tool_result.is_success result) ((Tool_result.message result));
  check_task_still_todo (Mcp_server.workspace_config state) "task-001";
  cleanup_dir base_path

let test_execute_tool_hyphenated_generated_alias_claim_next_rejected_without_mutation
    () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
  ignore
    (Masc_test_deps.add_task (Mcp_server.workspace_config state) ~title:"hyphenated-generated-alias-claim-next"
       ~priority:2 ~description:"");
  let result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~mcp_session_id:"sid-hyphenated-generated-alias"
      ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "mu-king") state
      ~name:"keeper_task_claim"
      ~arguments:(`Assoc [ ("_agent_name", `String "mu-king-warm-heron") ])
  in
  Alcotest.(check bool) "claim_next rejected by public MCP path" false
    (Tool_result.is_success result);
  Alcotest.(check bool) "claim_next points to in-process task handler" true
    (String_util.contains_substring
       (Tool_result.message result)
       "keeper in-process task handler");
  check_task_still_todo (Mcp_server.workspace_config state) "task-001";
  Alcotest.(check (option string)) "current task remains unset after rejection" None
    (Masc.Task.Planning_eio.get_current_task (Mcp_server.workspace_config state)
       ~agent_name:"mu-king");
  cleanup_dir base_path

(* A tool this endpoint cannot run answers its routing refusal whether or not
   the arguments are valid: the answer is not an argument refusal. The
   argument here has the wrong JSON type for its declared schema. *)
let check_routing_refusal_for_ill_typed_arguments ~tool_name ~arguments
    ~refusal_fragment =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
  let result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "mu-king") state
      ~name:tool_name ~arguments
  in
  Alcotest.(check bool) (tool_name ^ " is refused") false
    (Tool_result.is_success result);
  Alcotest.(check bool) (tool_name ^ " answers the routing refusal") true
    (String_util.contains_substring (Tool_result.message result) refusal_fragment);
  cleanup_dir base_path

let test_execute_tool_keeper_task_routing_refusal_before_arguments () =
  check_routing_refusal_for_ill_typed_arguments
    ~tool_name:"keeper_task_cancel"
    ~arguments:(`Assoc [ ("task_id", `Int 5) ])
    ~refusal_fragment:"keeper in-process task handler"

let test_execute_tool_code_query_routing_refusal_before_arguments () =
  check_routing_refusal_for_ill_typed_arguments
    ~tool_name:"keeper_code_query"
    ~arguments:(`Assoc [ ("question", `Int 5) ])
    ~refusal_fragment:"a language server belongs to the turn's pool"

let test_execute_tool_add_task_with_admin_credential_without_join () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
  let result =
    Mcp_eio.execute_tool_eio ~sw ~clock
      ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "stable-admin") state
      ~name:"masc_add_task"
      ~arguments:
        (`Assoc
          [
            ("title", `String "admin add without join");
            ("priority", `Int 2);
            ("description", `String "");
          ])
  in
  Alcotest.(check bool) "add_task succeeds" true (Tool_result.is_success result);
  Alcotest.(check bool) "response mentions added task" true
    (String_util.contains_substring ((Tool_result.message result)) "Added task-001");
  let task =
    match Masc.Workspace.get_tasks_raw (Mcp_server.workspace_config state) with
    | [ task ] -> task
    | tasks ->
        Alcotest.failf "expected exactly one task, found %d" (List.length tasks)
  in
  Alcotest.(check (option string)) "created_by set from the credential owner"
    (Some "stable-admin") task.created_by;
  Alcotest.(check string) "task remains todo" "todo"
    (Masc_domain.task_status_to_string task.task_status);
  cleanup_dir base_path

let test_execute_tool_without_mcp_session_names_the_credential_owner () =
  let base_path = temp_dir () in
  let config = Masc.Workspace.default_config base_path in
  let identity =
    test_agent_identity
      ~uuid:"generated-identity-no-session-test"
      ~session_key:"nosess00"
  in
  let result =
    Masc.Mcp_server_eio_caller_identity.resolve ~config
      ~tool_name:"masc_broadcast"
      ~arguments:(`Assoc [ ("content", `String "generated identity check") ])
      ~identity ~cached_resolved_agent:None
      ~bearer:Masc_test_deps.operator_principal
      ~direct_call_authority:Masc.Mcp_server_eio_caller_identity.Catalog_policy
      ~workspace_initialized:(fun () -> true)
      ~log_mcp_exn:(fun ~label:_ _ -> ())
  in
  Alcotest.(check string)
    "the admitted credential's owner names an unnamed caller"
    "test-operator"
    result.agent_name;

  cleanup_dir base_path

let test_broadcast_records_external_credential_origin () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let config = Mcp_server.workspace_config state in
    ignore (Masc.Workspace.init config ~agent_name:None);
    let agent_name = "test-keeper-agent" in
    let content = "broadcast from a credential holder" in
    let stream = ref [] in
    Mcp_server.set_sse_callback state (fun ~about:_ event -> stream := event :: !stream);
    let result =
      Mcp_eio.execute_tool_eio ~sw ~clock
        ~bearer:(Masc_test_deps.gate_principal agent_name) state
        ~name:"masc_broadcast"
        ~arguments:(`Assoc [ "agent_name", `String agent_name; "content", `String content ])
    in
    (match result with
     | Tool_result.Completed _ -> ()
     | Tool_result.Deferred _ | Tool_result.Failed _ ->
       Alcotest.fail (Tool_result.message result));
    Alcotest.(check bool) "public notice receipt" true
      (Yojson.Safe.Util.member "workspace_only" (Tool_result.data result) = `Bool true);
    let public_events =
      List.filter (fun event ->
        let open Yojson.Safe.Util in
        member "type" event = `String "masc/broadcast"
        && member "content" event = `String content
        && member "workspace_only" event = `Bool true) !stream
    in
    Alcotest.(check int) "same notice on the public stream" 1 (List.length public_events);
    Alcotest.(check (list string)) "the caller is listed" [ agent_name ]
      (Masc.Caller_activity.to_yojson state.Mcp_server.callers
       |> Yojson.Safe.Util.to_list
       |> List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string)));
    match Masc.Workspace.get_messages_matching config ~since_seq:0 ~limit:2
      ~keep:(fun message -> String.equal message.content content) with
    | [ message ] ->
      Alcotest.(check string) "same authenticated name" agent_name message.from_agent;
      Alcotest.(check bool) "the public record retains the destination" true message.workspace_only;
      Alcotest.(check bool) "only runtime admission establishes Keeper speech" true
        (message.sender_origin = Some Masc_domain.External_request)
    | _ -> Alcotest.fail "expected one committed workspace broadcast")

(* On the Managed_agent profile a projection is checked against its declared
   schema, which does not know the caller marker the door writes. The call
   still runs, under the name the door wrote: a heartbeat without arguments
   or with empty ones, and a broadcast from a second credential on an MCP
   session a first one opened (RFC keeper-events-reach-their-readers D7). *)
let test_managed_projection_runs_under_the_doors_name () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let config = Mcp_server.workspace_config state in
    ignore (Masc.Workspace.init config ~agent_name:None);
    let sid = "mcp-managed-door-name" in
    (* The body the HTTP door forwards for [caller]. *)
    let call ~caller ~id params =
      let body =
        Masc.Mcp_actor_injection.inject_agent_name_into_body ~agent_name:caller
          (Mcp_request_body.Json
             (`Assoc
                 [ "jsonrpc", `String "2.0"
                 ; "id", `Int id
                 ; "method", `String "tools/call"
                 ; "params", `Assoc params
                 ]))
      in
      Mcp_eio.handle_request ~sender:(Masc_test_deps.gate_principal caller) ~clock ~sw
        ~profile:Mcp_eio.Managed_agent ~mcp_session_id:sid state body
    in
    let runs label response =
      Alcotest.(check bool) (label ^ ": " ^ Yojson.Safe.to_string response) true
        (Yojson.Safe.Util.member "error" response = `Null)
    in
    runs "a heartbeat without arguments runs"
      (call ~caller:"worker-7" ~id:1 [ "name", `String "masc_heartbeat" ]);
    runs "a heartbeat with empty arguments runs"
      (call ~caller:"worker-7" ~id:2
         [ "name", `String "masc_heartbeat"; "arguments", `Assoc [] ]);
    let content = "a broadcast on a session another credential opened" in
    runs "a broadcast runs"
      (call ~caller:"worker-8" ~id:3
         [ "name", `String "masc_broadcast"
         ; "arguments", `Assoc [ "content", `String content ]
         ]);
    match
      Masc.Workspace.get_messages_matching config ~since_seq:0 ~limit:2
        ~keep:(fun message -> String.equal message.content content)
    with
    | [ message ] ->
      Alcotest.(check string) "the broadcast is the second credential's" "worker-8"
        message.from_agent
    | messages -> Alcotest.failf "expected one broadcast, got %d" (List.length messages))

(* A blank [_agent_name] names no one. Read as a supplied name, it became the
   resolved caller; the Board check trimmed it to nothing and kept the author
   the caller wrote. The identity here is built from the arguments the way the
   call path builds it. *)
let test_blank_agent_name_does_not_keep_a_written_author () =
  let base_path = temp_dir () in
  let config = Masc.Workspace.default_config base_path in
  let arguments =
    `Assoc
      [ ("_session_key", `String "blank001")
      ; ("_agent_name", `String "  ")
      ; ("author", `String "delta")
      ]
  in
  let identity = Masc.Client_identity.from_mcp_params arguments in
  let result =
    Masc.Mcp_server_eio_caller_identity.resolve ~config
      ~tool_name:"masc_board_post" ~arguments
      ~identity ~cached_resolved_agent:None
      ~bearer:Masc_test_deps.operator_principal
      ~direct_call_authority:Masc.Mcp_server_eio_caller_identity.Catalog_policy
      ~workspace_initialized:(fun () -> true)
      ~log_mcp_exn:(fun ~label:_ _ -> ())
  in
  Alcotest.(check string) "the credential owner is the caller" "test-operator"
    result.agent_name;
  let bound =
    Masc.Mcp_tool_runtime_board.enforce_caller_identity ~tool:"masc_board_post"
      ~field:"author" ~agent_name:result.agent_name arguments
  in
  Alcotest.(check string) "the author is the caller, not the written name"
    "test-operator"
    (json_string_field_exn "bound arguments" bound "author");
  cleanup_dir base_path

let test_handle_request_invalid_json () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in

  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse "not valid json {{{") in

  (match response with
   | `Assoc fields ->
       Alcotest.(check bool) "has error" true (List.mem_assoc "error" fields)
   | _ -> Alcotest.fail "response not an object");

  cleanup_dir base_path

(* masc_cache_get structured content test removed: cache tools retired from MCP surface (#3640) *)
let test_handle_request_tools_call_board_post_structured_content () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  (* board_dispatch auto-inits the board backend by forking under the
     global Eio_context switch. Publish the local sw so the forked fiber
     doesn't land on a finished switch from a prior test case. *)
  Eio_context.set_switch sw;

  let base_path = temp_dir () in
  reset_board_test_globals ();
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 117);
    ("method", `String "tools/call");
    ("params", `Assoc [
      ("name", `String "masc_board_post");
      ("arguments", `Assoc [
        ("_agent_name", `String "tester");
        ("content", `String "hello board");
        ("author", `String "tester");
      ]);
    ]);
  ]) in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let structured = structured_content_exn response in
  Alcotest.(check bool) "the answer leaves out the text it was sent" true
    Yojson.Safe.Util.(structured |> member "body" = `Null);
  Alcotest.(check bool) "the answer names the post" true
    (match Yojson.Safe.Util.member "id" structured with
     | `String post_id -> not (String.equal post_id "")
     | _ -> false);
  Alcotest.(check bool) "legacy content field stays absent" true
    Yojson.Safe.Util.(structured |> member "content" = `Null);
  Alcotest.(check string) "board author" "tester"
    Yojson.Safe.Util.(structured |> member "author" |> to_string);
  reset_board_test_globals ();
  cleanup_dir base_path

let test_handle_request_tools_call_logs_structured_mcp_details () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;

  let baseline = latest_log_seq () in
  let base_path = temp_dir () in
  let request_id = "1201" in
  Fun.protect
    ~finally:(fun () ->
      reset_board_test_globals ();
      cleanup_dir base_path)
    (fun () ->
      reset_board_test_globals ();
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
      let request =
        Yojson.Safe.to_string
          (`Assoc
            [
              ("jsonrpc", `String "2.0");
              ("id", `Int 1201);
              ("method", `String "tools/call");
              ( "params",
                `Assoc
                  [
                    ("name", `String "masc_board_post");
                    ( "arguments",
                      `Assoc
                        [
                          ("content", `String "log details parity");
                          ("author", `String "tester");
                        ] );
                  ] );
            ])
      in
      let response =
        Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~mcp_session_id:"session-log" state
          (Mcp_request_body.parse request)
      in
      ignore (result_fields_exn response);
      let entries =
        Masc_log.Ring.recent ~limit:20 ~module_filter:"MCP"
          ~since_seq:baseline ~order:`Oldest_first ()
      in
      let started =
        find_mcp_tool_log_exn ~phase:"started" ~tool_name:"masc_board_post"
          ~request_id entries
      in
      let result =
        find_mcp_tool_log_exn ~phase:"result" ~tool_name:"masc_board_post"
          ~request_id entries
      in
      let completed =
        find_mcp_tool_log_exn ~phase:"completed" ~tool_name:"masc_board_post"
          ~request_id entries
      in
      let check_common label (entry : Masc_log.Ring.entry) =
        let details = entry.details in
        Alcotest.(check string) (label ^ " event_family") "tool_call"
          (json_string_field_exn label details "event_family");
        Alcotest.(check string) (label ^ " session") "session-log"
          (json_string_field_exn label details "session_id")
      in
      check_common "started" started;
      check_common "result" result;
      check_common "completed" completed;
      Alcotest.(check string) "completed outcome" "ok"
        (json_string_field_exn "completed" completed.details "outcome");
      Alcotest.(check string) "completed phase observes the protocol" "protocol"
        (json_string_field_exn "completed" completed.details "outcome_scope");
      Alcotest.(check string) "result phase observes the tool" "completed"
        (json_string_field_exn "result" result.details "disposition");
      Alcotest.(check string) "result outcome" "ok"
        (json_string_field_exn "result" result.details "outcome"))

let test_handle_request_tools_call_records_keeper_usage_for_public_mcp () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      cleanup_dir base_path)
    (fun () ->
      let keeper_name = "alpha" in
      let keeper_meta =
        make_keeper_meta keeper_name
      in
      ignore
        (Keeper_registry.For_testing.register ~base_path keeper_name
           keeper_meta);
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
      let request =
        Yojson.Safe.to_string
          (`Assoc
            [
              ("jsonrpc", `String "2.0");
              ("id", `Int 119);
              ("method", `String "tools/call");
              ( "params",
                `Assoc
                  [
                    ("name", `String "masc_status");
                    ( "arguments",
                      `Assoc
                        [ ("_agent_name", `String keeper_name) ] );
                  ] );
            ])
      in
      let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
      ignore (result_fields_exn response);
      match List.assoc_opt "masc_status" (Keeper_registry.tool_usage_of ~base_path keeper_name) with
      | Some entry ->
          Alcotest.(check int) "tool count" 1 entry.count;
          Alcotest.(check int) "tool successes" 1 entry.successes;
          Alcotest.(check int) "tool deferred" 0 entry.deferred;
          Alcotest.(check int) "tool failures" 0 entry.failures;
          Masc.Keeper_registry_tool_usage_persistence.flush ~base_path keeper_name;
          let persisted =
            Yojson.Safe.from_file
              (Filename.concat base_path ".masc/keepers/tool_usage/alpha.json")
          in
          let open Yojson.Safe.Util in
          Alcotest.(check int) "persisted schema version" 2
            (persisted |> member "schema_version" |> to_int);
          Alcotest.(check string) "persisted tool name" "masc_status"
            (persisted |> member "tools" |> index 0 |> member "tool" |> to_string);
          Alcotest.(check int) "persisted deferred count" 0
            (persisted |> member "tools" |> index 0 |> member "deferred" |> to_int);
          Keeper_registry.For_testing.unregister ~base_path keeper_name;
          ignore (Keeper_registry.For_testing.register ~base_path keeper_name keeper_meta);
          let registered =
            Keeper_registry.get ~base_path keeper_name
            |> Option.get
          in
          let launch_token =
            match
              Keeper_lifecycle_reservation.acquire
                ~base_path
                ~keeper_name
                ~purpose:Keepalive_launch
            with
            | Ok token -> token
            | Error _ -> Alcotest.fail "failed to reserve keeper launch lifecycle"
          in
          Fun.protect
            ~finally:(fun () ->
              ignore (Keeper_lifecycle_reservation.release launch_token))
            (fun () ->
              (* The ordinary replay is fenced while launch owns the key. The
                 launch path must carry its exact mutation authority instead of
                 silently dropping the persisted counters. *)
              Masc.Keeper_registry_tool_usage_persistence.restore
                ~base_path
                keeper_name;
              Alcotest.(check (list string))
                "unqualified restore is fenced"
                []
                (Keeper_registry.tool_usage_of ~base_path keeper_name
                 |> List.map fst);
              Masc.Keeper_registry_tool_usage_persistence.restore_for_lifecycle
                launch_token
                registered);
          let restored =
            List.assoc_opt
              "masc_status"
              (Keeper_registry.tool_usage_of ~base_path keeper_name)
          in
          Alcotest.(check (option int))
            "current schema restores exact count"
            (Some 1)
            (Option.map (fun restored -> restored.Keeper_types.count) restored);
          let persisted_path =
            Filename.concat base_path ".masc/keepers/tool_usage/alpha.json"
          in
          Fs_compat.save_file
            persisted_path
            (Yojson.Safe.to_string
               (`Assoc
                 [ "keeper", `String keeper_name
                 ; "tools", `List []
                 ])
             ^ "\n");
          Keeper_registry.For_testing.unregister ~base_path keeper_name;
          ignore (Keeper_registry.For_testing.register ~base_path keeper_name keeper_meta);
          Masc.Keeper_registry_tool_usage_persistence.restore ~base_path keeper_name;
          Alcotest.(check (list string))
            "legacy schema is rejected without migration"
            []
            (Keeper_registry.tool_usage_of ~base_path keeper_name
             |> List.map fst)
      | None -> Alcotest.fail "expected keeper tool usage for masc_status")

let test_handle_request_tools_call_blocks_keeper_internal_tool () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 118);
    ("method", `String "tools/call");
    ("params", `Assoc [
      ("name", `String "keeper_lane_status");
      ("arguments", `Assoc []);
    ]);
  ]) in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let result = result_fields_exn response in
  Alcotest.(check bool) "unknown keeper internal tool isError" true
    (match List.assoc_opt "isError" result with
     | Some (`Bool value) -> value
     | _ -> Alcotest.fail "missing isError");
  let msg =
    match List.assoc_opt "content" result with
    | Some (`List (`Assoc fields :: _)) -> (
        match List.assoc_opt "text" fields with
        | Some (`String text) -> text
        | _ -> Alcotest.fail "missing content text")
    | _ -> Alcotest.fail "missing content"
  in
  (* keeper_lane_status is registered but keeper-internal: the endpoint blocks
     it with the typed refusal, not the "Unknown tool" misreport. *)
  Alcotest.(check bool) "names keeper_lane_status" true
    (String_util.contains_substring msg "keeper_lane_status");
  Alcotest.(check bool) "mentions keeper-internal refusal" true
    (String_util.contains_substring msg "keeper-internal");
  Alcotest.(check bool) "mentions endpoint unavailability" true
    (String_util.contains_substring msg "not available on this MCP endpoint");
  cleanup_dir base_path

let tool_names_from_list_response response =
  match response with
  | `Assoc fields -> (
      match List.assoc_opt "result" fields with
      | Some (`Assoc result_fields) -> (
          match List.assoc_opt "tools" result_fields with
          | Some (`List tools) ->
              tools
              |> List.filter_map (function
                   | `Assoc fields -> List.assoc_opt "name" fields
                   | _ -> None)
              |> List.filter_map (function `String s -> Some s | _ -> None)
          | _ -> Alcotest.fail "tools not a list")
      | _ -> Alcotest.fail "result not an object")
  | _ -> Alcotest.fail "response not an object"

(* Lane authority and browser attribution follow the credential [Auth_gate]
   admitted (RFC a-request-reads-its-bearer-once-at-the-door, D5): an Admin
   configures, a Worker whose owner is a Keeper acts as that Keeper, and any
   other caller has no Lane authority. *)
let test_lane_access_follows_the_admitted_credential () =
  let caller ?keeper principal =
    { Masc.Mcp_server_eio_caller_identity.agent_name = principal.Masc.Request_principal.agent_name
    ; agent_name_is_ephemeral = false
    ; bearer = principal
    ; has_explicit_agent_name = true
    ; owner_keeper_identity = Option.map (fun name -> name, None) keeper
    ; mode_gate_error = None
    }
  in
  let access c = Masc.Mcp_server_eio_execute.lane_access_for_caller c in
  let browser c = Masc.Mcp_server_eio_execute.browser_principal_for_caller c in
  let admin = caller (Masc_test_deps.gate_principal ~role:Masc_domain.Admin "operator") in
  let keeper = caller ~keeper:"alpha" (Masc_test_deps.gate_principal "keeper-alpha-agent") in
  let worker = caller (Masc_test_deps.gate_principal "worker") in
  let player = caller ~keeper:"alpha" (Masc_test_deps.gate_principal ~role:Masc_domain.Player "player") in
  Alcotest.(check bool) "an Admin configures" true
    (access admin = Masc.Lane_addon_sources.Operator_configuration);
  Alcotest.(check bool) "a Keeper's Worker credential acts as the Keeper" true
    (access keeper = Masc.Lane_addon_sources.Keeper "alpha");
  Alcotest.(check bool) "a Worker no Keeper owns has no Lane authority" true
    (access worker = Masc.Lane_addon_sources.Unauthenticated);
  Alcotest.(check bool) "a Player has no Lane authority" true
    (access player = Masc.Lane_addon_sources.Unauthenticated);
  Alcotest.(check bool) "the Keeper is the browser actor" true
    (browser keeper = Lane_addon_call_context.Keeper "alpha");
  Alcotest.(check bool) "any other caller is its credential's agent" true
    (browser worker = Lane_addon_call_context.Authenticated_agent "worker")

(* D5: the executor authorizes the role the gate gave. The workspace holds
   nothing about the caller. *)
let test_executor_authorizes_the_admitted_role_without_a_store_read () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Mcp_eio.set_net (Eio.Stdenv.net env);
  Mcp_eio.set_clock (Eio.Stdenv.clock env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
    let state = Mcp_eio.For_testing.create_state ~base_path () in
    let result =
      Mcp_eio.execute_tool_eio ~sw ~clock
        ~bearer:(Masc_test_deps.gate_principal "gate-worker") state ~name:"masc_tool_help"
        ~arguments:
          (`Assoc [ "_agent_name", `String "gate-worker"; "tool_name", `String "masc_status" ])
    in
    Alcotest.(check bool)
      ("the admitted role answers: " ^ Tool_result.message result)
      true (Tool_result.is_success result))

let test_handle_request_tools_list_hides_keeper_internal_tools () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      let request = Yojson.Safe.to_string (`Assoc [
        ("jsonrpc", `String "2.0");
        ("id", `Int 119);
        ("method", `String "tools/list");
        ("params", `Assoc []);
      ]) in
      let response =
        Mcp_eio.handle_request ~clock ~sw
          ~sender:Masc_test_deps.operator_principal state (Mcp_request_body.parse request)
      in
      let names = tool_names_from_list_response response in
      Alcotest.(check bool) "tool_execute is not externally discovered" false
        (List.mem "tool_execute" names))

let test_handle_request_tools_call_rejects_keeper_internal_execute () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      cleanup_dir base_path)
    (fun () ->
      Keeper_registry.For_testing.clear ();
      let keeper_name = "alpha" in
      ignore
        (Keeper_registry.For_testing.register ~base_path keeper_name
           (make_keeper_meta keeper_name));
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      let request = Yojson.Safe.to_string (`Assoc [
        ("jsonrpc", `String "2.0");
        ("id", `Int 120);
        ("method", `String "tools/call");
        ("params", `Assoc [
          ("name", `String "tool_execute");
          ( "arguments",
            `Assoc
              [
                ("_agent_name", `String keeper_name);
                ("argv", `List [ `String "pwd" ]);
              ] );
        ]);
      ]) in
      let response =
        Mcp_eio.handle_request ~clock ~sw
          ~sender:Masc_test_deps.operator_principal state (Mcp_request_body.parse request)
      in
      let result = result_fields_exn response in
      Alcotest.(check bool) "tool_execute is an MCP tool-result error" true
        (match List.assoc_opt "isError" result with
         | Some (`Bool value) -> value
         | _ -> Alcotest.fail "missing isError");
      let msg =
        match List.assoc_opt "content" result with
        | Some (`List (`Assoc fields :: _)) -> (
            match List.assoc_opt "text" fields with
            | Some (`String text) -> text
            | _ -> Alcotest.fail "missing content text")
        | _ -> Alcotest.fail "missing content"
      in
      (* tool_execute is registered (tag registry) but has no executor on the
         MCP endpoint: the rejection is the typed keeper-internal refusal,
         not the "Unknown tool (registry inconsistency)" misreport. *)
      Alcotest.(check bool) "names tool_execute" true
        (String_util.contains_substring msg "tool_execute");
      Alcotest.(check bool) "mentions keeper-internal refusal" true
        (String_util.contains_substring msg "keeper-internal");
      Alcotest.(check bool) "mentions endpoint unavailability" true
        (String_util.contains_substring msg "not available on this MCP endpoint"))

let test_handle_request_batch_rejected () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`List
        [
          `Assoc
            [
              ("jsonrpc", `String "2.0");
              ("id", `Int 1);
              ("method", `String "tools/list");
              ("params", `Assoc []);
            ];
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "batch rejected" (-32600) (error_code_exn response);
  Alcotest.(check bool) "mentions batch unsupported" true
    (String_util.contains_substring (error_message_exn response) "batch requests are not supported");
  cleanup_dir base_path

let test_handle_request_jsonrpc_response_returns_null () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 1);
          ("result", `String "already a response");
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check bool) "response ignored" true (response = `Null);
  cleanup_dir base_path

let test_handle_request_method_not_found () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->

  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in

  let request = Yojson.Safe.to_string (`Assoc [
    ("jsonrpc", `String "2.0");
    ("id", `Int 99);
    ("method", `String "unknown/method");
    ("params", `Assoc []);
  ]) in

  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in

  (match response with
   | `Assoc fields ->
       Alcotest.(check bool) "has error" true (List.mem_assoc "error" fields);
       (match List.assoc_opt "error" fields with
        | Some (`Assoc error_fields) ->
            let code = List.assoc "code" error_fields in
            Alcotest.(check bool) "error code -32601" true (code = `Int (-32601))
        | _ -> Alcotest.fail "error not an object")
   | _ -> Alcotest.fail "response not an object");

  cleanup_dir base_path

let test_handle_request_tools_list_rejects_empty_cursor () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2300);
          ("method", `String "tools/list");
          ("params", `Assoc [ ("cursor", `String "   ") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "invalid params code" (-32602) (error_code_exn response);
  Alcotest.(check string) "empty cursor error"
    "Invalid params: cursor must not be empty"
    (error_message_exn response);
  cleanup_dir base_path

let test_handle_request_tools_list_rejects_tier_field () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2301);
          ("method", `String "tools/list");
          ("params", `Assoc [ ("tier", `String "impossible") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "invalid params code" (-32602) (error_code_exn response);
  Alcotest.(check bool) "unsupported tier error" true
    (String_util.contains_substring (error_message_exn response) "unsupported field(s): tier");
  cleanup_dir base_path

let test_handle_request_resources_list_rejects_unknown_field () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2302);
          ("method", `String "resources/list");
          ("params", `Assoc [ ("page", `Int 2) ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "invalid params code" (-32602) (error_code_exn response);
  Alcotest.(check bool) "unknown field rejected" true
    (String_util.contains_substring (error_message_exn response) "unsupported field");
  cleanup_dir base_path

let test_handle_request_resources_templates_rejects_invalid_cursor () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2303);
          ("method", `String "resources/templates/list");
          ("params", `Assoc [ ("cursor", `String "not-base64") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "invalid params code" (-32602) (error_code_exn response);
  let msg = error_message_exn response in
  Alcotest.(check bool)
    "invalid cursor error preserves contract label" true
    (String_util.contains_substring msg "Invalid params: cursor");
  Alcotest.(check bool)
    "invalid cursor error names received string" true
    (String_util.contains_substring msg "not-base64");
  cleanup_dir base_path

let test_handle_request_prompts_list_rejects_invalid_cursor () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 2304);
          ("method", `String "prompts/list");
          ("params", `Assoc [ ("cursor", `String "bad-cursor") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  Alcotest.(check int) "invalid params code" (-32602) (error_code_exn response);
  let msg = error_message_exn response in
  Alcotest.(check bool)
    "invalid cursor error preserves contract label" true
    (String_util.contains_substring msg "Invalid params: cursor");
  Alcotest.(check bool)
    "invalid cursor error names received string" true
    (String_util.contains_substring msg "bad-cursor");
  cleanup_dir base_path

let test_handle_request_prompts_list_non_empty () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 21);
          ("method", `String "prompts/list");
          ("params", `Assoc []);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let prompts =
    match response with
    | `Assoc fields -> (
        match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) -> (
            match List.assoc_opt "prompts" result_fields with
            | Some (`List prompts) -> prompts
            | _ -> Alcotest.fail "prompts not a list")
        | _ -> Alcotest.fail "result not an object")
    | _ -> Alcotest.fail "response not an object"
  in
  Alcotest.(check bool) "prompt inventory is non-empty" true
    (List.length prompts >= 1);
  cleanup_dir base_path

let test_handle_request_prompts_list_cursor () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let cursor = Base64.encode_string "prompts:1" in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 210);
          ("method", `String "prompts/list");
          ("params", `Assoc [ ("cursor", `String cursor) ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let prompts =
    match response with
    | `Assoc fields -> (
        match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) -> (
            match List.assoc_opt "prompts" result_fields with
            | Some (`List prompts) -> prompts
            | _ -> Alcotest.fail "prompts not a list")
        | _ -> Alcotest.fail "result not an object")
    | _ -> Alcotest.fail "response not an object"
  in
  Alcotest.(check int) "cursor trims first prompt" 0 (List.length prompts);
  cleanup_dir base_path

(* A script that reads the cursor from a file hands it back with the line end.
   Every list opens the same page for it, as tools/list does. *)
let test_handle_request_prompts_list_reads_a_cursor_with_a_line_end () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let page cursor =
    let request =
      Yojson.Safe.to_string
        (`Assoc
          [
            ("jsonrpc", `String "2.0");
            ("id", `Int 211);
            ("method", `String "prompts/list");
            ("params", `Assoc [ ("cursor", `String cursor) ]);
          ])
    in
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request)
    |> Yojson.Safe.Util.member "result"
    |> Yojson.Safe.to_string
  in
  let cursor = Base64.encode_string "prompts:0" in
  Alcotest.(check string) "the same page" (page cursor) (page (cursor ^ "\n"));
  cleanup_dir base_path

let test_handle_request_prompts_get_tool_help () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 22);
          ("method", `String "prompts/get");
          ( "params",
            `Assoc
              [
                ("name", `String "tool_help");
                ("arguments", `Assoc [ ("tool_name", `String "masc_status") ]);
              ] );
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let description, messages =
    match response with
    | `Assoc fields -> (
        match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) -> (
            let description =
              match List.assoc_opt "description" result_fields with
              | Some (`String value) -> value
              | _ -> Alcotest.fail "prompt description missing"
            in
            let messages =
              match List.assoc_opt "messages" result_fields with
              | Some (`List items) -> items
              | _ -> Alcotest.fail "prompt messages missing"
            in
            (description, messages))
        | _ -> Alcotest.fail "result not an object")
    | _ -> Alcotest.fail "response not an object"
  in
  Alcotest.(check bool) "description contains help intent" true
    (String_util.contains_substring description "tool");
  Alcotest.(check bool) "prompt has one or more messages" true
    (messages <> []);
  cleanup_dir base_path

let test_handle_request_routes_task_methods_to_the_store () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let rpc meth params =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state
      (Mcp_request_body.Json
         (`Assoc
           [ ("jsonrpc", `String "2.0"); ("id", `Int 41); ("method", `String meth);
             ("params", params) ]))
  in
  (* A task belongs to the caller the gate admitted. *)
  let owner = { Masc.Mcp_task_store.workspace = base_path; agent_name = "test-operator" } in
  let task =
    match
      Masc.Mcp_task_store.create ~sw ~base_path ~owner ~tool_name:"masc_keeper_msg"
        ~now:"2026-12-01T00:00:00Z"
    with
    | Ok task -> task
    | Error e -> Alcotest.fail (Masc.Mcp_task_store.error_to_string e)
  in
  let params =
    `Assoc
      [ ("taskId", `String task.task_id);
        ( "_meta",
          `Assoc
            [ (Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28");
              ( Mcp_transport_protocol.client_capabilities_meta_key,
                `Assoc
                  [ ("extensions", `Assoc [ (Masc.Mcp_task_methods.extension_id, `Assoc []) ]) ] ) ] ) ]
  in
  let get = rpc "tasks/get" params in
  Alcotest.(check string) "tasks/get reads the stored task" "working"
    Yojson.Safe.Util.(get |> member "result" |> member "status" |> to_string);
  List.iter
    (fun meth ->
      Alcotest.(check string) (meth ^ " acknowledges") "complete"
        Yojson.Safe.Util.(rpc meth params |> member "result" |> member "resultType" |> to_string))
    [ "tasks/update"; "tasks/cancel" ];
  let error_code response =
    Yojson.Safe.Util.(response |> member "error" |> member "code" |> to_int)
  in
  Alcotest.(check int) "the extension was not declared" (-32021)
    (error_code (rpc "tasks/get" (`Assoc [ ("taskId", `String task.task_id) ])));
  List.iter
    (fun meth ->
      Alcotest.(check int) (meth ^ " is unknown") (-32601) (error_code (rpc meth params)))
    [ "tasks/result"; "tasks/list"; "tasks/purge" ];
  cleanup_dir base_path

let test_handle_request_routes_skill_methods_to_the_catalog () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let rpc meth params =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state
      (Mcp_request_body.Json
         (`Assoc
           [ ("jsonrpc", `String "2.0"); ("id", `Int 51); ("method", `String meth);
             ("params", params) ]))
  in
  (* A fresh workspace has no skill publication: the request must reach the
     skill surface (snapshot unavailable), not fall through to
     Method_not_found. *)
  let listed = rpc "skills/list" (`Assoc []) in
  Alcotest.(check int) "skills/list routes to the skill surface" (-32002)
    Yojson.Safe.Util.(listed |> member "error" |> member "code" |> to_int);
  let got = rpc "skills/get" (`Assoc [ ("name", `String "demo-skill") ]) in
  Alcotest.(check int) "skills/get routes to the skill surface" (-32002)
    Yojson.Safe.Util.(got |> member "error" |> member "code" |> to_int);
  let other = rpc "skills/purge" (`Assoc []) in
  Alcotest.(check int) "other skills/ names stay unknown" (-32601)
    Yojson.Safe.Util.(other |> member "error" |> member "code" |> to_int);
  cleanup_dir base_path

let test_tools_call_ignores_params_task () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let call params =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state
      (Mcp_request_body.Json
         (`Assoc
           [ ("jsonrpc", `String "2.0"); ("id", `Int 42); ("method", `String "tools/call");
             ("params", `Assoc params) ]))
  in
  let open Yojson.Safe.Util in
  let list_posts extra =
    let response = call (("name", `String "masc_board_list") :: extra) in
    Alcotest.(check bool) "no task is returned" true
      (match member "result" response with
       | `Assoc result ->
           (not (List.mem_assoc "taskId" result)) && not (List.mem_assoc "task" result)
       | `Null -> true
       | _ -> false);
    (response |> member "error" |> to_option (member "code"),
     response |> member "result" |> to_option (member "isError"))
  in
  let plain = list_posts [] in
  List.iter
    (fun task ->
      Alcotest.(check bool)
        ("answers as without params.task: " ^ Yojson.Safe.to_string task) true
        (list_posts [ ("task", task) ] = plain))
    [ `Assoc []; `Bool true ];
  (* A destructive call still asks first: params.task is no way around it. *)
  let elicits =
    `Assoc
      [ Mcp_transport_protocol.protocol_version_meta_key, `String "2026-07-28"
      ; ( Mcp_transport_protocol.client_capabilities_meta_key
        , `Assoc [ ("elicitation", `Assoc [ ("form", `Assoc []) ]) ] ) ]
  in
  let asked =
    call
      [ ("name", `String "masc_board_delete");
        ("arguments", `Assoc [ ("post_id", `String "p-none") ]);
        ("task", `Assoc []); ("_meta", elicits) ]
  in
  Alcotest.(check (option string)) "a destructive call asks" (Some "input_required")
    (asked |> member "result" |> to_option (fun result ->
       result |> member "resultType" |> to_string));
  Alcotest.(check bool) "no task was recorded" false
    (Sys.file_exists (Filename.concat (Filename.concat base_path ".masc") "mcp-tasks"))

let test_handle_request_resources_list_includes_tool_help () =
  with_list_page_size 10 @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let resources = resources_list_all ~clock ~sw state [] in
  let tool_help_index_present =
    List.exists
      (function
        | `Assoc fields -> List.assoc_opt "uri" fields = Some (`String "masc://tool-help-index")
        | _ -> false)
      resources
  in
  Alcotest.(check bool) "tool help index listed" true tool_help_index_present;
  cleanup_dir base_path

(* The wiki pages are otherwise reachable only through the
   [masc://wiki/{topic}] template. A client that lists resources, the TUI
   Resources screen among them, has to find each page in the listing. *)
let test_handle_request_resources_list_includes_wiki_pages () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let wiki_dir = Masc.Tool_wiki.wiki_root ~base_path in
  let ensure_dir dir = if not (Sys.file_exists dir) then Unix.mkdir dir 0o755 in
  ensure_dir (Filename.dirname wiki_dir);
  ensure_dir wiki_dir;
  let oc = open_out (Filename.concat wiki_dir "alpha.md") in
  output_string oc
    "---\ntitle: Alpha Doc\nsummary: What alpha holds\nsource: research\nauthor: codex\n\
     created: 2026-09-22\nrevision: 1\ntags: []\n---\nAlpha body\n";
  close_out oc;
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let resources = resources_list_all ~clock ~sw state [] in
  let field name = function
    | `Assoc fields -> List.assoc_opt name fields
    | _ -> None
  in
  (match
     List.find_opt
       (fun resource -> field "uri" resource = Some (`String "masc://wiki/alpha"))
       resources
   with
   | None -> Alcotest.fail "the page was not in the resources/list answer"
   | Some resource ->
     Alcotest.(check bool) "title is the page title" true
       (field "title" resource = Some (`String "Alpha Doc"));
     Alcotest.(check bool) "description is the page summary" true
       (field "description" resource = Some (`String "What alpha holds")));
  cleanup_dir base_path

let test_handle_request_resources_list_paginates () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 230);
          ("method", `String "resources/list");
          ("params", `Assoc []);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let resources =
    match response with
    | `Assoc fields -> (
        match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) -> (
            match List.assoc_opt "resources" result_fields with
            | Some (`List resources) -> resources
            | _ -> Alcotest.fail "resources not a list")
        | _ -> Alcotest.fail "result not an object")
    | _ -> Alcotest.fail "response not an object"
  in
  (* Resource count varies as tools are added/removed. Verify non-empty. *)
  let resource_count = List.length resources in
  Alcotest.(check bool) "resources non-empty" true (resource_count > 0);
  Alcotest.(check bool) "resources reasonable count (>= 10)" true (resource_count >= 10);
  cleanup_dir base_path

(* The catalogue the server lists (config/mcp/resources.toml, surfaced as
   [Mcp_server.resources] / [resource_templates]) and the reader dispatch in
   mcp_server_eio_resource.ml must agree. Pin the join through the same closed
   target type the reader uses: every listed uri, and every uri_template with
   concrete values substituted, must parse to a handled target. *)
let handled_resource_id id =
  match Masc.Mcp_server_eio_resource.parse_resource_target id with
  | Tool_help_index | Tool_help _
  | Status_markdown | Status_json | Tasks_markdown | Tasks_json
  | Who_markdown | Who_json | Messages_markdown | Messages_json
  | Events_markdown | Events_json
  | Wiki_index_markdown | Wiki_index_json | Wiki_page_markdown _ | Wiki_page_json _
  | World_memory_claims | World_memory_digest | World_memory_index | World_memory_fact _ | World_memory_log
  | Keeper_memory _ | Keeper_memory_health _ | Attachment _ ->
      true
  | Unknown _ -> false

let concrete_uri_of_template uri_template =
  (* RFC 6570: a query expression ({?...}) drops out; a path variable
     ({topic}) becomes one concrete segment. *)
  let len = String.length uri_template in
  let buf = Buffer.create len in
  let rec walk i =
    if i < len then
      match uri_template.[i] with
      | '{' ->
          let close = String.index_from uri_template i '}' in
          if i + 1 < len && uri_template.[i + 1] = '?' then
            ()
          else
            Buffer.add_char buf 'x';
          walk (close + 1)
      | c ->
          Buffer.add_char buf c;
          walk (i + 1)
  in
  walk 0;
  Buffer.contents buf

let test_listed_resource_uris_have_readers () =
  let check_uri uri =
    let id =
      match Mcp.parse_masc_resource_uri uri with
      | Some (id, _) -> id
      | None -> Alcotest.failf "%s cannot be read" uri
    in
    Alcotest.(check bool)
      (Printf.sprintf "%s reads as handled id %S" uri id)
      true
      (handled_resource_id id)
  in
  List.iter (fun (r : Mcp.mcp_resource) -> check_uri r.uri) Mcp.resources;
  List.iter
    (fun (t : Mcp.mcp_resource_template) ->
      check_uri (concrete_uri_of_template t.uri_template))
    Mcp.resource_templates

let test_handle_request_tools_list_paginates () =
  with_list_page_size 10 @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let first_page = tools_list_response ~clock ~sw state in
  let first_tools = tools_from_response first_page in
  let cursor =
    match next_cursor_of_response first_page with
    | Some cursor -> cursor
    | None -> Alcotest.fail "expected nextCursor on tools/list first page"
  in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 240);
          ("method", `String "tools/list");
          ("params", `Assoc [ ("cursor", `String cursor) ]);
        ])
  in
  let second_page = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let second_tools = tools_from_response second_page in
  let first_name =
    match List.hd first_tools with
    | `Assoc fields -> (
        match List.assoc_opt "name" fields with
        | Some (`String name) -> name
        | _ -> Alcotest.fail "first page tool missing name")
    | _ -> Alcotest.fail "first page tool not an object"
  in
  let second_name =
    match List.hd second_tools with
    | `Assoc fields -> (
        match List.assoc_opt "name" fields with
        | Some (`String name) -> name
        | _ -> Alcotest.fail "second page tool missing name")
    | _ -> Alcotest.fail "second page tool not an object"
  in
  Alcotest.(check int) "tools first page size" 10 (List.length first_tools);
  Alcotest.(check bool) "tools second page non-empty" true
    (List.length second_tools > 0);
  Alcotest.(check bool) "pages advance" true
    (not (String.equal first_name second_name));
  cleanup_dir base_path

let test_handle_request_tool_help_resource_read () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 24);
          ("method", `String "resources/read");
          ("params", `Assoc [ ("uri", `String "masc://tool-help/masc_status") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  let text =
    match response with
    | `Assoc fields -> (
        match List.assoc_opt "result" fields with
        | Some (`Assoc result_fields) -> (
            match List.assoc_opt "contents" result_fields with
            | Some (`List (`Assoc content_fields :: _)) -> (
                match List.assoc_opt "text" content_fields with
                | Some (`String value) -> value
                | _ -> Alcotest.fail "resource text missing")
            | _ -> Alcotest.fail "resource contents missing")
        | _ -> Alcotest.fail "result not an object")
    | _ -> Alcotest.fail "response not an object"
  in
  Alcotest.(check bool) "resource contains heading" true
    (String_util.contains_substring text "# masc_status");
  cleanup_dir base_path

let test_handle_request_resources_read_matrix () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let config = Mcp_server.workspace_config state in
  ignore (Masc.Workspace.init config ~agent_name:(Some "fixture-root"));
  let module I = Patchbay_task_input in
  let task_id = "task-present" and private_note = "private evidence behind the committed Task pointer" in
  let intent action event_id =
    let details = `Assoc ["from_status", `String "claimed"; "to_status", `String "in_progress";
                          "notes", `String private_note] in
    let revision_digest = I.Revision.task_transition_revision_digest ~task_id ~action_tag:(I.Action.to_string action) ~details in
    ({I.event_id; observed_at=1.; task_id; work=I.move action; actor=Some "worker"; owner=Some "worker";
      goal_ids=Known []; revision_digest; submission_verification_id=None;
      verification_history=None;
      canonical_details=Some (Yojson.Safe.to_string (I.Revision.canonicalize_json_for_digest details));
      causes=[]; turn_ref=None} : I.intent) in
  let sources,_ = I.record ~sequence:1 (intent I.Action.Start "private-start-occurrence") I.empty in
  Alcotest.(check bool) "a nonprogress move alone has no public outbox field" true (I.public_to_yojson sources=None);
  let sources,_ = I.record ~sequence:2 (intent I.Action.Submit_for_verification "public-submit-occurrence") sources in
  let current = Masc.Workspace.read_backlog config in
  Workspace_backlog.write_backlog config {current with patchbay_task_inputs=sources};
  let stored = Masc_domain.backlog_to_yojson (Masc.Workspace.read_backlog config) |> Yojson.Safe.to_string in
  Alcotest.(check bool) "actual private store holds both records" true
    (String_util.contains_substring stored private_note && String_util.contains_substring stored "private-start-occurrence");
  let ensure_dir path =
    if not (Sys.file_exists path) then Unix.mkdir path 0o755
  in
  let wiki_dir = Masc.Tool_wiki.wiki_root ~base_path in
  let masc_dir = Filename.concat base_path Common.masc_dirname in
  ensure_dir masc_dir;
  ensure_dir wiki_dir;
  write_text_file (Filename.concat wiki_dir "alpha.md")
    {|---
title: Alpha Doc
summary: What alpha holds
source: research
author: codex
created: 2026-03-12
updated: 2026-03-12
revision: 1
tags: [alpha, keeper]
---
Alpha body
|};
  let cases =
    [
      ("masc://status.json", "application/json", "\"base_path\"");
      ("masc://tasks.json", "application/json", "\"tasks\"");
      ("masc://who.json", "application/json", "[");
      ("masc://messages.json", "application/json", "[");
      ("masc://events.json", "application/json", "[");
      ("masc://wiki", "text/markdown", "`masc://wiki/alpha` (research)");
      ("masc://wiki.json", "application/json", "\"source\":\"research\"");
      ("masc://wiki/alpha", "text/markdown", "Alpha body");
      ("masc://wiki/alpha.json", "application/json", "\"Alpha body\"");
    ]
  in
  List.iter
    (fun (uri, expected_mime, expected_text) ->
      let request =
        Yojson.Safe.to_string
          (`Assoc
            [
              ("jsonrpc", `String "2.0");
              ("id", `Int 250);
              ("method", `String "resources/read");
              ("params", `Assoc [ ("uri", `String uri) ]);
            ])
      in
      let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
      Alcotest.(check string) (uri ^ " mime type") expected_mime
        (resource_mime_type_exn response);
      let text = resource_text_exn response in
      if List.mem uri ["masc://tasks.json";"masc://status.json"] then begin
        Alcotest.(check bool) (uri ^ " retains public progress metadata") true
          (String_util.contains_substring text "public-submit-occurrence");
        List.iter (fun private_value ->
          Alcotest.(check bool) (uri ^ " excludes " ^ private_value) false
            (String_util.contains_substring text private_value)) [private_note;"canonical_details";"private-start-occurrence"]
      end;
      Alcotest.(check bool) (uri ^ " text contains expected") true
        (String_util.contains_substring text expected_text))
    cases;
  cleanup_dir base_path

let test_handle_request_keeper_memory_access_and_readership () =
  let module Memory_types = Masc.Keeper_memory_os_types in
  let module Memory_current = Masc.Keeper_memory_os_current in
  let module Resource = Masc.Mcp_server_eio_resource in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  reset_board_test_globals ();
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      reset_board_test_globals ();
      if not was_ready then Eio_guard.disable ();
      cleanup_dir base_path)
    (fun () ->
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      let config = Mcp_server.workspace_config state in
      let every_name_declared =
        Masc_board_handlers.Recipient_lookup.make (fun candidate ->
          Ok
            (Result.to_option
               (Masc.Board.Agent_id.parse
                  (Masc_board_handlers.Recipient_lookup.Candidate.to_string candidate))))
      in
      (match
         Masc.Board_dispatch.init_jsonl ~base_path ~recipient_lookup:every_name_declared ()
       with
       | Ok () -> ()
       | Error _ -> Alcotest.fail "Board_dispatch.init_jsonl failed");
      let pub_post =
        match
          Masc.Board_dispatch.create_post ~author:"beta" ~content:"Public milestone"
            ~post_kind:Masc.Board.Human_post ~visibility:Masc.Board.Public ()
        with
        | Ok p -> p
        | Error e -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string e)
      in
      let priv_post =
        match
          Masc.Board_dispatch.create_post ~author:"beta" ~content:"Secret plan for @beta"
            ~post_kind:Masc.Board.Human_post ~visibility:Masc.Board.Direct ()
        with
        | Ok p -> p
        | Error e -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string e)
      in
      let pub_ref =
        match
          Memory_types.board_ref_of_ids
            ~post_id:(Masc.Board.Post_id.to_string pub_post.id)
            ~comment_id:None
        with
        | Ok r -> r
        | Error err -> Alcotest.fail (Memory_types.wire_error_to_string err)
      in
      let priv_ref =
        match
          Memory_types.board_ref_of_ids
            ~post_id:(Masc.Board.Post_id.to_string priv_post.id)
            ~comment_id:None
        with
        | Ok r -> r
        | Error err -> Alcotest.fail (Memory_types.wire_error_to_string err)
      in
      Masc_test_deps.declare_fixture_keeper
        ~sandbox_image:"base"
        ~base_path
        ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker)
        "alpha";
      (match Masc.Keeper_meta_store.replace_snapshot config (make_keeper_meta "alpha") with
       | Ok () -> ()
       | Error err -> Alcotest.fail ("replace_snapshot failed: " ^ err));
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      let now = 1_700_000_000.0 in
      let origin = { Memory_types.kind = Memory_types.Injected; trace_id = "trace-alpha" } in
      let transcript_fact =
        Memory_types.observed ~claim:"Alpha uses OCaml 5" ~category:Memory_types.Fact ~now ~origin
      in
      let public_board_fact =
        { (Memory_types.observed ~claim:"Beta posted public milestone" ~category:Memory_types.Fact
             ~now ~origin)
          with
          basis = Memory_types.Observed (Memory_types.Board pub_ref)
        }
      in
      let direct_board_fact =
        { (Memory_types.observed ~claim:"Beta secret plan" ~category:Memory_types.Fact ~now
             ~origin)
          with
          basis = Memory_types.Observed (Memory_types.Board priv_ref)
        }
      in
      let derived_on_direct =
        match
          Memory_types.derived ~claim:"Derived from Beta secret" ~category:Memory_types.Lesson
            ~now ~origin
            ~derivations:
              [ { Memory_types.rule_id = "rule-secret"
                ; premise_ids = [ Memory_types.memory_id direct_board_fact ]
                }
              ]
        with
        | Ok f -> f
        | Error err -> Alcotest.fail err
      in
      let derived_on_transcript =
        match
          Memory_types.derived ~claim:"Derived from OCaml transcript" ~category:Memory_types.Lesson
            ~now ~origin
            ~derivations:
              [ { Memory_types.rule_id = "rule-transcript"
                ; premise_ids = [ Memory_types.memory_id transcript_fact ]
                }
              ]
        with
        | Ok f -> f
        | Error err -> Alcotest.fail err
      in
      let facts =
        [ transcript_fact
        ; public_board_fact
        ; direct_board_fact
        ; derived_on_direct
        ; derived_on_transcript
        ]
      in
      let snap : Memory_current.t =
        { revision = 1
        ; updated_at = now
        ; source = { kind = Memory_current.Librarian; trace_id = "trace-alpha" }
        ; facts
        ; change = { added = facts; removed = []; retained = 0; invalidated = [] }
        }
      in
      Fs_compat.mkdir_p keepers_dir;
      (match
         Fs_compat.save_file_atomic_strict
           (Memory_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"alpha")
           (Yojson.Safe.pretty_to_string (Memory_current.to_json snap) ^ "\n")
       with
       | Ok () -> ()
       | Error err -> Alcotest.fail ("snapshot write failed: " ^ err));
      let read_via_protocol ~sender uri =
        let req =
          Yojson.Safe.to_string
            (`Assoc
              [ ("jsonrpc", `String "2.0")
              ; ("id", `Int 10)
              ; ("method", `String "resources/read")
              ; ("params", `Assoc [ ("uri", `String uri) ])
              ])
        in
        Mcp_eio.handle_request ~sender ~clock ~sw state (Mcp_request_body.parse req)
      in
      (* 1. Under D7 (RFC keeper-events-reach-their-readers), an Admin session
            reads an Operator Keeper's memory and still reads board deliveries
            as the target keeper (N2-B1 / #54377), withholding beta's 2
            Direct-derived facts. A Worker principal gets Insufficient_scope
            (-32007) even when its agent_name happens to match the keeper name. *)
      let admin = Masc_test_deps.gate_principal ~role:Masc_domain.Admin "op-admin" in
      let alpha = Masc_test_deps.gate_principal "alpha" in
      let beta = Masc_test_deps.gate_principal "beta" in
      let admin_json =
        Yojson.Safe.from_string
          (resource_text_exn (read_via_protocol ~sender:admin "masc://keepers/alpha/memory"))
      in
      Alcotest.(check int) "admin withholds beta direct + derived facts (2)" 2
        Yojson.Safe.Util.(admin_json |> member "withheld_fact_count" |> to_int);
      let admin_facts =
        Yojson.Safe.Util.(admin_json |> member "ordinary" |> member "facts" |> to_list)
      in
      Alcotest.(check int) "admin sees 3 readable facts" 3 (List.length admin_facts);
      let admin_claims =
        List.map (fun f -> Yojson.Safe.Util.(f |> member "claim" |> to_string)) admin_facts
      in
      Alcotest.(check bool) "withheld direct claim absent" false
        (List.mem "Beta secret plan" admin_claims);
      Alcotest.(check bool) "withheld derived claim absent" false
        (List.mem "Derived from Beta secret" admin_claims);
      Alcotest.(check bool) "readable derived claim kept" true
        (List.mem "Derived from OCaml transcript" admin_claims);
      let change_json = Yojson.Safe.Util.(admin_json |> member "ordinary" |> member "change") in
      let added_len = Yojson.Safe.Util.(change_json |> member "added" |> to_list |> List.length) in
      let retained_n = Yojson.Safe.Util.(change_json |> member "retained" |> to_int) in
      Alcotest.(check int) "change.added scrubbed to 3 readable facts" 3 added_len;
      Alcotest.(check int) "change retained + added = facts" 3 (retained_n + added_len);
      let beta_resp =
        read_via_protocol ~sender:beta
          "masc://keepers/alpha/memory"
      in
      Alcotest.(check int) "non-matching worker gets Insufficient_scope (-32007)" (-32007)
        (error_code_exn beta_resp);
      let alpha_resp =
        read_via_protocol ~sender:alpha
          "masc://keepers/alpha/memory"
      in
      Alcotest.(check int) "worker named alpha also gets Insufficient_scope (-32007) under D7" (-32007)
        (error_code_exn alpha_resp);
      (* 2. Uncanonical Keeper names (uppercase, leading/trailing whitespace) return Invalid_params (-32602). *)
      Alcotest.(check int) "uppercase keeper name returns Invalid_params (-32602)" (-32602)
        (error_code_exn (read_via_protocol ~sender:admin "masc://keepers/Alpha/memory"));
      Alcotest.(check int) "padded keeper name returns Invalid_params (-32602)" (-32602)
        (error_code_exn (read_via_protocol ~sender:admin "masc://keepers/%20alpha/memory"));
      (* 3. For_testing delta scrub: removed/invalidated withhold unreadable Board and ungrounded Derived. *)
      let dirty_snap : Memory_current.t =
        { snap with
          change =
            { snap.change with
              removed = [ direct_board_fact; derived_on_direct; transcript_fact ]
            ; invalidated =
                [ { fact = direct_board_fact; missing_premise_ids = [] }
                ; { fact = derived_on_direct
                  ; missing_premise_ids = [ Memory_types.memory_id direct_board_fact ]
                  }
                ]
            }
        }
      in
      let filtered_dirty, dirty_withheld =
        Resource.For_testing.filter_ordinary_snapshot_for_reader ~base_path
          ~reader:(Masc_board_handlers.Board_access.named "alpha") dirty_snap
      in
      Alcotest.(check int) "dirty snap withheld 2 facts" 2 dirty_withheld;
      Alcotest.(check int) "removed keeps only readable transcript fact" 1
        (List.length filtered_dirty.change.removed);
      Alcotest.(check int) "invalidated drops withheld direct and derived" 0
        (List.length filtered_dirty.change.invalidated);
      (* 4. Memory health denies workers (-32007, including a worker named alpha
            under D7), allows admin, and returns closed G16 tokens/counts without
            free-text detail/rejection/rejected_path. *)
      let beta_health_resp =
        read_via_protocol ~sender:beta
          "masc://keepers/alpha/memory/health"
      in
      Alcotest.(check int) "non-matching worker gets Insufficient_scope (-32007) on health"
        (-32007) (error_code_exn beta_health_resp);
      let alpha_health_resp =
        read_via_protocol ~sender:alpha
          "masc://keepers/alpha/memory/health"
      in
      Alcotest.(check int) "worker named alpha gets Insufficient_scope (-32007) on health under D7"
        (-32007) (error_code_exn alpha_health_resp);
      let health_json =
        Yojson.Safe.from_string
          (resource_text_exn
             (read_via_protocol ~sender:admin
                "masc://keepers/alpha/memory/health"))
      in
      Alcotest.(check string) "admin: health schema" "keeper.memory.health.v1"
        Yojson.Safe.Util.(health_json |> member "schema" |> to_string);
      Alcotest.(check string) "admin: health ordinary status" "readable"
        Yojson.Safe.Util.(health_json |> member "ordinary" |> member "status" |> to_string);
      let health_text = Yojson.Safe.to_string health_json in
      Alcotest.(check bool) "admin: no detail field on health" false
        (String_util.contains_substring health_text "\"detail\"");
      Alcotest.(check bool) "admin: no rejection field on health" false
        (String_util.contains_substring health_text "\"rejection\"");
      Alcotest.(check bool) "admin: no rejected_path field on health" false
        (String_util.contains_substring health_text "\"rejected_path\"");
      (* 5. Undecodable/unreadable errors on keeper/memory scrub free-text host paths/parser details. *)
      let ordinary_path = Memory_current.path_for_keepers_dir ~keepers_dir ~keeper_id:"alpha" in
      Fs_compat.save_file ordinary_path "{bad /secret/host/path/sentinel";
      let bad_mem_resp =
        read_via_protocol ~sender:admin
          "masc://keepers/alpha/memory"
      in
      Alcotest.(check int) "undecodable keeper memory returns Internal_error"
        (Masc.Mcp_error_code.to_wire_code Masc.Mcp_error_code.Internal_error)
        (error_code_exn bad_mem_resp);
      Alcotest.(check string) "undecodable keeper memory uses closed message"
        "keeper ordinary memory snapshot undecodable"
        Yojson.Safe.Util.(bad_mem_resp |> member "error" |> member "message" |> to_string);
      Alcotest.(check bool) "undecodable error leaks no sentinel host path or detail" false
        (String_util.contains_substring (Yojson.Safe.to_string bad_mem_resp)
           "/secret/host/path/sentinel");
      (* 7. Truncated commit-log tail (>20 commits) with absent snapshot preserves accurate
            running [pre_tail_count] in forward fallback rather than resetting to 0. *)
      let log_only_keeper = "tailcount" in
      let log_only_path =
        Masc.Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:log_only_keeper
      in
      let dummy_digest = Agent_core.Checkpoint_objects.digest_of_bytes "tailcount" in
      let dummy_log_id = Masc.Keeper_turn_log.Log_id.fresh () in
      let dummy_mark : Masc.Keeper_turn_log.mark =
        { trace = ""
        ; closed_messages = 0
        ; session = ""
        ; history_bytes = 0
        ; internal_bytes = 0
        ; chat_bytes = 0
        ; external_rows = 0
        }
      in
      let next_offset = ref 0 in
      for i = 1 to 25 do
        let f =
          Memory_types.observed
            ~claim:(Printf.sprintf "Tail count fact %d" i)
            ~category:Memory_types.Fact
            ~now:(1000.0 +. float_of_int i)
            ~origin:{ kind = Memory_types.Authored; trace_id = Printf.sprintf "tc-%d" i }
        in
        let commit : Masc.Librarian_log.commit =
          { seq = i
          ; at = 1000.0 +. float_of_int i
          ; basis = dummy_digest
          ; after = Agent_core.Checkpoint_objects.digest_of_bytes (string_of_int i)
          ; revision = i
          ; cause =
              Masc.Librarian_log.Direct
                { by = Masc.Librarian_effects.Keeper
                ; trace = Printf.sprintf "tc-%d" i
                ; write =
                    Masc.Librarian_direct.Remember
                      { claim = f.claim; category = f.category; basis = f.basis }
                }
          ; effects = { Masc.Librarian_effects.empty with added = [ f ] }
          ; turn_log = dummy_log_id
          ; turn_log_offset = 0
          ; covers_through = Masc.Librarian_log.Before_first
          ; covered = dummy_mark
          ; working_state = None
          }
        in
        match
          Masc.Librarian_log_store.append ~path:log_only_path ~at_end:!next_offset
            (Masc.Librarian_log.Committed commit)
        with
        | Ok { Masc.Librarian_log_store.new_end; _ } -> next_offset := new_end
        | Error _ -> Alcotest.fail "append tailcount commit log failed"
      done;
      let tc_health_json =
        Yojson.Safe.from_string
          (resource_text_exn
             (read_via_protocol ~sender:admin
                "masc://keepers/tailcount/memory/health"))
      in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "absent snapshot status" "missing"
        (tc_health_json |> member "ordinary" |> member "status" |> to_string);
      let tc_entries =
        tc_health_json |> member "journal" |> member "recent_entries" |> to_list
      in
      Alcotest.(check int) "recent_entries bounded to 20" 20 (List.length tc_entries);
      let oldest_entry = List.hd tc_entries in
      let newest_entry = List.hd (List.rev tc_entries) in
      Alcotest.(check int) "oldest retained commit (#6) starts from pre_tail_count=5" 5
        (oldest_entry |> member "retained_count" |> to_int);
      Alcotest.(check int) "newest retained commit (#25) has retained_count=24" 24
        (newest_entry |> member "retained_count" |> to_int))

(* A Direct post that addresses a Keeper opens over MCP to who sees that Keeper,
   as in the dashboard: a person's Keeper to its owner, an Operator Keeper to an
   administrator's session. *)
let test_direct_post_to_a_keeper_opens_to_its_owner_over_mcp () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  reset_board_test_globals ();
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      reset_board_test_globals ();
      if not was_ready then Eio_guard.disable ();
      cleanup_dir base_path)
    (fun () ->
      let state = Mcp_eio.For_testing.create_state ~base_path () in
      ignore (Masc.Workspace.init (Mcp_server.workspace_config state) ~agent_name:None);
      let every_name_declared =
        Masc_board_handlers.Recipient_lookup.make (fun candidate ->
          Ok
            (Result.to_option
               (Masc.Board.Agent_id.parse
                  (Masc_board_handlers.Recipient_lookup.Candidate.to_string candidate))))
      in
      (match
         Masc.Board_dispatch.init_jsonl ~base_path ~recipient_lookup:every_name_declared ()
       with
       | Ok () -> ()
       | Error _ -> Alcotest.fail "Board_dispatch.init_jsonl failed");
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "fleet-keeper" ]
      @@ fun fx ->
      Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
        ~keeper_id:"owned-keeper" ~engine_name:"owned-keeper";
      let direct_post_to keeper =
        match
          Masc.Board_dispatch.create_post ~author:"beta"
            ~content:("Secret plan for @" ^ keeper)
            ~post_kind:Masc.Board.Human_post ~visibility:Masc.Board.Direct ()
        with
        | Ok post -> Masc.Board.Post_id.to_string post.id
        | Error e -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string e)
      in
      let to_owned = direct_post_to "owned-keeper" in
      let to_fleet = direct_post_to "fleet-keeper" in
      let call ~user_id ~role tool arguments =
        Mcp_eio.handle_request
          ~sender:(Masc_test_deps.gate_principal ~role (Authz_types.User_id.to_string user_id))
          ~clock ~sw state
          (Mcp_request_body.Json
             (`Assoc
               [ "jsonrpc", `String "2.0"
               ; "id", `Int 1
               ; "method", `String "tools/call"
               ; "params", `Assoc [ "name", `String tool; "arguments", `Assoc arguments ]
               ]))
      in
      let reads ~user_id ~role post_id =
        let opened = call ~user_id ~role "masc_board_post_get" [ "post_id", `String post_id ] in
        let listed = call ~user_id ~role "masc_board_list" [] in
        ( not Yojson.Safe.Util.(opened |> member "result" |> member "isError" |> to_bool)
        , String_util.contains_substring (Yojson.Safe.to_string listed) post_id )
      in
      let opened_and_listed = Alcotest.(pair bool bool) in
      let member = reads ~user_id:fx.worker_user_id ~role:Masc_domain.Worker in
      let admin = reads ~user_id:fx.admin_user_id ~role:Masc_domain.Admin in
      Alcotest.check opened_and_listed "the owner reads what addresses their Keeper"
        (true, true) (member to_owned);
      Alcotest.check opened_and_listed "an administrator does not read it"
        (false, false) (admin to_owned);
      Alcotest.check opened_and_listed "an administrator reads what addresses an Operator Keeper"
        (true, true) (admin to_fleet);
      Alcotest.check opened_and_listed "a member does not read that"
        (false, false) (member to_fleet))

let test_handle_request_resources_subscribe_requires_session () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let request =
    Yojson.Safe.to_string
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 240);
          ("method", `String "resources/subscribe");
          ("params", `Assoc [ ("uri", `String "masc://status") ]);
        ])
  in
  let response = Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw state (Mcp_request_body.parse request) in
  (match response with
   | `Assoc fields ->
       Alcotest.(check bool) "subscribe requires session" true
         (List.mem_assoc "error" fields)
   | _ -> Alcotest.fail "response not an object");
  cleanup_dir base_path

let resource_subscription_json ~meth ~id ~uri =
  Mcp_request_body.Json
    (`Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", `Int id
      ; "method", `String meth
      ; "params", `Assoc [ "uri", `String uri ]
      ])
;;

let jsonrpc_has_result = function
  | `Assoc fields -> List.mem_assoc "result" fields
  | _ -> false
;;

let test_http_reap_clears_resource_subscriptions () =
  let module Http_session = Server_mcp_transport_http_session in
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let refreshed = "http-reap-a-refreshed" in
    let expired = "http-reap-b-expired" in
    let sessions = [ refreshed; expired ] in
    let uri = "masc://status" in
    Fun.protect
      ~finally:(fun () ->
        List.iter Http_session.forget_mcp_session sessions;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let snapshot_path = Http_session.sessions_file_path ~base_path:base () in
        Fs_compat.mkdir_p (Filename.dirname snapshot_path);
        let snapshot =
          let session sid =
            sid,
            `Assoc
              [ "protocol_version", `String Http_session.mcp_protocol_version_default
              ; "profile", `String "operator_remote"
              ; "last_active_sse", `Float 1.0
              ]
          in
          Yojson.Safe.to_string (`Assoc [ "sessions", `Assoc (List.map session sessions) ])
        in
        Out_channel.with_open_bin snapshot_path (fun oc -> output_string oc snapshot);
        Http_session.load_sessions_from_file ~base_path:base ();
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let subscribed sid =
          Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
            ~session_id:sid ~uri
        in
        List.iter
          (fun sid ->
            Alcotest.(check bool) "expired session restored before reap" true
              (Http_session.is_known_session sid);
            let reply =
              Masc.Mcp_server_eio.handle_request
                ~sender:Masc_test_deps.operator_principal
                ~clock:(Eio.Stdenv.clock env)
                ~sw
                ~mcp_session_id:sid
                state
                (resource_subscription_json ~meth:"resources/subscribe" ~id:2 ~uri)
            in
            Alcotest.(check bool) "http subscribe succeeded" true (jsonrpc_has_result reply);
            Alcotest.(check bool) "subscription recorded before reap" true (subscribed sid))
          sessions;
        let reaped =
          Http_session.reap_stale_sessions
            ~base_path:base
            ~is_active_session:(fun sid ->
              (* The ordered scan has already classified [refreshed] when
                 it probes [expired]. Record the same activity as a POST. *)
              if String.equal sid expired then
                Http_session.remember_mcp_profile
                  refreshed Server_mcp_transport_http_types.Operator_remote;
              false)
        in
        Alcotest.(check bool) "untouched expired session counted as reaped" true (reaped >= 1);
        Alcotest.(check bool) "expired session no longer known" false
          (Http_session.is_known_session expired);
        Alcotest.(check bool) "expired session's subscription cleared" false (subscribed expired);
        let profile_count = Http_session.For_testing.profile_count () in
        let late_subscribe =
          Http_session.admit_mcp_profile expired Server_mcp_transport_http_types.Operator_remote
            (fun ~session_is_known ->
              if session_is_known then Ok () else Error "retired session")
        in
        Alcotest.(check (result unit string)) "retired session cannot admit a late request"
          (Error "retired session") late_subscribe;
        Alcotest.(check int) "rejected request did not recreate a profile"
          profile_count (Http_session.For_testing.profile_count ());
        Alcotest.(check bool) "refreshed session still known" true
          (Http_session.is_known_session refreshed);
        Alcotest.(check bool) "refreshed session's subscription retained" true
          (subscribed refreshed)))
;;

let test_trimmed_uri_unsubscribe_clears_subscription () =
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let sid = "trimmed-uri-unsub-session" in
    Fun.protect
      ~finally:(fun () ->
        Masc.Mcp_server_eio_protocol.clear_resource_subscriptions_for_session sid;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let sub_reply =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc_test_deps.operator_principal
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth:"resources/subscribe" ~id:3 ~uri:"  masc://status  ")
        in
        Alcotest.(check bool) "padded subscribe succeeded" true (jsonrpc_has_result sub_reply);
        Alcotest.(check bool)
          "padded subscribe stored canonical trimmed URI"
          true
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status");
        let unsub_reply =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc_test_deps.operator_principal
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth:"resources/unsubscribe" ~id:4 ~uri:"  masc://status  ")
        in
        Alcotest.(check bool) "padded unsubscribe succeeded" true (jsonrpc_has_result unsub_reply);
        Alcotest.(check bool)
          "padded unsubscribe clears trimmed URI entry"
          false
          (Masc.Mcp_server_eio_protocol.For_testing.resource_is_subscribed
             ~session_id:sid ~uri:"masc://status")))
;;

(* The uri library raises on this host, and a subscription is read again behind
   a finished tool call. *)
let test_a_subscription_that_cannot_be_read_fails_no_call () =
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base = Masc_test_deps.setup_test_workspace () in
    let sid = "unreadable-uri-session" in
    let uri = "masc://99999999999999999999/x" in
    Fun.protect
      ~finally:(fun () ->
        Masc.Mcp_server_eio_protocol.clear_resource_subscriptions_for_session sid;
        Masc_test_deps.cleanup_test_workspace base)
      (fun () ->
        let state = Masc.Mcp_server_eio.For_testing.create_state ~base_path:base () in
        let asked meth id =
          Masc.Mcp_server_eio.handle_request
            ~sender:Masc_test_deps.operator_principal
            ~clock:(Eio.Stdenv.clock env)
            ~sw
            ~mcp_session_id:sid
            state
            (resource_subscription_json ~meth ~id ~uri)
        in
        let _ : Yojson.Safe.t = asked "resources/subscribe" 5 in
        Alcotest.(check unit) "a finished tool call is still answered" ()
          (Masc.Mcp_server_eio_protocol.maybe_emit_resource_notifications ~success:true
             ~tool_name:"masc_add_task");
        Alcotest.(check int) "reading it is the caller's mistake" (-32602)
          (error_code_exn (asked "resources/read" 6))))
;;

let test_handle_request_resources_subscribe_roundtrip () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let subscribe_request =
    Mcp_request_body.Json
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 241);
          ("method", `String "resources/subscribe");
          ("params", `Assoc [ ("uri", `String "masc://status") ]);
        ])
  in
  let subscribe_response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~mcp_session_id:"session-spec" state
      subscribe_request
  in
  (match subscribe_response with
   | `Assoc fields ->
       Alcotest.(check bool) "subscribe ok" true
         (List.mem_assoc "result" fields)
   | _ -> Alcotest.fail "subscribe response not an object");
  let unsubscribe_request =
    Mcp_request_body.Json
      (`Assoc
        [
          ("jsonrpc", `String "2.0");
          ("id", `Int 242);
          ("method", `String "resources/unsubscribe");
          ("params", `Assoc [ ("uri", `String "masc://status") ]);
        ])
  in
  let unsubscribe_response =
    Mcp_eio.handle_request ~sender:Masc_test_deps.operator_principal ~clock ~sw ~mcp_session_id:"session-spec" state
      unsubscribe_request
  in
  (match unsubscribe_response with
   | `Assoc fields ->
       Alcotest.(check bool) "unsubscribe ok" true
         (List.mem_assoc "result" fields)
   | _ -> Alcotest.fail "unsubscribe response not an object");
  cleanup_dir base_path

(* ===== Test Suites ===== *)

let state_tests = [
  "create_state", `Quick, test_create_state;
  "type compatibility", `Quick, test_type_compatibility;
  "eio context delegation", `Quick, test_eio_context_delegation;
  "eio context scoped restore", `Quick, test_eio_context_with_test_env_restores;
]

let protocol_tests = [
  "is_jsonrpc_v2", `Quick, test_is_jsonrpc_v2;
  "jsonrpc_request parsing", `Quick, test_jsonrpc_request_parsing;
  "is_notification", `Quick, test_is_notification;
  "protocol version", `Quick, test_protocol_version;
]

let response_tests = [
  "make_response", `Quick, test_make_response;
  "make_error", `Quick, test_make_error;
]

let test_posted_message_resources () =
  let module Resource = Masc.Mcp_server_eio_resource in
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let config = Mcp_server.workspace_config state in
  ignore (Masc.Workspace.init config ~agent_name:None);
  let send ?sender_origin audience =
    let msg = Masc.Workspace.broadcast ?sender_origin ~audience config
        ~from_agent:"alpha" ~content:"update" |> Result.get_ok in
    msg.seq
  in
  let post () =
    send ~sender_origin:Masc_domain.External_request Workspace_broadcast.Fleet_conversation
  in
  let first = post () in
  ignore (send Workspace_broadcast.System_record);
  let second = post () in
  let last = send Workspace_broadcast.System_record in
  let read uri =
    Resource.handle_read_resource_eio ~sender:Masc_test_deps.operator_principal state (`Int 1)
      (Some (`Assoc [ "uri", `String uri ]))
    |> Yojson.Safe.Util.(fun response ->
         response |> member "result" |> member "contents" |> to_list |> List.hd
         |> member "text" |> to_string)
  in
  let json ?(limit = 1) query =
    read (Printf.sprintf "masc://messages.json?limit=%d%s" limit query)
    |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_list
    |> List.map Yojson.Safe.Util.(fun row -> member "seq" row |> to_int)
  in
  let next seq =
    read (Printf.sprintf "masc://messages?posted_only=true&limit=1&since_seq=%d" seq)
    |> String.split_on_char '\n' |> List.find (String.starts_with ~prefix:"[seq=")
    |> fun row -> Scanf.sscanf row "[seq=%d]" Fun.id
  in
  Alcotest.(check int) "text starts with the first post" first (next 0);
  Alcotest.(check int) "text cursor skips activity" second (next first);
  Alcotest.(check (list int)) "full JSON snapshot" [ last ] (json "");
  Alcotest.(check (list int)) "full snapshot is newest first" [ last; second ]
    (json ~limit:2 "");
  let latest =
    read "masc://messages.json?limit=1" |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.to_list |> List.hd
  in
  let request_id = Yojson.Safe.Util.(latest |> member "request_id" |> to_string) in
  let staged = Printf.sprintf "%09d_alpha_%s_broadcast.json" last request_id in
  Fs_compat.save_file
    (Masc_test_deps.write_stage (Filename.concat (Masc.Workspace.messages_dir config) staged))
    (Yojson.Safe.to_string latest);
  Alcotest.(check (list int)) "a staged replacement cannot displace the preceding message"
    [ last; second ] (json ~limit:2 "");
  Alcotest.(check (list int)) "filter before limiting, still newest first" [ second; first ]
    (json ~limit:2 "&posted_only=true");
  Alcotest.(check (list int)) "lower bound preserves snapshot order" [ second; first ]
    (json ~limit:2 "&posted_only=true&since_seq=0");
  Alcotest.(check (list int)) "lower bound is exclusive" [ second ]
    (json ~limit:2 (Printf.sprintf "&posted_only=true&since_seq=%d" first));
  Alcotest.(check (list int)) "newest post above the bound" [ second ]
    (json "&posted_only=true&since_seq=0");
  Alcotest.(check (list int)) "no later post" []
    (json (Printf.sprintf "&posted_only=true&since_seq=%d" second))

let test_world_memory_mcp_auth_active_only_and_limit_clamps () =
  let module Resource = Masc.Mcp_server_eio_resource in
  let module WM_types = Masc.World_memory_types in
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let config = Masc.Mcp_server.workspace_config state in
  ignore (Masc.Workspace.init config ~agent_name:(Some "op-admin"));

  (* Populate World Memory with:
     - a shared workspace fact from keeper-alpha (carrying local source_fact_ids)
     - two shared peers, one of which will be superseded *)
  let shared_claim = "Shared workspace build invariant" in
  let shared_id = WM_types.fact_id_of_claim ~scope:(WM_types.Shared "workspace") ~claim:shared_claim in
  ignore
    (Masc.World_memory_facts.put ~base_path ~now:10.0 ~actor:"librarian:keeper-alpha"
       ~fact_id:shared_id ~claim:shared_claim ~category:Masc.Keeper_memory_os_types.Fact
       ~facets:[ "build" ] ~scope:"workspace"
       ~provenance:(Proposed_by { keeper_id = "keeper-alpha"; source_fact_ids = [ "sha256:alpha-local-1" ]; board_threads = [] })
       ~lifecycle:Canonical
     |> Result.get_ok);
  let add_shared_peer ~now claim =
    let fact_id = WM_types.fact_id_of_claim ~scope:(WM_types.Shared "workspace") ~claim in
    ignore
      (Masc.World_memory_facts.put ~base_path ~now ~actor:"librarian:keeper-alpha"
         ~fact_id ~claim ~category:Masc.Keeper_memory_os_types.Fact
         ~facets:[ "build" ] ~scope:"workspace"
         ~provenance:(Proposed_by { keeper_id = "keeper-alpha"; source_fact_ids = []; board_threads = [] })
         ~lifecycle:Working
       |> Result.get_ok);
    fact_id
  in
  let active_id = add_shared_peer ~now:11.7 "Current workspace build constraint" in
  ignore
    (Masc.World_memory_facts.add_edge ~base_path ~now:11.8 ~actor:"world_curator"
       ~from_fact_id:shared_id ~to_fact_id:active_id ~kind:Refines ~reason:"shared refinement"
     |> Result.get_ok);
  let obsolete_id = add_shared_peer ~now:12.0 "Obsolete claim to supersede" in
  ignore
    (Masc.World_memory_facts.transition ~base_path ~now:13.0 ~actor:"world_curator"
       ~fact_id:obsolete_id ~to_lifecycle:Superseded ~reason:"superseded"
     |> Result.get_ok);
  ignore
    (Masc.World_memory_facts.add_edge ~base_path ~now:13.0 ~actor:"world_curator"
       ~from_fact_id:shared_id ~to_fact_id:obsolete_id ~kind:Supersedes ~reason:"superseded"
     |> Result.get_ok);
  ignore
    (Masc.World_memory_digest.commit ~base_path ~now:14.0 ~actor:"world_curator" () |> Result.get_ok);

  let read_direct ~sender id_num uri =
    Resource.handle_read_resource_eio ~sender state (`Int id_num)
      (Some (`Assoc [ ("uri", `String uri) ]))
  in
  let error_code_of resp =
    Yojson.Safe.Util.(resp |> member "error" |> member "code" |> to_int)
  in
  let text_of resp =
    Yojson.Safe.Util.(
      resp |> member "result" |> member "contents" |> to_list |> List.hd |> member "text" |> to_string)
  in

  (* 1. The change log is for an Admin. *)
  let worker = Masc_test_deps.gate_principal "reader" in
  Alcotest.(check int) "non-admin blocked on world-memory/log (-32007)" (-32007)
    (error_code_of (read_direct ~sender:worker 301 "masc://world-memory/log"));

  (* 2. An Admin sees world-memory/log and full provenance, while Superseded facts
        remain filtered out by default (-32602). *)
  let admin_log =
    Yojson.Safe.from_string
      (text_of (read_direct ~sender:Masc_test_deps.operator_principal 401 "masc://world-memory/log"))
  in
  Alcotest.(check bool) "admin reads world-memory/log" true
    (Yojson.Safe.Util.(admin_log |> member "last_committed_seq" |> to_int) >= 1);
  let admin_shared =
    Yojson.Safe.from_string
      (text_of (read_direct ~sender:Masc_test_deps.operator_principal 402 ("masc://world-memory/facts/" ^ shared_id)))
  in
  Alcotest.(check int) "admin retains full source_fact_ids" 1
    (List.length
       Yojson.Safe.Util.(
         admin_shared |> member "fact" |> member "provenance" |> member "source_fact_ids" |> to_list));
  Alcotest.(check (list string)) "a fact is linked to its active peer and not to the one it superseded"
    [ active_id ]
    Yojson.Safe.Util.(
      admin_shared |> member "edges" |> to_list
      |> List.map (fun edge -> edge |> member "to_fact_id" |> to_string));
  Alcotest.(check int) "Superseded fact filtered out by default (-32602)" (-32602)
    (error_code_of
       (read_direct ~sender:Masc_test_deps.operator_principal 403 ("masc://world-memory/facts/" ^ obsolete_id)));

  (* 3. ?limit=1000000000 clamped to <= 500 on Messages_* and Events_*, and corrupt/unreadable
        message files are skipped without raising (honoring .mli Never raises). *)
  let msgs_dir = Masc.Workspace.messages_dir config in
  Fs_compat.mkdir_p msgs_dir;
  for i = 1 to 505 do
    let msg : Masc_domain.message =
      { request_id = Printf.sprintf "req-%d" i
      ; seq = i
      ; from_agent = "alpha"
      ; sender_origin = None
      ; msg_type = "broadcast"
      ; content = Printf.sprintf "msg-%d" i
      ; mention = None
      ; routing = Masc_domain.Resolve_mentions []
      ; workspace_only = false
      ; mention_delivery = Masc_domain.Mention_passive
      ; timestamp = "2026-11-22T00:00:00Z"
      ; expires_at = None
      ; trace_context = None
      }
    in
    Fs_compat.save_file
      (Filename.concat msgs_dir (Printf.sprintf "%09d_alpha_req-%d_broadcast.json" i i))
      (Yojson.Safe.to_string (Masc_domain.message_to_yojson msg))
  done;
  (* Inject a corrupt JSON file and a subdirectory into messages_dir to verify Never raises. *)
  Fs_compat.save_file (Filename.concat msgs_dir "000999999_alpha_corrupt_broadcast.json") "{broken-json";
  Unix.mkdir (Filename.concat msgs_dir "000999998_alpha_dir_broadcast.json") 0o755;
  let msgs_resp =
    read_direct ~sender:Masc_test_deps.operator_principal 501 "masc://messages.json?limit=1000000000"
  in
  let msgs_json = Yojson.Safe.from_string (text_of msgs_resp) |> Yojson.Safe.Util.to_list in
  Alcotest.(check int) "messages.json clamps ?limit=1000000000 to 500 and survives corrupt files"
    500 (List.length msgs_json);
  let month = Filename.concat base_path ".masc/events/2026-11" in
  Fs_compat.mkdir_p month;
  let event_lines =
    String.concat "\n" (List.init 510 (fun i -> Printf.sprintf {|{"seq":%d}|} i)) ^ "\n"
  in
  Fs_compat.save_file (Filename.concat month "22.jsonl") event_lines;
  let events_resp =
    read_direct ~sender:Masc_test_deps.operator_principal 502 "masc://events.json?limit=1000000000"
  in
  let events_json = Yojson.Safe.from_string (text_of events_resp) |> Yojson.Safe.Util.to_list in
  Alcotest.(check int) "events.json clamps ?limit=1000000000 to 500" 500
    (List.length events_json)

let world_resource_body (reader : string -> Yojson.Safe.t) resource =
  let response = reader resource in
  let open Yojson.Safe.Util in
  response |> member "result" |> member "contents" |> index 0
  |> member "text" |> to_string |> Yojson.Safe.from_string

let check_curator_claims ~base_path ~personal ~admin ~worker =
  let module Ledger = Masc.Workspace_memory_ledger in
  let add ledger keeper_id claim =
    let fact = Ledger.Ordinary { keeper_id; claim_sha256 = Agent_core_sha256.hex claim } in
    let row : Ledger.pending_fact = { fact; claim } in
    let assignment : Ledger.assignment = { fact; decision = Ledger.Create_claim claim } in
    match Ledger.apply ledger ~selected:[row] [assignment] with
    | Ok updated -> updated
    | Error error -> Alcotest.fail (Ledger.apply_error_to_string error)
  in
  let save ledger =
    match Ledger.save ~base_path ledger with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let check_claims reader visible =
    let open Yojson.Safe.Util in
    let body = world_resource_body reader "claims" in
    Alcotest.(check string) "the claim version identifies the visible ledger"
      (Ledger.sha256 visible) (body |> member "ledger_sha256" |> to_string);
    Alcotest.(check (list string)) "the reader gets only its own claims"
      (List.map snd (Ledger.claims visible))
      (body |> member "claims" |> to_list |> List.map (fun row -> row |> member "text" |> to_string));
    Alcotest.(check string) "a ledger has no World digest" "pending"
      (body |> member "briefing" |> member "status" |> to_string)
  in
  let fleet = add Ledger.empty "fleet" "The bridge opens at five." in
  save fleet;
  check_claims admin fleet;
  check_claims worker Ledger.empty;
  let personal_claim = "The boat leaves at six." in
  save (add fleet personal personal_claim);
  check_claims admin fleet;
  check_claims worker (add Ledger.empty personal personal_claim);
  save fleet;
  check_claims admin fleet;
  check_claims worker Ledger.empty

let check_private_index_batch ~base_path ~personal ~admin ~existing =
  let module View = Masc.World_memory_view in
  let view keeper =
    match View.read ~base_path ~reads_keeper:(String.equal keeper) |> Result.get_ok with
    | View.Available shown -> shown
    | View.Missing -> Alcotest.fail "missing World Memory after an index write"
  in
  let newest_change () =
    match (view "fleet").last_committed_seq with
    | Ok seq -> seq
    | Error error -> Alcotest.fail (Masc.World_memory_db.error_to_string error)
  in
  let log_page () = world_resource_body admin "log" in
  let original_newest = newest_change () and original_page = log_page () in
  let resources () =
    Option.fold (view personal).digest ~none:0
      ~some:(fun (digest : Masc.World_memory_types.world_digest) -> digest.resource_count)
  in
  let original_count = resources () in
  let reconcile now inputs expected_counts owner_count =
    let upserted, pruned, _, _ =
      Masc.World_memory_index.sync ~base_path ~now ~actor:"curator" ~unread:[existing] inputs
      |> Result.get_ok
    in
    Alcotest.(check (pair int int)) "index rows written and pruned"
      expected_counts (upserted, pruned);
    Alcotest.(check int) "the owner sees the changed index" owner_count (resources ());
    Alcotest.(check int) "the fleet reader keeps its newest change" original_newest
      (newest_change ());
    Alcotest.(check bool) "the Admin's MCP change page stays the same"
      true (Yojson.Safe.equal original_page (log_page ()))
  in
  let entry : Masc.World_memory_index.input =
    { entry_id = "resource:personal-notes"; kind = Masc.World_memory_types.Mcp_resource
    ; title = "Personal notes"; uri = "masc://keepers/" ^ personal ^ "/notes"
    ; summary = "Notes"; facets = []; sha256 = None }
  in
  reconcile 12.6 [entry] (1, 0) (original_count + 1);
  reconcile 12.7 [] (0, 1) original_count

(* What shared memory holds, some Keeper remembers. A Member is told what her
   own Keeper does and an Admin session what the Operator Keepers do. A person's
   Keeper is not the Admin's to read until its owner shares it. *)
let test_world_memory_is_cut_for_its_reader () =
  let module WM_types = Masc.World_memory_types in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_path) @@ fun () ->
  Masc_test_rbac_fixture.with_fixture ~operator_keepers:[ "fleet" ]
  @@ fun (accounts : Masc_test_rbac_fixture.t) ->
  let personal = "personal" in
  Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
    ~keeper_id:personal ~engine_name:personal;
  let state = Mcp_eio.For_testing.create_state ~base_path () in
  let answer sender uri =
    let request =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int 1
        ; "method", `String "resources/read"
        ; "params", `Assoc [ "uri", `String ("masc://world-memory/" ^ uri) ]
        ]
    in
    Mcp_eio.handle_request ~sender ~clock ~sw state
      (Mcp_request_body.parse (Yojson.Safe.to_string request))
  in
  let session ~role user =
    answer (Masc_test_deps.gate_principal ~role (Authz_types.User_id.to_string user))
  in
  let member = session ~role:Masc_domain.Worker accounts.worker_user_id in
  let admin = session ~role:Masc_domain.Admin accounts.admin_user_id in
  check_curator_claims ~base_path ~personal ~admin ~worker:member;
  let tells reader uri sentence =
    String_util.contains_substring (Yojson.Safe.to_string (reader uri)) sentence
  in
  let remember ?(scope = "workspace") provenance claim =
    let fact_id =
      WM_types.fact_id_of_claim ~scope:(Result.get_ok (WM_types.scope_of_string scope)) ~claim
    in
    let (_ : WM_types.world_fact) =
      Masc.World_memory_facts.put ~base_path ~now:10.0 ~actor:"curator" ~fact_id ~claim
        ~category:Masc.Keeper_memory_os_types.Fact ~facets:[] ~scope ~provenance
        ~lifecycle:Canonical
      |> Result.get_ok
    in
    fact_id
  in
  let proposal keeper_id : WM_types.proposal = { keeper_id; source_fact_ids = []; board_threads = [] } in
  let by keeper_id = WM_types.Proposed_by (proposal keeper_id) in
  let commit_digest () =
    let (_ : WM_types.world_digest * bool) =
      Masc.World_memory_digest.commit ~base_path ~now:11.0 ~actor:"curator" () |> Result.get_ok
    in
    ()
  in
  let fleets = "Basalt ledgers sleep under the pier." in
  let fleets_id = remember (by "fleet") fleets in
  commit_digest ();
  List.iter
    (fun uri ->
       Alcotest.(check (pair bool bool))
         (uri ^ " tells the fleet's sentence to the Admin alone")
         (true, false)
         (tells admin uri fleets, tells member uri fleets))
    [ "claims"; "digest"; "facts/" ^ fleets_id; "log" ];
  (* Capture the Admin's exact responses before the unshared personal Keeper
     adds, indexes, and retracts records. Every aggregate, summary, and cursor
     returned to the Admin must stay identical. *)
  let snapshot_admin () =
    List.map (fun uri -> uri, Yojson.Safe.to_string (admin uri))
      [ "claims"; "digest"; "index"; "log" ]
  in
  let admin_before = snapshot_admin () in
  let refusal fact_id = error_code_exn (member ("facts/" ^ fact_id)) in
  Alcotest.(check int) "a fact a Member may not read answers like one nobody has"
    (refusal ("wf-" ^ String.make 64 '0'))
    (refusal fleets_id);
  let own = "Gantry seven opens at dawn." in
  let own_id = remember (by personal) own in
  let link = "the gantry note refines the pier note" in
  let (_ : WM_types.world_edge) =
    Masc.World_memory_facts.add_edge ~base_path ~now:12.0 ~actor:"curator" ~from_fact_id:own_id
      ~to_fact_id:fleets_id ~kind:Refines ~reason:link
    |> Result.get_ok
  in
  (* The spelling of the scope does not make the note a shared one. *)
  let note = "Salt the north stairs before six." in
  let (_ : string) = remember ~scope:("Keeper:" ^ personal) (by personal) note in
  let personal_entry : WM_types.index_entry =
    Masc.World_memory_index.put ~base_path ~now:12.5 ~actor:"curator"
      { entry_id = "resource:personal-memory"
      ; kind = WM_types.Mcp_resource
      ; title = "Personal Keeper Memory"
      ; uri = ("masc://keepers/" ^ personal ^ "/memory")
      ; summary = "Personal keeper memory"
      ; facets = [ "keeper:" ^ personal ]
      ; sha256 = None
      }
    |> Result.get_ok
  in
  commit_digest ();
  Alcotest.(check (list (pair string string)))
    "admin claims/digest/index/log are unchanged after unshared personal add"
    admin_before (snapshot_admin ());
  check_private_index_batch ~base_path ~personal ~admin ~existing:personal_entry.entry_id;
  let temp_hidden_id = remember (by personal) "Temporary personal note to retract." in
  let (_ : WM_types.world_fact) =
    Masc.World_memory_facts.transition ~base_path ~now:12.8 ~actor:"curator"
      ~fact_id:temp_hidden_id ~to_lifecycle:Molted ~reason:"personal retracted"
    |> Result.get_ok
  in
  commit_digest ();
  Alcotest.(check (list (pair string string)))
    "admin claims/digest/index/log are unchanged after unshared personal retract"
    admin_before (snapshot_admin ());
  let own_fact = "facts/" ^ own_id in
  List.iter
    (fun uri ->
       Alcotest.(check (pair bool bool))
         (uri ^ " tells a Member what her Keeper remembers and not what it is linked to")
         (true, false)
         (tells member uri own, tells member uri link))
    [ "claims"; own_fact ];
  Alcotest.(check bool) "and what it keeps to itself" true (tells member "claims" note);
  let service =
    answer (Masc.Request_principal.of_caller (Masc_test_deps.service_caller personal))
  in
  Alcotest.(check bool) "a service that bears the Keeper's name is told nothing of it" false
    (tells service "claims" own);
  let joint = "Both yards count the same crates." in
  let (_ : string) =
    remember (WM_types.Proposed_by_keepers [ proposal "fleet"; proposal personal ]) joint
  in
  Alcotest.(check (pair bool bool)) "who reads one of two Keepers is not told what both remember"
    (false, false)
    (tells member "claims" joint, tells admin "claims" joint);
  let admin_is_told () =
    List.map (fun uri -> tells admin uri own) [ "claims"; "digest"; own_fact; "log" ]
  in
  Alcotest.(check (list bool)) "an Admin is not told what a person's Keeper remembers"
    [ false; false; false; false ] (admin_is_told ());
  (match
     Authz_keeper.set_readers accounts.zone ~user_id:accounts.worker_user_id
       ~keeper_id:(Result.get_ok (Authz_types.Keeper_id.of_string personal))
       Authz_keeper_event.Shared_pool
   with
   | Ok () -> ()
   | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
  Alcotest.(check (list bool)) "until its owner shares it" [ true; true; true; true ]
    (admin_is_told ());
  Alcotest.(check bool) "with its link to the fleet's fact" true (tells admin own_fact link);
  Alcotest.(check bool) "and what both Keepers remember" true (tells admin "claims" joint);
  Alcotest.(check bool) "and the shared digest leaves out what it keeps to itself" false
    (tells admin "digest" note)

let eio_tests = [
  "message resources filter posts before the limit", `Quick,
    test_posted_message_resources;
  "world memory MCP auth, active-only filtering, and limit clamps", `Quick,
    test_world_memory_mcp_auth_active_only_and_limit_clamps;
  "world memory is cut for its reader", `Quick, test_world_memory_is_cut_for_its_reader;
  "handle initialize", `Quick, test_handle_request_initialize;
  "handle initialize counteroffers a legacy version", `Quick,
    test_handle_request_initialize_counteroffers_legacy_version;
  "handle server/discover advertises 2026", `Quick,
    test_handle_request_server_discover_2026;
  "stdio admission and subscription cancellation", `Quick,
    test_stdio_admission_and_subscription_cancellation;
  "stdio ping is answered during a long tool call", `Quick,
    test_stdio_ping_is_answered_during_a_long_tool_call;
  "stdio cancellation stops a running tool call", `Quick,
    test_stdio_cancellation_stops_a_running_tool_call;
  "stdio task outlives its request but not the server", `Quick,
    test_stdio_task_outlives_its_request_but_not_the_server;
  "stdio requires enabled guard", `Quick, test_stdio_requires_enabled_guard;
  "stdio EOF drains committed response", `Quick,
    test_stdio_eof_drains_committed_response;
  "stdio parent cancel drains external subscription send", `Quick,
    test_stdio_parent_cancel_drains_external_subscription_send;
  "stdio write failure never appends another frame", `Quick,
    test_stdio_write_failure_never_appends_another_frame;
  "subscription retirement keeps drain authority", `Quick,
    test_subscription_retirement_keeps_drain_authority;
  "task subscribers hear every tool that writes the backlog", `Quick,
    test_task_subscribers_hear_every_tool_that_writes_the_backlog;
  "subscription shutdown follows the delivery in flight", `Quick,
    test_subscription_shutdown_follows_the_delivery_in_flight;
  "stdio EOF reports external send failure", `Quick,
    test_stdio_eof_reports_external_send_failure;
  "stdio prior failure precedes drain cancellation", `Quick,
    test_stdio_prior_failure_precedes_drain_cancellation;
  "stdio legacy ping and modern removal", `Quick,
    test_stdio_legacy_ping_and_modern_removal;
  "stdio rejects unissued modern continuations", `Quick,
    test_stdio_rejects_unissued_modern_continuations;
  "stdio modern identity and legacy session isolation", `Quick,
    test_stdio_modern_calls_do_not_reuse_legacy_identity;
  "stdio forwards external credential", `Quick,
    test_stdio_forwards_external_credential;
  "handle tools/list", `Quick, test_handle_request_tools_list;
  "handle tools/list rejects empty cursor", `Quick,
    test_handle_request_tools_list_rejects_empty_cursor;
  "handle tools/list rejects tier field", `Quick,
    test_handle_request_tools_list_rejects_tier_field;
  "handle prompts/list non-empty", `Quick, test_handle_request_prompts_list_non_empty;
  "handle prompts/list cursor", `Quick, test_handle_request_prompts_list_cursor;
  "handle prompts/list cursor with a line end", `Quick,
    test_handle_request_prompts_list_reads_a_cursor_with_a_line_end;
  "handle prompts/list rejects invalid cursor", `Quick,
    test_handle_request_prompts_list_rejects_invalid_cursor;
  "handle prompts/get tool_help", `Quick, test_handle_request_prompts_get_tool_help;
  "handle resources/list includes tool-help", `Quick, test_handle_request_resources_list_includes_tool_help;
  "handle tasks/* routes to the task store", `Quick, test_handle_request_routes_task_methods_to_the_store;
  "handle skills/* routes to the skill catalog", `Quick, test_handle_request_routes_skill_methods_to_the_catalog;
  "tools/call ignores params.task", `Quick, test_tools_call_ignores_params_task;
  "handle resources/list includes wiki pages", `Quick,
    test_handle_request_resources_list_includes_wiki_pages;
  "handle resources/list rejects unknown field", `Quick,
    test_handle_request_resources_list_rejects_unknown_field;
  "handle resources/list paginates", `Quick,
    test_handle_request_resources_list_paginates;
  "listed resource uris have readers", `Quick,
    test_listed_resource_uris_have_readers;
  "handle resources/read tool-help", `Quick, test_handle_request_tool_help_resource_read;
  "handle resources/read matrix", `Quick, test_handle_request_resources_read_matrix;
  "handle resources/read keeper memory readership and health", `Quick,
    test_handle_request_keeper_memory_access_and_readership;
  "a Direct post to a Keeper opens to its owner over MCP", `Quick,
    test_direct_post_to_a_keeper_opens_to_its_owner_over_mcp;
  "handle resources/templates/list rejects invalid cursor", `Quick,
    test_handle_request_resources_templates_rejects_invalid_cursor;
  "handle resources/subscribe requires session", `Quick,
    test_handle_request_resources_subscribe_requires_session;
  "handle resources/subscribe roundtrip", `Quick,
    test_handle_request_resources_subscribe_roundtrip;
  "http stale session reap clears resource subscriptions", `Quick,
    test_http_reap_clears_resource_subscriptions;
  "trimmed URI unsubscribe clears subscription", `Quick,
    test_trimmed_uri_unsubscribe_clears_subscription;
  "a subscription that cannot be read fails no call", `Quick,
    test_a_subscription_that_cannot_be_read_fails_no_call;
  "handle tools/list filters requested names", `Quick,
    test_handle_request_tools_list_rejects_nonstandard_names_filter;
  "handle tools/list managed profile", `Quick,
    test_handle_request_tools_list_managed_profile;
  "handle tools/list operator profile", `Quick,
    test_handle_request_tools_list_operator_profile;
  "handle tools/list include hidden metadata", `Quick,
    test_handle_request_tools_list_include_hidden_metadata;
  "handle tools/list include usage metadata", `Quick,
    test_handle_request_tools_list_include_usage_metadata;
  "tools/list reconciles repeated receipts by agent and execution", `Quick,
    test_tools_list_resolves_execution_receipts;
  "handle tools/list paginates", `Quick, test_handle_request_tools_list_paginates;
  "handle batch request rejected", `Quick, test_handle_request_batch_rejected;
  "handle jsonrpc response returns null", `Quick,
    test_handle_request_jsonrpc_response_returns_null;
  "reject non-operator tool on operator profile", `Quick,
  test_handle_request_tools_call_operator_profile_rejects_non_operator;
  "handle tools/call managed profile rejects hidden claim alias", `Quick,
    test_handle_request_tools_call_managed_profile_rejects_hidden_claim_alias;
  "handle tools/call missing params records duration", `Quick,
    test_handle_request_tools_call_missing_params_records_duration;
  "handle tools/call managed invalid arguments record duration", `Quick,
    test_handle_request_tools_call_managed_invalid_arguments_records_duration;
  "handle tools/call transition claim guidance", `Quick,
    test_handle_request_tools_call_transition_claim_guidance;
  "handle tools/call transition claim requires action", `Quick,
    test_handle_request_tools_call_transition_claim_requires_action;
  (* cache get structured content test removed: cache tools retired (#3640) *)
  "handle tools/call board post structured content", `Quick,
    test_handle_request_tools_call_board_post_structured_content;
  "handle tools/call logs structured MCP details", `Quick,
    test_handle_request_tools_call_logs_structured_mcp_details;
  "handle tools/call records keeper usage for public MCP tool", `Quick,
    test_handle_request_tools_call_records_keeper_usage_for_public_mcp;
  "handle tools/call blocks keeper internal tool", `Quick,
    test_handle_request_tools_call_blocks_keeper_internal_tool;
  "Lane access follows the admitted credential", `Quick,
    test_lane_access_follows_the_admitted_credential;
  "executor authorizes the admitted role without a store read", `Quick,
    test_executor_authorizes_the_admitted_role_without_a_store_read;
  "handle tools/list hides keeper internal tools", `Quick,
    test_handle_request_tools_list_hides_keeper_internal_tools;
  "handle tools/call rejects keeper internal execute", `Quick,
    test_handle_request_tools_call_rejects_keeper_internal_execute;
  "handle invalid json", `Quick, test_handle_request_invalid_json;
  "handle method not found", `Quick, test_handle_request_method_not_found;
  "explicit agent_name not overridden", `Quick, test_execute_tool_explicit_agent_name_not_overridden;
  "tool-domain agent_name does not reuse bound nickname", `Quick,
    test_execute_tool_domain_agent_name_does_not_reuse_joined_nickname;
  "generated agent_name uses the credential identity", `Quick,
    test_execute_tool_generated_agent_name_uses_the_credential_identity;
  "internal _agent_name is caller identity", `Quick,
    test_execute_tool_internal_agent_name_is_caller_identity;
  "explicit generated alias claim_next not rewritten by the credential", `Quick,
    test_execute_tool_explicit_generated_alias_claim_next_not_rewritten_by_credential;
  "hyphenated generated alias claim_next rejected without mutation", `Quick,
    test_execute_tool_hyphenated_generated_alias_claim_next_rejected_without_mutation;
  "keeper task tool answers the routing refusal before its arguments", `Quick,
    test_execute_tool_keeper_task_routing_refusal_before_arguments;
  "code query tool answers the routing refusal before its arguments", `Quick,
    test_execute_tool_code_query_routing_refusal_before_arguments;
  "add_task admin credential works without join", `Quick,
    test_execute_tool_add_task_with_admin_credential_without_join;
  "without mcp session names the credential owner", `Quick,
    test_execute_tool_without_mcp_session_names_the_credential_owner;
  "broadcast stores the external credential origin", `Quick,
    test_broadcast_records_external_credential_origin;
  "a managed projection runs under the door's name", `Quick,
    test_managed_projection_runs_under_the_doors_name;
  "a blank agent name does not keep a written author", `Quick,
    test_blank_agent_name_does_not_keep_a_written_author;
]

let () =
  Alcotest.run "Mcp_server_eio" [
    "state", state_tests;
    "protocol", protocol_tests;
    "response", response_tests;
    "eio", eio_tests;
  ]
