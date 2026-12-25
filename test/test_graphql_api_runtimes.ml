open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions

module Graphql_mounted_fields = Masc.Graphql_mounted_fields

module Graphql_api = Masc.Graphql_api
module Graphql_node_ref = Masc.Graphql_node_ref
module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

module Runtime_probe_view = Masc.Runtime_probe_view

let write_event_bus_contracts bus =
  let module Metrics = Masc.Otel_metric_store in
  let labels capacity =
    [ "bus", bus
    ; "purpose", "projection"
    ; "capacity", string_of_int capacity
    ; "overflow", "drop_oldest"
    ]
  in
  Metrics.set_gauge Metrics.metric_bus_subscribers ~labels:[ "bus", bus ] 3.;
  Metrics.set_gauge Metrics.metric_bus_subscriber_depth ~labels:(labels 16) 2.;
  Metrics.set_gauge Metrics.metric_bus_subscriber_depth ~labels:(labels 32) 4.;
  Metrics.inc_counter Metrics.metric_bus_subscriber_dropped
    ~labels:(List.rev (labels 16)) ~delta:0. ();
  Metrics.set_gauge Metrics.metric_agent_core_bus_capacity
    ~labels:(List.rev (labels 32)) 64.

let check_event_bus_contracts bus snapshot =
  let open Yojson.Safe.Util in
  let buses = snapshot |> member "eventBus" |> to_list in
  let row = List.find (fun row -> row |> member "bus" |> to_string = bus) buses in
  let contracts =
    row |> member "contracts" |> to_list
    |> List.map (fun c ->
           ( (c |> member "capacity" |> to_int, c |> member "depth" |> to_int)
           , ( c |> member "droppedTotal" |> to_int_option
             , c |> member "capacityTotal" |> to_int_option ) ))
  in
  Alcotest.(check (list (pair (pair int int) (pair (option int) (option int)))))
    "join all labels in any order and preserve zero, missing and contract order"
    [ (16, 2), (Some 0, None); (32, 4), (None, Some 64) ] contracts

(* 16. Query.runtimeObservables serves all sampled metric families, decimal-string store
       byte counts, partial/unavailable enum reasons, and RBAC denies Player. *)
let test_runtime_observables_query_and_coverage () =
  List.iter
    (fun (s : Otel_metrics.sample) ->
      Alcotest.(check bool)
        ("sample " ^ s.name ^ " is served")
        true
        (List.exists (String.equal s.name)
           Graphql_mounted_fields.runtime_observable_served_metric_names))
    (Masc.Otel_runtime_observables.For_testing.samples ());
  with_workspace @@ fun ~base_path ~config ->
  let obs_root = Filename.concat base_path "obs-root" in
  let logs_dir = Filename.concat obs_root "logs" in
  let depth_segments = List.init 34 (fun _ -> "child") in
  let deepest_dir =
    List.fold_left Filename.concat (Filename.concat obs_root "telemetry")
      depth_segments
  in
  mkdir_p logs_dir;
  mkdir_p deepest_dir;
  write_raw (Filename.concat logs_dir "runtime.log") "1234567890";
  write_raw (Filename.concat deepest_dir "hidden") "x";
  let blob_link = Filename.concat obs_root "tool_blobs" in
  Unix.symlink logs_dir blob_link;
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists blob_link then Unix.unlink blob_link)
    (fun () ->
      Masc.Otel_runtime_observables.For_testing.reset_store_cache ();
      let before =
        exec_ok ~config ~allow_mutations:false
          "{ runtimeObservables { providerDiagnosticFailuresTotal } }" in
      let fields = Yojson.Safe.Util.(before |> member "data" |> member "runtimeObservables" |> to_assoc) in
      Alcotest.(check bool) "the provider counter is present but unobserved before startup" true
        (List.assoc_opt "providerDiagnosticFailuresTotal" fields = Some `Null);
      ignore
        (Masc.Otel_runtime_observables.For_testing.write_samples_to_store
           ~elapsed:(fun () -> 50.0) ~wall_time:(fun () -> 50.0)
           ~masc_root:obs_root ()
          : int);
      let bus = "runtime-observables-projection" in
      write_event_bus_contracts bus;
      let query =
        {|{
            runtimeObservables {
              lastWriteUnixtime
              ageSeconds
              consoleSink { queueDepth droppedTotal }
              transitionAudit { queueDepth }
              fd {
                open
                limit
                activeOperations { kind count }
                resourceErrors { kind error count }
              }
              stores {
                store
                observedAt
                read {
                  __typename
                  ... on RuntimeStoreComplete { bytes files }
                  ... on RuntimeStorePartial { observedBytes observedFiles reasons }
                  ... on RuntimeStoreMissing { missing }
                  ... on RuntimeStoreUnavailable { reason }
                }
              }
              eventBus {
                bus
                subscribers
                contracts { purpose capacity overflow depth droppedTotal capacityTotal }
              }
              pool { idle inflight reuseTotal evictTotal evictFailureTotal createTotal }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let snap =
        exec_ok ~config ~allow_mutations:false query
        |> member "data" |> member "runtimeObservables"
      in
      Alcotest.(check bool) "lastWriteUnixtime > 0" true
        ((snap |> member "lastWriteUnixtime" |> to_float) > 0.0);
      Alcotest.(check bool) "ageSeconds >= 0" true
        ((snap |> member "ageSeconds" |> to_float) >= 0.0);
      check_event_bus_contracts bus snap;
      let stores = snap |> member "stores" |> to_list in
      let find_store name =
        match
          List.find_opt
            (fun s -> String.equal (s |> member "store" |> to_string) name)
            stores
        with
        | Some s -> s |> member "read"
        | None -> Alcotest.failf "missing store %s" name
      in
      let logs_read = find_store "logs" in
      Alcotest.(check string) "logs complete" "RuntimeStoreComplete"
        (logs_read |> member "__typename" |> to_string);
      Alcotest.(check string) "logs bytes as decimal string" "10"
        (logs_read |> member "bytes" |> to_string);
      Alcotest.(check int) "logs files" 1
        (logs_read |> member "files" |> to_int);
      let telemetry_read = find_store "telemetry" in
      Alcotest.(check string) "telemetry partial" "RuntimeStorePartial"
        (telemetry_read |> member "__typename" |> to_string);
      Alcotest.(check string) "telemetry observedBytes string" "0"
        (telemetry_read |> member "observedBytes" |> to_string);
      Alcotest.(check (list string)) "telemetry reason DEPTH_LIMIT"
        [ "DEPTH_LIMIT" ]
        (telemetry_read |> member "reasons" |> to_list |> List.map to_string);
      let blobs_read = find_store "tool_blobs" in
      Alcotest.(check string) "tool_blobs unavailable" "RuntimeStoreUnavailable"
        (blobs_read |> member "__typename" |> to_string);
      Alcotest.(check string) "tool_blobs reason NOT_A_DIRECTORY"
        "NOT_A_DIRECTORY"
        (blobs_read |> member "reason" |> to_string);
      let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
      let player = { worker with Auth_gate.role = Masc_domain.Player } in
      List.iter
        (fun (label, q) ->
          let denied = exec_ok ~config ~caller:player q in
          let errs = denied |> member "errors" |> to_list in
          Alcotest.(check bool)
            ("player denied on Query." ^ label)
            true (List.length errs >= 1))
        [ ("verificationRuns", "{ verificationRuns { __typename } }")
        ; ("verificationRocq", "{ verificationRocq { generatedAt } }")
        ; ( "verificationRequests"
          , "{ verificationRequests(view: ALL) { truncated } }" )
        ; ("goalVerificationRuns", "{ goalVerificationRuns { generatedAt } }")
        ; ("runtimeObservables", "{ runtimeObservables { lastWriteUnixtime } }")
        ; ("dashboardShell", "{ dashboardShell { generatedAt } }")
        ])

(* 12. mcpClients sorts by name, preserves timestamp provenance (Agent_record vs
      Workspace_state), and resolves McpClient via Relay node(id:). *)
let test_mcp_clients_and_node_roundtrip () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let agents_dir = Workspace.agents_dir config in
  if not (Sys.file_exists agents_dir) then Unix.mkdir agents_dir 0o755;
  let meta : Masc_domain.agent_meta =
    {
      session_id = "sess-z";
      agent_type = "mcp";
      pid = None;
      hostname = None;
      tty = None;
      parent_task = None;
      keeper_name = Some "mcp-fixture-keeper";
      keeper_id = Some "keeper-1";
    }
  in
  let z_agent : Masc_domain.agent =
    {
      id = None;
      name = "z-agent";
      agent_type = "mcp";
      status = Masc_domain.Busy;
      capabilities = [ "code"; "review" ];
      current_task = Some "task-42";
      session_bound_at = "2026-12-07T09:00:00Z";
      last_seen = "2026-12-07T09:05:00Z";
      meta = Some meta;
    }
  in
  write_raw
    (Filename.concat agents_dir "z-agent.json")
    (Yojson.Safe.to_string (Masc_domain.agent_to_yojson z_agent));
  let ws_state = Workspace.read_state config in
  Workspace.write_state config
    { ws_state with Masc_domain.active_agents = [ "a-state-only" ] };
  let query =
    {|{
        mcpClients {
          generatedAt
          readFailures
          clients {
            id
            name
            agentType
            keeperName
            keeperId
            status
            source
            currentTask
            sessionBoundAt
            lastSeen
            capabilities
          }
        }
      }|}
  in
  let json = exec_ok ~config query in
  let open Yojson.Safe.Util in
  let snap = json |> member "data" |> member "mcpClients" in
  Alcotest.(check bool)
    "generatedAt non-empty" true
    (String.length (snap |> member "generatedAt" |> to_string) > 0);
  let clients = snap |> member "clients" |> to_list in
  let names = List.map (fun c -> c |> member "name" |> to_string) clients in
  Alcotest.(check (list string))
    "clients sorted ascending" [ "a-state-only"; "z-agent" ] names;
  let state_row = List.nth clients 0 in
  Alcotest.(check string)
    "state-only source" "WORKSPACE_STATE"
    (state_row |> member "source" |> to_string);
  Alcotest.(check bool)
    "state-only sessionBoundAt null" true
    (state_row |> member "sessionBoundAt" = `Null);
  Alcotest.(check bool)
    "state-only lastSeen null" true
    (state_row |> member "lastSeen" = `Null);
  let record_row = List.nth clients 1 in
  let expected_id =
    Graphql_node_ref.(encode (Mcp_client "z-agent"))
  in
  Alcotest.(check string) "record id" expected_id (record_row |> member "id" |> to_string);
  Alcotest.(check string) "record status" "BUSY" (record_row |> member "status" |> to_string);
  Alcotest.(check string) "record source" "AGENT_RECORD" (record_row |> member "source" |> to_string);
  Alcotest.(check string) "record keeperName" "mcp-fixture-keeper" (record_row |> member "keeperName" |> to_string);
  Alcotest.(check string) "record keeperId" "keeper-1" (record_row |> member "keeperId" |> to_string);
  Alcotest.(check string) "record currentTask" "task-42" (record_row |> member "currentTask" |> to_string);
  Alcotest.(check string)
    "record sessionBoundAt" "2026-12-07T09:00:00Z"
    (record_row |> member "sessionBoundAt" |> to_string);
  Alcotest.(check string)
    "record lastSeen" "2026-12-07T09:05:00Z"
    (record_row |> member "lastSeen" |> to_string);
  Alcotest.(check (list string))
    "record capabilities" [ "code"; "review" ]
    (record_row |> member "capabilities" |> to_list |> List.map to_string);
  let node_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String expected_id) ])
      {|query NodeMcp($id: ID!) {
          node(id: $id) {
            __typename
            id
            ... on McpClient { name status source }
          }
        }|}
  in
  let node = node_json |> member "data" |> member "node" in
  Alcotest.(check string) "node typename" "McpClient" (node |> member "__typename" |> to_string);
  Alcotest.(check string) "node name" "z-agent" (node |> member "name" |> to_string);
  Alcotest.(check string) "node status" "BUSY" (node |> member "status" |> to_string);
  let missing_id =
    Graphql_node_ref.(encode (Mcp_client "no-such-agent"))
  in
  let missing_json =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("id", `String missing_id) ])
      "query NodeMissing($id: ID!) { node(id: $id) { id } }"
  in
  Alcotest.(check bool)
    "missing McpClient node is null" true
    (missing_json |> member "data" |> member "node" = `Null);
  write_raw (Filename.concat agents_dir "private-agent.json") "{";
  let partial = exec_ok ~config query |> member "data" |> member "mcpClients" in
  let failures = partial |> member "readFailures" |> to_list |> List.map to_string in
  Alcotest.(check int) "one incomplete source" 1 (List.length failures);
  Alcotest.(check bool) "no private file path" false
    (List.exists (fun s -> String_util.contains_substring s "private-agent.json" || String_util.contains_substring s agents_dir) failures);
  Alcotest.(check bool) "the remaining node is still resolvable" true
    (partial |> member "clients" |> to_list
     |> List.exists (fun row -> member "id" row = `String expected_id));
  let read_node id =
    exec_ok ~config ~variables_json:(`Assoc [ "id", `String id ])
      "query RosterNode($id: ID!) { node(id: $id) { id } }"
  in
  Alcotest.(check bool) "existing client resolves despite a damaged neighbour" true
    (read_node expected_id |> member "data" |> member "node" |> member "id" = `String expected_id);
  let unavailable = read_node missing_id in
  Alcotest.(check (list string)) "incomplete lookup reports the source failure" failures
    (unavailable |> member "errors" |> to_list |> List.map (fun err -> member "message" err |> to_string));
  Alcotest.(check bool) "failed node is null" true
    (unavailable |> member "data" |> member "node" = `Null)

(* Query.providerAccounts reads the accounts of the person the caller is, so
   it needs the authorization state of the request and a membership in it.
   A Player and a service are refused at the gate, and a person the state
   does not know fails with that, not as an empty list. *)
let test_provider_accounts_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{ providerAccounts { accounts { providerAccountId integrationId kind blocked } runtimes { runtimeId providerAccountId model effort thinking unread } } }|}
  in
  let open Yojson.Safe.Util in
  let ask ?authz_state caller =
    let response =
      Graphql_api.handle_query ~config ~caller ?authz_state ~query ()
    in
    Yojson.Safe.from_string response.body
  in
  let errors answer = answer |> member "errors" |> to_list in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let unknown_person = ask ~authz_state:Authz_state.empty worker in
  Alcotest.(check bool)
    "a person the state has no membership for is an error, not an empty list"
    true
    (List.exists
       (fun e ->
         to_string_option (member "message" e)
         = Some
             (Masc.Provider_accounts_view.error_message
                Masc.Provider_accounts_view.No_membership))
       (errors unknown_person));
  Alcotest.(check bool) "an entry point that supplied no state fails closed" true
    (List.length (errors (ask worker)) >= 1);
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let service =
    { worker with
      Auth_gate.principal =
        Authz_types.Principal.Service
          (id_or_fail "service_id" (Authz_types.Service_id.of_string "svc-gql-1"))
    }
  in
  List.iter
    (fun (label, caller) ->
      let denied = ask ~authz_state:Authz_state.empty caller in
      Alcotest.(check bool)
        (label ^ " is refused") true
        (List.length (errors denied) >= 1))
    [ ("a Player", player); ("a service", service) ];
  Alcotest.(check bool) "the field is gated by Owns_provider" true
    (List.exists
       (fun (p, f, g) ->
         p = "Query" && f = "providerAccounts" && g = Graphql_field_permissions.Owns_provider)
       Graphql_field_permissions.field_permissions)

let credential_state_name : Runtime_credential_state.t -> string = function
  | Configured -> "CONFIGURED"
  | Not_required -> "NOT_REQUIRED"
  | Client_managed -> "CLIENT_MANAGED"
  | Person_scoped -> "PERSON_SCOPED"
  | Missing -> "MISSING"
  | Unconfigured -> "UNCONFIGURED"

(* Query.runtimeResolved renders the loaded runtime state typed: the same
   runtimes and lanes the view reads, a credential state per runtime, and a
   standing that names a state. The
   assigned order names its account, so it is called as written, beside the
   order that starts where the service says. *)
let runtime_resolved_toml =
  "[providers.rr_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.rr_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.assignments]\n\
   assigned = \"codex\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.codex]\n\
   steps = [{ service = \"codex\", model = \"sol\", accounts = [\"rr_codex\"] }]\n\
   \n\
   [runtime.orders.spread]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }, { service = \"codex\", model = \"sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex]\n\
   start = \"by_keeper\"\n\
   \n\
   [runtime.services.codex.models.sol]\n\
   max-context = 400000\n"

let test_runtime_resolved_review_model_catalog () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) @@ fun () ->
  let config_path = Filename.concat base_path "runtime.toml" in
  write_raw config_path
    {|[runtime]
default = "main"

[providers.agy_rev]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"

[providers.agy_low]
protocol = "acp"
driver = "antigravity"
command = "/usr/bin/true"

[providers.http_missing]
protocol = "messages-http"
catalog-provider = "claude"
endpoint = "https://api.anthropic.com"
credentials = { type = "env", key = "MASC_TEST_MISSING_REVIEW_KEY_XYZ" }

[runtime.orders.main]
steps = [
  { service = "antigravity", model = "gemini-4-neon-high", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-hydrogen-xhigh", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-argon-high", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-carbon-xhigh", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-other", accounts = ["agy_rev"] },
  { service = "antigravity", model = "default", accounts = ["agy_rev"] },
  { service = "antigravity", model = "gemini-4-neon", effort = "low", accounts = ["agy_low"] },
  { service = "antigravity", model = "gemini-4-carbon-high", effort = "low", accounts = ["agy_low"] },
  { service = "claude", model = "claude-opus-5-6", accounts = ["http_missing"] },
]

[runtime.services.antigravity.models.gemini-4-neon-high]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-hydrogen-xhigh]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-argon-high]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-carbon-xhigh]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-other]
max-context = 1048576

[runtime.services.antigravity.models.default]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-neon]
max-context = 1048576

[runtime.services.antigravity.models.gemini-4-carbon-high]
max-context = 1048576
|};
  ok_or_fail "load review catalog fixture" (Runtime.init_default ~config_path);
  let open Yojson.Safe.Util in
  let resolved =
    exec_ok ~config
      {|{
          runtimeResolved {
            runtimes {
              runtimeId
              reviewModel {
                modelIdentity
                displayLabel
                status
              }
            }
            reviewModelCatalog {
              families { modelIdentity variantModelIds }
              unspecifiedModels
            }
          }
        }|}
    |> member "data"
    |> member "runtimeResolved"
  in
  let runtimes = resolved |> member "runtimes" |> to_list in
  let row id = List.find (fun r -> member "runtimeId" r |> to_string = id) runtimes in
  let check_rm id ~identity ~label ~status =
    let r = row id in
    let rm = member "reviewModel" r in
    Alcotest.(check string) (id ^ " modelIdentity") identity (rm |> member "modelIdentity" |> to_string);
    Alcotest.(check string) (id ^ " displayLabel") label (rm |> member "displayLabel" |> to_string);
    Alcotest.(check string) (id ^ " status") status (rm |> member "status" |> to_string)
  in
  check_rm "agy_rev.gemini-4-neon-high" ~identity:"gemini-4-neon"
    ~label:"gemini-4-neon high" ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-hydrogen-xhigh" ~identity:"gemini-4-hydrogen"
    ~label:"gemini-4-hydrogen xhigh" ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-argon-high" ~identity:"gemini-4-argon"
    ~label:"gemini-4-argon high" ~status:"ELIGIBLE";
  check_rm "agy_rev.gemini-4-carbon-xhigh" ~identity:"gemini-4-carbon"
    ~label:"gemini-4-carbon xhigh" ~status:"EFFORT_INVALID";
  check_rm "agy_rev.gemini-4-other" ~identity:"gemini-4-other"
    ~label:"gemini-4-other" ~status:"MODEL_UNSUPPORTED";
  check_rm "agy_rev.default" ~identity:"default"
    ~label:"default" ~status:"MODEL_UNSPECIFIED";
  check_rm "agy_low.gemini-4-neon-low" ~identity:"gemini-4-neon"
    ~label:"gemini-4-neon low" ~status:"ELIGIBLE";
  check_rm "agy_low.gemini-4-carbon-high-low" ~identity:"gemini-4-carbon"
    ~label:"gemini-4-carbon high" ~status:"EFFORT_INVALID";
  check_rm "http_missing.claude-opus-5-6" ~identity:"claude-opus-5-6"
    ~label:"claude-opus-5-6" ~status:"ELIGIBLE";
  let catalog = member "reviewModelCatalog" resolved in
  let family_ids =
    catalog |> member "families" |> to_list
    |> List.map (fun f -> member "modelIdentity" f |> to_string)
  in
  List.iter
    (fun expected ->
       Alcotest.(check bool) ("catalog family includes " ^ expected) true
         (List.mem expected family_ids))
    [ "gemini-4-neon"; "gemini-4-carbon"; "gemini-4-hydrogen"; "gemini-4-argon" ];
  let unspecified =
    catalog |> member "unspecifiedModels" |> to_list |> List.map to_string
  in
  Alcotest.(check (list string)) "unspecifiedModels" [ "default"; "auto" ] unspecified

let test_runtime_resolved_query () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime_quota_window.reset_for_testing ();
      Option.iter
        (fun scope -> Runtime_credential_refusal.note_answered ~scope)
        (Runtime.quota_scope_of_runtime_id "rr_claude.sonnet");
      Runtime_config_commit.For_testing.restore saved)
    (fun () ->
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_resolved_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let refused_at = Unix.gettimeofday () in
      let resets_at = refused_at +. 3600. in
      (match Runtime.get_runtime_by_id "rr_claude.sonnet" with
       | Some rt ->
           Runtime_candidate_backpressure.note_unstarted_answer
             ~candidate:rt.candidate_backpressure;
           Runtime_credential_refusal.note_refused
             ~scope:(Runtime_instance.quota_scope_of_runtime rt)
             ~at:refused_at Runtime_credential_refusal.Credential_rejected
       | None -> Alcotest.fail "rr_claude.sonnet should be loaded");
      (match Runtime.get_runtime_by_id "rr_codex.sol" with
       | Some rt ->
           Runtime_quota_window.note_exhausted
             ~scope:(Runtime_instance.quota_scope_of_runtime rt)
             ~source:Runtime_quota_window.Provider_quota_refused
             ~resets_at;
           Runtime_candidate_backpressure.note_failed_attempt
             ~candidate:rt.candidate_backpressure
             ~failure:Runtime_candidate_backpressure.Provider_timeout
             ~recorded_by:
               (Runtime_candidate_backpressure.keeper_recorder
                  ~keeper_name:"assigned")
       | None -> Alcotest.fail "rr_codex.sol should be loaded");
      let query =
        {|{
            runtimeResolved {
              generatedAt
              runtimes {
                runtimeId
                provider
                providerId
                model
                declaredReasoningEffort
                exactSlotKind
                isLocal
                credentialState
                reviewModel {
                  modelIdentity
                  displayLabel
                  status
                }
                supportsImageInput
                supportsImageOutput
                standing { state cause until { at by } }
                admission { scope declaredMax enforcedForRuntime slots { maxSlots } }
                effectiveMaxContext
                maxOutputTokens
                lastAnsweredAt
                accountFactNotedAt
                quotaRest { cause resetStated until }
                failedAttempt { notedAt failure recordedBy }
              }
              lanes { laneId runtimeIds order }
              reviewModelCatalog {
                families { modelIdentity variantModelIds }
                unspecifiedModels
              }
              exactLanes {
                __typename
                ... on RuntimeExactLanesRead {
                  lanes { laneId runtimeIds }
                }
                ... on RuntimeExactLanesUnavailable {
                  reason
                }
              }
              assignments {
                keeper
                resolved {
                  __typename
                  ... on RuntimeAssignmentLane { laneId }
                  ... on RuntimeAssignmentMissing { missing }
                }
              }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let json = exec_ok ~config ~allow_mutations:false query in
      Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
      let resolved = json |> member "data" |> member "runtimeResolved" in
      let view = Masc.Runtime_resolved_view.load ~now:0. ~config in
      let runtimes = resolved |> member "runtimes" |> to_list in
      Alcotest.(check (list string)) "runtimes are the loaded ones, in order"
        (List.map
           (fun (r : Masc.Runtime_resolved_view.runtime) -> r.runtime_id)
           view.runtimes)
        (List.map (fun r -> r |> member "runtimeId" |> to_string) runtimes);
      Alcotest.(check bool) "the fixture loads two runtimes" true
        (List.length runtimes = 2);
      List.iter
        (fun (r : Masc.Runtime_resolved_view.runtime) ->
          let row =
            List.find
              (fun x -> member "runtimeId" x |> to_string = r.runtime_id)
              runtimes
          in
          Alcotest.(check string) (r.runtime_id ^ " exactSlotKind: an official client is a CLI slot") "CLI"
            (row |> member "exactSlotKind" |> to_string);
          Alcotest.(check string) (r.runtime_id ^ " credentialState")
            (credential_state_name r.credential_state)
            (row |> member "credentialState" |> to_string);
          Alcotest.(check string) (r.runtime_id ^ " reviewModel.modelIdentity")
            r.review_model.model_identity
            (row |> member "reviewModel" |> member "modelIdentity" |> to_string);
          Alcotest.(check bool) (r.runtime_id ^ " has no API admission") true
            (member "admission" row = `Null);
          Alcotest.(check int) (r.runtime_id ^ " effectiveMaxContext")
            r.effective_max_context
            (row |> member "effectiveMaxContext" |> to_int);
          Alcotest.(check (option int)) (r.runtime_id ^ " maxOutputTokens")
            r.max_output_tokens
            (row |> member "maxOutputTokens" |> to_int_option);
          Alcotest.(check bool) (r.runtime_id ^ " standing names a state") true
            (List.mem
               (row |> member "standing" |> member "state" |> to_string)
               [ "BLOCKED_ACCOUNT"; "DEFERRED"; "BLOCKED"; "VERIFIED"; "UNVERIFIED" ]))
        view.runtimes;
      let claude_row =
        List.find
          (fun x -> member "runtimeId" x |> to_string = "rr_claude.sonnet")
          runtimes
      in
      Alcotest.(check int) "rr_claude.sonnet effectiveMaxContext" 200_000
        (claude_row |> member "effectiveMaxContext" |> to_int);
      Alcotest.(check bool) "rr_claude.sonnet records lastAnsweredAt" true
        (Option.is_some (claude_row |> member "lastAnsweredAt" |> to_float_option));
      Alcotest.(check (option (float 0.001)))
        "rr_claude.sonnet accountFactNotedAt is when its account refused"
        (Some refused_at)
        (claude_row |> member "accountFactNotedAt" |> to_float_option);
      Alcotest.(check bool) "rr_claude.sonnet has no quotaRest" true
        (member "quotaRest" claude_row = `Null);
      Alcotest.(check bool) "rr_claude.sonnet has no failedAttempt" true
        (member "failedAttempt" claude_row = `Null);
      let codex_row =
        List.find
          (fun x -> member "runtimeId" x |> to_string = "rr_codex.sol")
          runtimes
      in
      Alcotest.(check int) "rr_codex.sol effectiveMaxContext" 400_000
        (codex_row |> member "effectiveMaxContext" |> to_int);
      Alcotest.(check bool) "rr_codex.sol has no lastAnsweredAt" true
        (member "lastAnsweredAt" codex_row = `Null);
      let quota_rest = member "quotaRest" codex_row in
      Alcotest.(check string) "rr_codex.sol quotaRest cause"
        "PROVIDER_QUOTA_REFUSED"
        (quota_rest |> member "cause" |> to_string);
      Alcotest.(check bool) "rr_codex.sol quotaRest resetStated" true
        (quota_rest |> member "resetStated" |> to_bool);
      Alcotest.(check (float 0.001)) "rr_codex.sol quotaRest until" resets_at
        (quota_rest |> member "until" |> to_float);
      let failed_attempt = member "failedAttempt" codex_row in
      Alcotest.(check bool) "rr_codex.sol failedAttempt notedAt is positive"
        true
        (failed_attempt |> member "notedAt" |> to_float > 0.0);
      Alcotest.(check string) "rr_codex.sol failedAttempt failure"
        "PROVIDER_TIMEOUT"
        (failed_attempt |> member "failure" |> to_string);
      Alcotest.(check string) "rr_codex.sol failedAttempt recordedBy"
        "assigned"
        (failed_attempt |> member "recordedBy" |> to_string);
      let exact_typename =
        resolved |> member "exactLanes" |> member "__typename" |> to_string
      in
      Alcotest.(check bool) "exactLanes resolves to union member" true
        (List.mem exact_typename
           [ "RuntimeExactLanesRead"; "RuntimeExactLanesUnavailable" ]);
      let assignments = resolved |> member "assignments" |> to_list in
      let assigned_row =
        List.find
          (fun a -> member "keeper" a |> to_string = "assigned")
          assignments
      in
      let assigned_resolved = member "resolved" assigned_row in
      Alcotest.(check string) "assigned resolves to RuntimeAssignmentLane"
        "RuntimeAssignmentLane"
        (assigned_resolved |> member "__typename" |> to_string);
      Alcotest.(check string) "assigned laneId" "codex"
        (assigned_resolved |> member "laneId" |> to_string);
      let lanes = resolved |> member "lanes" |> to_list in
      Alcotest.(check (list (pair string (list string))))
        "lanes are the orders of the settings"
        (List.map
           (fun (l : Masc.Runtime_resolved_view.lane) ->
             l.lane_id, l.runtime_ids)
           view.lanes)
        (List.map
           (fun l ->
             ( l |> member "laneId" |> to_string
             , l |> member "runtimeIds" |> to_list |> List.map to_string ))
           lanes);
      Alcotest.(check bool) "the assignment's lane is listed" true
        (List.exists
           (fun l -> l |> member "runtimeIds" |> to_list |> List.map to_string = [ "rr_codex.sol" ])
           lanes);
      Alcotest.(check (list (pair string string)))
        "each lane names the order the view walks it in"
        (List.map
           (fun (l : Masc.Runtime_resolved_view.lane) ->
             ( l.lane_id
             , match l.order with
               | Masc.Runtime_resolved_view.Fixed -> "FIXED"
               | Masc.Runtime_resolved_view.Spread_by_keeper -> "SPREAD_BY_KEEPER" ))
           view.lanes)
        (List.map
           (fun l -> (l |> member "laneId" |> to_string, l |> member "order" |> to_string))
           lanes);
      Alcotest.(check (option string)) "the spread lane is spread" (Some "SPREAD_BY_KEEPER")
        (List.find_map
           (fun l ->
             if String.equal (l |> member "laneId" |> to_string) "spread"
             then Some (l |> member "order" |> to_string)
             else None)
           lanes))

(* Query.runtimeProbe hands the probe the server's loop last found over as
   typed fields: the refresh state, the overall status, each provider's outcome
   and its transport are enum values, a provider that was not asked says
   reachable null, the value's age is null before a probe has landed, and
   [force] reaches the reader as the caller wrote it (inline, as a variable, or
   left out, which is false). A caller without CanReadState, and an entry point
   that supplied no reader, get an error and the reader is never asked. *)
let test_runtime_probe_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let provider runtime_id ~transport ~status ~http_status ~latency_ms ~error :
      Runtime_probe_view.provider =
    { runtime_id
    ; provider_id = "p-" ^ runtime_id
    ; provider_display_name = "Provider"
    ; model_id = "m"
    ; model_api_name = "m-api"
    ; protocol = "openai"
    ; runtime_kind = "http"
    ; transport
    ; auth_kind = "env"
    ; credential_required = true
    ; auth_present = true
    ; status
    ; http_status
    ; latency_ms
    ; model_count = None
    ; content_type = None
    ; downloaded_bytes = None
    ; endpoint_url = None
    ; probe_url = None
    ; error
    ; checked_at = "2026-12-12T00:00:00Z"
    }
  in
  let probe =
    Runtime_probe_view.probe_of_providers
      ~source:"runtime.toml"
      ~checked_at:"2026-12-12T00:00:00Z"
      ~default_runtime_id:(Some "rt-up")
      [ provider "rt-up" ~transport:Runtime_probe_view.Http
          ~status:Runtime_probe_view.Reachable
          ~http_status:(Some 200) ~latency_ms:(Some 12.5) ~error:None
      ; provider "rt-down" ~transport:Runtime_probe_view.Http
          ~status:Runtime_probe_view.Network_error
          ~http_status:None ~latency_ms:(Some 5000.0)
          ~error:(Some "connection refused")
      ; provider "rt-cli" ~transport:Runtime_probe_view.Cli
          ~status:Runtime_probe_view.Skipped_cli
          ~http_status:None ~latency_ms:None ~error:None
      ]
  in
  let asked = ref [] in
  let reader ~force : Runtime_probe_view.envelope =
    asked := force :: !asked;
    { generated_at = "2026-12-12T00:00:01Z"
    ; refreshed_at_unix = Some 1790000000.0
    ; cache_ttl_sec = 30.0
    ; cache_age_sec = (if force then None else Some 12.5)
    ; cache_hit = not force
    ; refresh_state =
        (if force then Runtime_probe_view.Refresh_warming_up
         else Runtime_probe_view.Refresh_fresh)
    ; probe
    }
  in
  let selection =
    "generatedAt cacheTtlSec cacheAgeSec cacheHit refreshState probe { status \
     probeOk summary { runtimes probed reachable failed skipped \
     defaultRuntimeId } providers { runtimeId transport status reachable \
     httpStatus latencyMs error checkedAt } errors observations limitations }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let answered =
    exec_ok ~config ~runtime_probe:reader
      (Printf.sprintf "{ runtimeProbe { %s } }" selection)
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  let read = answered |> member "data" |> member "runtimeProbe" in
  let found = read |> member "probe" in
  Alcotest.(check (list bool)) "a read that does not say force is not forced"
    [ false ] !asked;
  Alcotest.(check string) "the refresh state is an enum value" "FRESH"
    (read |> member "refreshState" |> to_string);
  Alcotest.(check (float 0.0)) "the age is the reader's" 12.5
    (read |> member "cacheAgeSec" |> to_float);
  Alcotest.(check bool) "cacheHit is the reader's" true
    (read |> member "cacheHit" |> to_bool);
  Alcotest.(check string) "some failed and one answered is degraded" "DEGRADED"
    (found |> member "status" |> to_string);
  Alcotest.(check bool) "a failure clears probeOk" false
    (found |> member "probeOk" |> to_bool);
  let summary = found |> member "summary" in
  Alcotest.(check (list int)) "the counts the view derived"
    [ 3; 2; 1; 1; 1 ]
    (List.map
       (fun k -> summary |> member k |> to_int)
       [ "runtimes"; "probed"; "reachable"; "failed"; "skipped" ]);
  Alcotest.(check string) "the default runtime" "rt-up"
    (summary |> member "defaultRuntimeId" |> to_string);
  let by_id id =
    List.find
      (fun p -> p |> member "runtimeId" |> to_string = id)
      (found |> member "providers" |> to_list)
  in
  let up = by_id "rt-up" and down = by_id "rt-down" and cli = by_id "rt-cli" in
  Alcotest.(check string) "a provider's outcome is an enum value" "REACHABLE"
    (up |> member "status" |> to_string);
  Alcotest.(check int) "its http status" 200 (up |> member "httpStatus" |> to_int);
  Alcotest.(check string) "a refused connection" "NETWORK_ERROR"
    (down |> member "status" |> to_string);
  Alcotest.(check bool) "a failed provider says reachable false" true
    (down |> member "reachable" = `Bool false);
  Alcotest.(check string) "the error text" "connection refused"
    (down |> member "error" |> to_string);
  Alcotest.(check string) "the transport is an enum value" "CLI"
    (cli |> member "transport" |> to_string);
  Alcotest.(check string) "a provider the probe did not call" "SKIPPED_CLI"
    (cli |> member "status" |> to_string);
  Alcotest.(check bool) "a provider that was not asked says reachable null"
    true
    (cli |> member "reachable" = `Null);
  Alcotest.(check bool) "and has no http status" true
    (cli |> member "httpStatus" = `Null);
  asked := [];
  let forced =
    exec_ok ~config ~runtime_probe:reader
      (Printf.sprintf "{ runtimeProbe(force: true) { %s } }" selection)
  in
  Alcotest.(check (list bool)) "force: true reaches the reader" [ true ] !asked;
  let warming = forced |> member "data" |> member "runtimeProbe" in
  Alcotest.(check string) "the refresh state before a probe landed" "WARMING_UP"
    (warming |> member "refreshState" |> to_string);
  Alcotest.(check bool) "no value yet has no age" true
    (warming |> member "cacheAgeSec" = `Null);
  asked := [];
  let by_variable =
    exec_ok ~config ~runtime_probe:reader
      ~variables_json:(`Assoc [ ("f", `Bool true) ])
      (Printf.sprintf "query Q($f: Boolean) { runtimeProbe(force: $f) { %s } }"
         selection)
  in
  Alcotest.(check int) "a force given as a variable answers" 0
    (List.length (errors by_variable));
  ignore
    (exec_ok ~config ~runtime_probe:reader
       (Printf.sprintf "{ runtimeProbe(force: false) { %s } }" selection));
  Alcotest.(check (list bool)) "a variable and an explicit false reach the reader"
    [ true; false ] (List.rev !asked);
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  Alcotest.(check (list string))
    "an entry point that supplied no reader fails closed"
    [ "Runtime probe reader is not configured" ]
    (messages
       (exec_ok ~config (Printf.sprintf "{ runtimeProbe { %s } }" selection)));
  (* A forced read wakes the probe loop, so a caller the gate turns away must
     not reach the reader even when the entry point supplied one. *)
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~runtime_probe:reader
          (Printf.sprintf "{ runtimeProbe(force: true) { %s } }" selection)
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.(check (list bool)) (label ^ " never reaches the reader") []
        !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.runtimeMetrics exposes bucketMinutes, attributedReadings and per-runtime
   readingCount from Runtime_metrics_history and Model_inference_metrics. *)
let test_runtime_metrics_query () =
  with_workspace @@ fun ~base_path ~config ->
  let open Yojson.Safe.Util in
  let now = Unix.gettimeofday () in
  let ts = now -. 30.0 in
  let tm = Unix.gmtime ts in
  let timestamp =
    Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
      (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
      tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
  in
  let reading_row ~lane_attempt_index ~runtime_id ~reading_index =
    Cost_ledger.to_json
      { Cost_ledger.agent = "keeper"
      ; task_id = None
      ; model = "runtime_lane_fixture"
      ; usage =
          Cost_ledger.Usage_reported
            { input_tokens = 200; output_tokens = 20; cost_usd = 0.0 }
      ; usage_projection =
          Cost_ledger.Resolved_attempt_delta
            { routing_run_id = "run-gql-rm"
            ; lane_attempt_index
            ; runtime_id
            ; reading_index
            }
      ; timestamp
      ; ts_unix = ts
      ; source =
          Cost_ledger.Auto_trajectory
            { trace_id = "trace-gql-rm"
            ; keeper_turn_id = 1
            ; agent_core_turn_ordinal = reading_index
            }
      }
  in
  let store = Cost_ledger.store_of_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> Dated_jsonl.close store)
    (fun () ->
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:0 ~runtime_id:"lane.alpha"
           ~reading_index:0);
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:0 ~runtime_id:"lane.alpha"
           ~reading_index:1);
      Dated_jsonl.append_at store ~ts
        (reading_row ~lane_attempt_index:1 ~runtime_id:"lane.beta"
           ~reading_index:0));
  let query =
    "{ runtimeMetrics { __typename ... on RuntimeMetricsReady { windowMinutes \
     bucketMinutes attributedEntries attributedReadings unattributedEntries \
     runtimes { runtimeId entryCount readingCount } } } }"
  in
  let answered = exec_ok ~config query in
  Alcotest.(check int) "runtimeMetrics has no errors" 0
    (match answered |> member "errors" with
     | `Null -> 0
     | e -> List.length (to_list e));
  let rm = answered |> member "data" |> member "runtimeMetrics" in
  Alcotest.(check string) "observation is ready" "RuntimeMetricsReady"
    (rm |> member "__typename" |> to_string);
  Alcotest.(check int) "windowMinutes matches Runtime_metrics_history"
    Masc.Runtime_metrics_history.window_minutes
    (rm |> member "windowMinutes" |> to_int);
  Alcotest.(check int) "bucketMinutes matches Runtime_metrics_history"
    Masc.Runtime_metrics_history.bucket_minutes
    (rm |> member "bucketMinutes" |> to_int);
  Alcotest.(check int) "attributedEntries" 0
    (rm |> member "attributedEntries" |> to_int);
  Alcotest.(check int) "attributedReadings" 3
    (rm |> member "attributedReadings" |> to_int);
  let runtimes = rm |> member "runtimes" |> to_list in
  let reading_count_of id =
    runtimes
    |> List.find (fun r -> r |> member "runtimeId" |> to_string = id)
    |> member "readingCount" |> to_int
  in
  Alcotest.(check int) "lane.alpha readingCount" 2
    (reading_count_of "lane.alpha");
  Alcotest.(check int) "lane.beta readingCount" 1
    (reading_count_of "lane.beta")

(* Query.modelsMetrics hands the Models view the aggregate of
   Model_inference_metrics: the window, the bucket width and the entry totals,
   and per model the row the view draws with its buckets. A model is named by
   its public runtime-lane label, never by the model key. [bucketMinutes] left
   out is 0, and both arguments reach the reader as the caller wrote them
   (inline or as variables). An entry point that supplied no reader, a reader's
   refusal, an argument left out, and a caller without CanReadState each end in
   an error, and the last two never reach the reader. *)
let test_models_metrics_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let module M = Model_inference_metrics in
  let raw_model = "openrouter:secret-model" in
  let zero_stats model_id : M.model_stats =
    { model_id
    ; entry_count = 0
    ; avg_tok_per_sec = None
    ; p50_tok_per_sec = None
    ; p95_tok_per_sec = None
    ; prompt_avg_tok_per_sec = None
    ; prompt_p50_tok_per_sec = None
    ; prompt_p95_tok_per_sec = None
    ; hw_decode_avg_tok_per_sec = None
    ; hw_decode_p50_tok_per_sec = None
    ; hw_decode_p95_tok_per_sec = None
    ; max_peak_memory_gb = None
    ; thinking_fraction = None
    ; avg_latency_ms = None
    ; p50_latency_ms = None
    ; p95_latency_ms = None
    ; total_input_tokens = None
    ; total_output_tokens = None
    ; total_cache_read_tokens = None
    ; cached_input = None
    ; total_cache_creation_tokens = None
    ; total_reasoning_tokens = None
    ; usage_sample_count = 0
    ; telemetry_sample_count = 0
    ; usage_missing_count = 0
    ; telemetry_missing_count = 0
    ; coverage_status = M.Coverage_full
    ; primary_coverage_stage = None
    ; primary_coverage_reason = None
    ; coverage_reason_counts = []
    ; success_count = 0
    ; error_count = 0
    ; total_cost_usd = None
    ; avg_tool_calls_per_turn = 0.0
    ; total_tool_calls = 0
    ; top_tools = []
    ; recent_entries = []
    ; buckets = []
    }
  in
  (* Every number differs from its neighbours, so a field read from the wrong
     column shows. *)
  let busy : M.model_stats =
    { (zero_stats raw_model) with
      entry_count = 4
    ; success_count = 3
    ; error_count = 1
    ; avg_tok_per_sec = Some 42.5
    ; p50_latency_ms = Some 110.0
    ; p95_latency_ms = Some 330.0
    ; total_input_tokens = Some 1000
    ; total_output_tokens = Some 200
    ; total_cache_read_tokens = Some 500
    ; total_cache_creation_tokens = Some 50
    ; cached_input =
        Some { ci_input_tokens = 800; ci_cache_read_tokens = 500; ci_sample_count = 3 }
    ; total_cost_usd = Some 1.25
    ; total_tool_calls = 7
    ; buckets =
        [ { b_ts_start = 1_790_000_000.0
          ; b_entry_count = 4
          ; b_success_count = 3
          ; b_error_count = 1
          ; b_p50_latency_ms = Some 105.0
          ; b_p95_latency_ms = Some 320.0
          ; b_error_rate = 0.25
          ; b_total_cost_usd = Some 1.5
          ; b_cache_hit_ratio = Some 0.625
          ; b_cached_input =
              Some { ci_input_tokens = 400; ci_cache_read_tokens = 250; ci_sample_count = 2 }
          ; b_input_tokens = Some 900
          ; b_output_tokens = Some 190
          ; b_cache_read_tokens = Some 450
          }
        ]
    }
  in
  let idle : M.model_stats = zero_stats "local:idle" in
  let aggregate : M.aggregate =
    { window_minutes = 60
    ; bucket_minutes = 30
    ; models = [ busy; idle ]
    ; total_entries = 4
    ; total_error_entries = 1
    ; latency_buckets = []
    ; cost_read =
        Ok { malformed_rows = 0; schema_violation_rows = 0; identity_conflict_rows = 0 }
    }
  in
  let asked = ref [] in
  let reader ~window_minutes ~bucket_minutes =
    asked := (window_minutes, bucket_minutes) :: !asked;
    Ok aggregate
  in
  let selection =
    "windowMinutes bucketMinutes totalEntries totalErrorEntries models { \
     modelId entryCount successCount errorCount avgTokPerSec p50LatencyMs \
     p95LatencyMs totalInputTokens totalOutputTokens totalCacheReadTokens \
     totalCacheCreationTokens cachedInput { inputTokens cacheReadTokens \
     sampleCount } totalCostUsd totalToolCalls buckets { tsStart entryCount \
     successCount errorCount p50LatencyMs p95LatencyMs errorRate totalCostUsd \
     cacheHitRatio cachedInput { inputTokens cacheReadTokens sampleCount } \
     inputTokens outputTokens cacheReadTokens } }"
  in
  let errors json =
    match json |> member "errors" with `Null -> [] | e -> to_list e
  in
  let messages json =
    List.filter_map (fun e -> to_string_option (member "message" e)) (errors json)
  in
  let asked_t = Alcotest.(list (pair int int)) in
  let answered =
    exec_ok ~config ~models_metrics:reader
      (Printf.sprintf
         "{ modelsMetrics(windowMinutes: 60, bucketMinutes: 30) { %s } }"
         selection)
  in
  Alcotest.(check int) "an answered read has no errors" 0
    (List.length (errors answered));
  Alcotest.check asked_t "both arguments reach the reader" [ (60, 30) ] !asked;
  let read = answered |> member "data" |> member "modelsMetrics" in
  Alcotest.(check (list int)) "the window, bucket and entry totals"
    [ 60; 30; 4; 1 ]
    (List.map
       (fun k -> read |> member k |> to_int)
       [ "windowMinutes"; "bucketMinutes"; "totalEntries"; "totalErrorEntries" ]);
  let models = read |> member "models" |> to_list in
  Alcotest.(check int) "one row per model" 2 (List.length models);
  let row = List.hd models and quiet = List.nth models 1 in
  (* The label is a digest of the key, so the same key keeps its label and the
     key itself is never emitted. *)
  let expected_label =
    "runtime_lane_" ^ String.sub (Digest.to_hex (Digest.string raw_model)) 0 12
  in
  Alcotest.(check string) "a model is named by its public lane label"
    expected_label
    (row |> member "modelId" |> to_string);
  let body = Yojson.Safe.to_string answered in
  let mentions needle =
    let n = String.length needle and h = String.length body in
    let rec at i = i + n <= h && (String.sub body i n = needle || at (i + 1)) in
    at 0
  in
  Alcotest.(check bool) "the model key is not in the answer" false
    (mentions "secret-model" || mentions "openrouter");
  let ints r keys = List.map (fun k -> r |> member k |> to_int) keys in
  Alcotest.(check (list int)) "the row's counts"
    [ 4; 3; 1; 7 ]
    (ints row [ "entryCount"; "successCount"; "errorCount"; "totalToolCalls" ]);
  Alcotest.(check (list (option int))) "the row's token totals"
    [ Some 1000; Some 200; Some 500; Some 50 ]
    (List.map
       (fun k -> to_int_option (row |> member k))
       [ "totalInputTokens"; "totalOutputTokens"; "totalCacheReadTokens"
       ; "totalCacheCreationTokens" ]);
  Alcotest.(check (list (option (float 0.0)))) "the row's rates, latencies and cost"
    [ Some 42.5; Some 110.0; Some 330.0; Some 1.25 ]
    (List.map
       (fun k -> to_float_option (row |> member k))
       [ "avgTokPerSec"; "p50LatencyMs"; "p95LatencyMs"; "totalCostUsd" ]);
  Alcotest.(check (list int)) "the row's cached-input pair" [ 800; 500; 3 ]
    (ints (row |> member "cachedInput")
       [ "inputTokens"; "cacheReadTokens"; "sampleCount" ]);
  let bucket = row |> member "buckets" |> to_list |> List.hd in
  Alcotest.(check (float 0.0)) "the bucket's start" 1_790_000_000.0
    (bucket |> member "tsStart" |> to_float);
  Alcotest.(check (list int)) "the bucket's counts" [ 4; 3; 1 ]
    (ints bucket [ "entryCount"; "successCount"; "errorCount" ]);
  Alcotest.(check (list (option (float 0.0)))) "the bucket's latencies, rate, cost and ratio"
    [ Some 105.0; Some 320.0; Some 0.25; Some 1.5; Some 0.625 ]
    (List.map
       (fun k -> to_float_option (bucket |> member k))
       [ "p50LatencyMs"; "p95LatencyMs"; "errorRate"; "totalCostUsd"
       ; "cacheHitRatio" ]);
  Alcotest.(check (list (option int))) "the bucket's token totals"
    [ Some 900; Some 190; Some 450 ]
    (List.map
       (fun k -> to_int_option (bucket |> member k))
       [ "inputTokens"; "outputTokens"; "cacheReadTokens" ]);
  Alcotest.(check (list int)) "the bucket's cached-input pair" [ 400; 250; 2 ]
    (ints (bucket |> member "cachedInput")
       [ "inputTokens"; "cacheReadTokens"; "sampleCount" ]);
  Alcotest.(check bool) "a model with nothing reported has null fields, not zeros"
    true
    (List.for_all
       (fun k -> member k quiet = `Null)
       [ "avgTokPerSec"; "p50LatencyMs"; "p95LatencyMs"; "totalInputTokens"
       ; "totalOutputTokens"; "totalCacheReadTokens"
       ; "totalCacheCreationTokens"; "cachedInput"; "totalCostUsd" ]);
  Alcotest.(check int) "and no buckets" 0
    (List.length (quiet |> member "buckets" |> to_list));
  asked := [];
  ignore
    (exec_ok ~config ~models_metrics:reader
       "{ modelsMetrics(windowMinutes: 1440) { windowMinutes } }");
  Alcotest.check asked_t "a bucket width left out is 0" [ (1440, 0) ] !asked;
  asked := [];
  let by_variable =
    exec_ok ~config ~models_metrics:reader
      ~variables_json:(`Assoc [ ("w", `Int 30); ("b", `Int 5) ])
      "query Q($w: Int!, $b: Int) { modelsMetrics(windowMinutes: $w, \
       bucketMinutes: $b) { windowMinutes } }"
  in
  Alcotest.(check int) "variables answer" 0 (List.length (errors by_variable));
  Alcotest.check asked_t "variables reach the reader" [ (30, 5) ] !asked;
  Alcotest.(check (list string))
    "an entry point that supplied no reader fails closed"
    [ "Models metrics reader is not configured" ]
    (messages
       (exec_ok ~config "{ modelsMetrics(windowMinutes: 60) { windowMinutes } }"));
  let refusal = "window must be between 1 and 10080 minutes" in
  Alcotest.(check (list string)) "the reader's refusal is the field's error"
    [ refusal ]
    (messages
       (exec_ok ~config
          ~models_metrics:(fun ~window_minutes:_ ~bucket_minutes:_ -> Error refusal)
          "{ modelsMetrics(windowMinutes: 99999) { windowMinutes } }"));
  asked := [];
  let no_window =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ()) ~models_metrics:reader
      ~query:"{ modelsMetrics { windowMinutes } }" ()
  in
  Alcotest.(check bool) "a window left out is refused" true
    (match no_window.status with
     | `Bad_request -> true
     | `OK ->
         List.length (errors (Yojson.Safe.from_string no_window.body)) >= 1);
  Alcotest.check asked_t "and never reaches the reader" [] !asked;
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  let ps_id =
    id_or_fail "ps_id" (Authz_types.Permission_set_id.of_string "ps-no-read-state")
  in
  let narrowed =
    make_worker_caller
      ~narrowing:
        (Auth.Narrowed_by
           { permission_set_id = ps_id
           ; name = "tasks-write-only"
           ; permissions =
               Authz_permission_set_event.Permissions.of_list
                 [ Masc_domain.CanAddTask ]
           })
      ()
  in
  asked := [];
  List.iter
    (fun (label, caller) ->
      let denied =
        exec_ok ~config ~caller ~models_metrics:reader
          "{ modelsMetrics(windowMinutes: 60) { windowMinutes } }"
      in
      Alcotest.(check bool) (label ^ " is refused") true
        (List.length (errors denied) >= 1);
      Alcotest.check asked_t (label ^ " never reaches the reader") [] !asked)
    [ ("a player", player); ("a worker narrowed away from CanReadState", narrowed) ]

(* Query.runtimeAccounts renders the operator's accounts typed: the accounts
   and their order are the view's, an account that reported carries its
   windows with the kind, utilization, source and role as variants, and one
   that has not says since when it has been silent. The usage table is
   process-wide and has no reset; the provider ids here are this test's own. *)
let runtime_accounts_toml =
  "[providers.ra_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.ra_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.codex]\n\
   steps = [{ service = \"codex\", model = \"sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.sol]\n\
   max-context = 400000\n"

let test_runtime_accounts_query () =
  with_workspace @@ fun ~base_path ~config ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved)
    (fun () ->
      let module U = Runtime_provider_usage_window in
      let config_path = Filename.concat base_path "runtime.toml" in
      write_raw config_path runtime_accounts_toml;
      (match Runtime.init_default ~config_path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail);
      let claude_scope =
        match Runtime.quota_scope_of_runtime_id "ra_claude.sonnet" with
        | Some scope -> scope
        | None -> Alcotest.fail "ra_claude.sonnet has no quota scope"
      in
      let ninety_minutes =
        match U.Positive_minutes.of_int 90 with
        | Some minutes -> minutes
        | None -> Alcotest.fail "90 is a positive number of minutes"
      in
      U.record ~scope:claude_scope ~observed_at:1790180000.0
        { U.source = U.Claude_code_rate_limit_event
        ; windows =
            [ { U.limit_id = None
              ; model_group = None
              ; kind = U.Five_hour
              ; role = U.Gates_model_calls
              ; utilization = U.Fraction 0.67
              ; resets_at = Some 1790187000
              }
            ; { U.limit_id = Some "extra"
              ; model_group = None
              ; kind = U.Duration_minutes ninety_minutes
              ; role = U.Counts_other_use
              ; utilization = U.Credit_unlimited
              ; resets_at = None
              }
            ]
        };
      let query =
        {|{
            runtimeAccounts {
              label
              scopeId
              runtimeIds
              credentialState
              providers { providerId displayName }
              credentialSource {
                __typename
                ... on RuntimeAccountCredentialEnv { name }
                ... on RuntimeAccountCredentialFile { path }
                ... on RuntimeAccountCredentialOfficialClientHome { client home }
                ... on RuntimeAccountCredentialProviderRow { provider }
              }
              usage {
                __typename
                ... on RuntimeAccountUsageNotReported { since }
                ... on RuntimeAccountUsageReportedNoWindows { source observedAt }
                ... on RuntimeAccountUsageReported {
                  windows {
                    limitId
                    resetsAt
                    observedAt
                    source
                    role
                    window {
                      __typename
                      ... on UsageWindowKindNamed { name }
                      ... on UsageWindowKindMinutes { minutes }
                      ... on UsageWindowKindLabel { label }
                    }
                    utilization {
                      __typename
                      ... on UsageUtilizationFraction { fraction }
                      ... on UsageUtilizationPercent { percent }
                      ... on UsageUtilizationUsd { used limit }
                      ... on UsageUtilizationCreditBalance { currency total remaining }
                      ... on UsageUtilizationCreditOverage { inUse }
                      ... on UsageUtilizationCreditMark { mark }
                    }
                  }
                }
              }
              standing { state }
            }
          }|}
      in
      let open Yojson.Safe.Util in
      let json = exec_ok ~config ~allow_mutations:false query in
      Alcotest.(check bool) "no errors" true (member "errors" json = `Null);
      let accounts = json |> member "data" |> member "runtimeAccounts" |> to_list in
      let view = Masc.Runtime_accounts_view.load ~now:0. in
      Alcotest.(check (list string)) "accounts are the view's, in its order"
        (List.map
           (fun (a : Masc.Runtime_accounts_view.account) -> a.label)
           view.accounts)
        (List.map (fun a -> a |> member "label" |> to_string) accounts);
      let row_of runtime_id =
        match
          List.find_opt
            (fun a ->
              a |> member "runtimeIds" |> to_list |> List.map to_string
              = [ runtime_id ])
            accounts
        with
        | Some row -> row
        | None -> Alcotest.failf "no account lists only %s" runtime_id
      in
      let claude = row_of "ra_claude.sonnet" in
      let codex = row_of "ra_codex.sol" in
      List.iter
        (fun (a : Masc.Runtime_accounts_view.account) ->
          let row =
            List.find (fun r -> member "label" r |> to_string = a.label) accounts
          in
          Alcotest.(check string) (a.label ^ " scopeId") a.scope_id
            (row |> member "scopeId" |> to_string);
          Alcotest.(check string) (a.label ^ " credentialState")
            (credential_state_name a.credential_state)
            (row |> member "credentialState" |> to_string);
          Alcotest.(check bool) (a.label ^ " standing names a state") true
            (List.mem
               (row |> member "standing" |> member "state" |> to_string)
               [ "BLOCKED_ACCOUNT"; "DEFERRED"; "BLOCKED"; "VERIFIED"; "UNVERIFIED" ]))
        view.accounts;
      Alcotest.(check (list string)) "the Claude account names its provider"
        [ "ra_claude" ]
        (claude |> member "providers" |> to_list
         |> List.map (fun p -> p |> member "providerId" |> to_string));
      Alcotest.(check string) "an account that has not reported says since when"
        "RuntimeAccountUsageNotReported"
        (codex |> member "usage" |> member "__typename" |> to_string);
      Alcotest.(check (float 1e-6)) "since is the start of this process's table"
        U.recording_since
        (codex |> member "usage" |> member "since" |> to_float);
      let usage = claude |> member "usage" in
      Alcotest.(check string) "an account that reported lists its windows"
        "RuntimeAccountUsageReported"
        (usage |> member "__typename" |> to_string);
      let windows = usage |> member "windows" |> to_list in
      Alcotest.(check int) "both reported windows are listed" 2 (List.length windows);
      let window_of kind =
        match
          List.find_opt
            (fun w -> w |> member "window" |> member "__typename" |> to_string = kind)
            windows
        with
        | Some w -> w
        | None -> Alcotest.failf "no window of kind %s" kind
      in
      let five_hour = window_of "UsageWindowKindNamed" in
      Alcotest.(check string) "a named window says which"
        "FIVE_HOUR"
        (five_hour |> member "window" |> member "name" |> to_string);
      Alcotest.(check string) "a fraction is a fraction"
        "UsageUtilizationFraction"
        (five_hour |> member "utilization" |> member "__typename" |> to_string);
      Alcotest.(check (float 1e-9)) "the fraction is as reported" 0.67
        (five_hour |> member "utilization" |> member "fraction" |> to_float);
      Alcotest.(check (float 1e-6)) "resetsAt is as reported" 1790187000.0
        (five_hour |> member "resetsAt" |> to_float);
      Alcotest.(check string) "source" "CLAUDE_CODE_RATE_LIMIT_EVENT"
        (five_hour |> member "source" |> to_string);
      Alcotest.(check string) "role" "GATES_MODEL_CALLS"
        (five_hour |> member "role" |> to_string);
      Alcotest.(check bool) "no limit id on the first window" true
        (member "limitId" five_hour = `Null);
      let ninety = window_of "UsageWindowKindMinutes" in
      Alcotest.(check int) "a window of stated length says its minutes" 90
        (ninety |> member "window" |> member "minutes" |> to_int);
      Alcotest.(check string) "an unlimited credit is a mark, not a number"
        "UsageUtilizationCreditMark"
        (ninety |> member "utilization" |> member "__typename" |> to_string);
      Alcotest.(check string) "the mark says unlimited" "UNLIMITED"
        (ninety |> member "utilization" |> member "mark" |> to_string);
      Alcotest.(check (option string)) "the limit id is as reported" (Some "extra")
        (ninety |> member "limitId" |> to_string_option);
      Alcotest.(check bool) "a window with no reset says none" true
        (member "resetsAt" ninety = `Null);
      Alcotest.(check bool) "the field is gated by CanAdmin" true
        (List.exists
           (fun (p, f, g) ->
             p = "Query" && f = "runtimeAccounts"
             && g = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
           Graphql_field_permissions.field_permissions))

let suites =
  let open Alcotest in
  [ ( "runtimeObservables"
    , [ test_case "served metric coverage, decimal byte strings, store enums, and player RBAC"
            `Quick test_runtime_observables_query_and_coverage
      ] )
  ; ( "runtime"
    , [ test_case "mcpClients sorting, timestamp provenance, node round-trip"
            `Quick test_mcp_clients_and_node_roundtrip
      ] )
  ; ( "runtimeResolved"
    , [ test_case "renders the loaded runtimes and lanes typed"
            `Quick test_runtime_resolved_query
      ; test_case "review model identity, labels and effort eligibility come from server catalog SSOT"
            `Quick test_runtime_resolved_review_model_catalog
      ] )
  ; ( "runtimeAccounts"
    , [ test_case "lists the accounts typed, with their windows or since when they have been silent"
            `Quick test_runtime_accounts_query
      ] )
  ; ( "runtimeProbe"
    , [ test_case "hands the loop's probe over typed, passes force through and fails closed without a reader"
            `Quick test_runtime_probe_query
      ] )
  ; ( "runtimeMetrics"
    , [ test_case "exposes bucketMinutes, attributedReadings and per-runtime readingCount"
            `Quick test_runtime_metrics_query
      ] )
  ; ( "modelsMetrics"
    , [ test_case "hands the Models view's rows over typed under their lane labels, passes the window and bucket through and fails closed without a reader"
            `Quick test_models_metrics_query
      ] )
  ; ( "providerAccounts"
    , [ test_case "refuses a Player, a service, a missing state and an unknown person"
            `Quick test_provider_accounts_query
      ] )
  ]
