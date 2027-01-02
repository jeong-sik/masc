open Test_graphql_api_fixture

module Graphql_field_permissions = Masc.Graphql_field_permissions

module Graphql_response_cache = Masc.Graphql_response_cache

module Auth_gate = Masc.Auth_gate

(* Query.personIntegrations answers with what [Person_integrations_view] reads
   from runtime.toml, behind its gate: a human Admin or
   Worker passes, a Player and a service are refused whatever they hold. *)
let person_integrations_toml =
  {|[runtime]
default = "main"

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000
|}

let test_setup_inventory_names_the_runtimes_of_an_account () =
  with_workspace @@ fun ~base_path ~config ->
  let config_path = Masc.Server_runtime_setup_actions.config_path ~base_path in
  mkdir_p (Filename.dirname config_path);
  write_raw config_path person_integrations_toml;
  let open Yojson.Safe.Util in
  let inventory =
    exec_ok ~config
      {|{ setupInventory {
            integrations { id configuredRuntimeIds }
            accountEmails { integrationId }
          } }|}
    |> member "data" |> member "setupInventory"
  in
  Alcotest.(check (list (pair string (list string))))
    "the account and the runtimes that call it"
    [ "claude_code", [ "claude_code.claude-sonnet-5" ] ]
    (inventory |> member "integrations" |> to_list
     |> List.map (fun row ->
       ( row |> member "id" |> to_string
       , row |> member "configuredRuntimeIds" |> to_list |> List.map to_string )));
  Alcotest.(check (list string)) "a login is looked up for the same account"
    [ "claude_code" ]
    (inventory |> member "accountEmails" |> to_list
     |> List.map (fun row -> row |> member "integrationId" |> to_string))

let test_person_integrations_query () =
  with_workspace @@ fun ~base_path ~config ->
  let config_path = Masc.Server_runtime_setup_actions.config_path ~base_path in
  mkdir_p (Filename.dirname config_path);
  write_raw config_path person_integrations_toml;
  let expected =
    match Masc.Person_integrations_view.load ~base_path with
    | Ok [ one ] -> one
    | Ok other ->
        Alcotest.failf "fixture should declare one integration, got %d"
          (List.length other)
    | Error detail -> Alcotest.failf "fixture runtime.toml should load: %s" detail
  in
  let query =
    {|{ personIntegrations {
          integrationId displayName connect
          models { model efforts thinkingSwitch }
          calls { __typename }
        } }|}
  in
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let answer = exec_ok ~config ~caller:worker query in
  Alcotest.(check bool) "a human Worker is admitted" true
    (member "errors" answer = `Null);
  let row =
    match answer |> member "data" |> member "personIntegrations" |> to_list with
    | [ row ] -> row
    | rows -> Alcotest.failf "expected one integration, got %d" (List.length rows)
  in
  Alcotest.(check string) "integrationId" expected.Masc.Person_integrations_view.integration_id
    (row |> member "integrationId" |> to_string);
  Alcotest.(check string) "displayName" "Claude Code"
    (row |> member "displayName" |> to_string);
  Alcotest.(check (list string)) "a Claude Code provider connects by login and by key"
    [ "LOGIN"; "KEY" ]
    (row |> member "connect" |> to_list |> List.map to_string);
  Alcotest.(check (list (triple string (option (list string)) bool)))
    "each model with what it takes of thinking"
    (List.map
       (fun (model : Masc.Person_integrations_view.model) ->
         ( model.model
         , Option.map (List.map Llm_provider.Reasoning_effort.to_string) model.efforts
         , model.thinking_switch ))
       expected.Masc.Person_integrations_view.models)
    (row |> member "models" |> to_list
     |> List.map (fun model ->
          ( model |> member "model" |> to_string
          , model |> member "efforts" |> to_option (fun efforts -> to_list efforts |> List.map to_string)
          , model |> member "thinkingSwitch" |> to_bool )));
  Alcotest.(check string) "calls names the member of the union"
    (match expected.Masc.Person_integrations_view.calls with
     | Masc.Person_integrations_view.Allowed -> "PersonIntegrationCallsAllowed"
     | Masc.Person_integrations_view.Refused _ -> "PersonIntegrationCallsRefused")
    (row |> member "calls" |> member "__typename" |> to_string);
  let admin = exec_ok ~config query in
  Alcotest.(check bool) "an Admin is admitted" true (member "errors" admin = `Null);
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
      let denied = exec_ok ~config ~caller query in
      Alcotest.(check bool)
        (label ^ " is refused")
        true
        (List.length (denied |> member "errors" |> to_list) >= 1))
    [ ("a Player", player); ("a service", service) ]

(* Query.personalKeepers lists the Keepers the caller owns from the
   authorization state of the request. [of_owned] maps a Keeper the state
   holds, and the field refuses a caller who cannot own one. *)
let test_personal_keepers_view_maps_owned () =
  let owner = id_or_fail "owner" (Authz_types.User_id.of_string "user-pk-1") in
  let turn_scope =
    { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
    ; channels =
        Authz_types.Channel_scope.only
          (Authz_types.Channel.Set.of_list
             Authz_types.Channel.[ Autonomous; Direct ])
    ; allowed_effects = Authz_types.Effect_scope.all
    }
  in
  let keeper ~engine ?runtime readers : Authz_keeper_state.keeper =
    { owner
    ; engine_name = id_or_fail "engine" (Authz_types.Engine_name.of_string engine)
    ; policy_id = id_or_fail "policy" (Authz_types.Policy_id.of_string "policy-pk-1")
    ; turn_scope
    ; runtime =
        Option.map
          (fun r -> id_or_fail "runtime" (Authz_types.Runtime_id.of_string r))
          runtime
    ; readers
    }
  in
  let keeper_id name = id_or_fail "keeper" (Authz_types.Keeper_id.of_string name) in
  let rows =
    Masc.Personal_keepers_view.of_owned
      [ ( keeper_id "alpha"
        , keeper ~engine:"kp-aaaa" Authz_keeper_event.Owner_only )
      ; ( keeper_id "beta"
        , keeper ~engine:"kp-bbbb" ~runtime:"claude-code-pk.claude-sonnet-5-5"
            Authz_keeper_event.Shared_pool )
      ]
  in
  Alcotest.(check (list (pair string (pair string (pair (option string) bool)))))
    "keeper id, engine name, latest runtime and readers, in the given order"
    [ ("alpha", ("kp-aaaa", (None, false)))
    ; ( "beta"
      , ( "kp-bbbb"
        , (Some "claude-code-pk.claude-sonnet-5-5", true) ) )
    ]
    (List.map
       (fun (k : Masc.Personal_keepers_view.keeper) ->
         ( k.Masc.Personal_keepers_view.keeper_id
         , ( k.Masc.Personal_keepers_view.engine_name
           , ( k.Masc.Personal_keepers_view.runtime_id
             , (match k.Masc.Personal_keepers_view.readers with
                | Authz_keeper_event.Owner_only -> false
                | Authz_keeper_event.Shared_pool -> true) ) ) ))
       rows)

let test_personal_keepers_query () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let query =
    {|{ personalKeepers { keeperId engineName runtimeId readers } }|}
  in
  let open Yojson.Safe.Util in
  let ask caller =
    let response =
      Masc_test_graphql.handle_query ~config ~caller ~query ()
    in
    Yojson.Safe.from_string response.body
  in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let answer = ask worker in
  Alcotest.(check bool) "a human Worker is admitted" true
    (member "errors" answer = `Null);
  Alcotest.(check int) "a person who made no Keeper owns none" 0
    (answer |> member "data" |> member "personalKeepers" |> to_list
     |> List.length);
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
      let denied = ask caller in
      Alcotest.(check bool)
        (label ^ " is refused") true
        (List.length (denied |> member "errors" |> to_list) >= 1))
    [ ("a Player", player); ("a service", service) ];
  Alcotest.(check bool) "the field is gated by Owns_keeper" true
    (List.exists
       (fun (p, f, g) ->
         p = "Query" && f = "personalKeepers" && g = Graphql_field_permissions.Owns_keeper)
       Graphql_field_permissions.field_permissions)

(* 17. A Player is refused the reads of the workspace. *)
let test_player_is_refused_workspace_reads () =
  with_workspace @@ fun ~base_path:_ ~config ->
  let open Yojson.Safe.Util in
  let worker = make_worker_caller ~narrowing:Auth.Unnarrowed () in
  let player = { worker with Auth_gate.role = Masc_domain.Player } in
  List.iter
    (fun (label, q) ->
      let denied = exec_ok ~config ~caller:player q in
      let errs = denied |> member "errors" |> to_list in
      Alcotest.(check bool)
        ("player denied on Query." ^ label)
        true (List.length errs >= 1))
    [ ("workspaceMemoryContext", "{ workspaceMemoryContext { generatedAt } }")
    ; ("workspaceMemoryLedger", "{ workspaceMemoryLedger { status } }")
    ; ("tuiPreferences", "{ tuiPreferences { theme } }")
    ; ("wikiIndex", "{ wikiIndex { pagesTotal } }")
    ; ("wikiLog", "{ wikiLog { totalLines } }")
    ; ("wikiLint", "{ wikiLint { pagesTotal } }")
    ; ("wikiPage", "{ wikiPage(slug: \"ops\") { slug } }")
    ; ("wikiPages", "{ wikiPages(slugs: []) { id } }")
    ; ("wikiSearch", "{ wikiSearch(query: \"ops\") { query } }")
    ; ("worldMemory", "{ worldMemory { state } }")
    ; ("dashboardGate", "{ dashboardGate { generatedAt } }")
    ; ("sandboxes", "{ sandboxes { __typename } }")
    ; ("keeperCleanup", "{ keeperCleanup { results { keeper } } }")
    ; ("keeperSandbox", "{ keeperSandbox(keeper: \"alpha\") { __typename } }")
    ; ("runtimeResolved", "{ runtimeResolved { generatedAt } }")
    ; ("presets", "{ presets { presets { name } } }")
    ; ("preset", "{ preset(name: \"default\") { __typename } }")
    ; ("skills", "{ skills { __typename } }")
    ; ("runtimeMetrics", "{ runtimeMetrics { __typename } }")
    ; ("gateConnectors", "{ gateConnectors { connectorId } }")
    ; ( "gateConnectorNames"
      , "{ gateConnectorNames(connector: \"discord\", scope: CHANNEL) { connectorId } }" )
    ; ("gateSlackAppChannels", "{ gateSlackAppChannels(keeper: \"alpha\") { id } }")
    ; ( "keeperBoardAttention"
      , "{ keeperBoardAttention(keeper: \"alpha\") { keepers { keeperName } } }" )
    ; ( "keeperWaitingInventory"
      , "{ keeperWaitingInventory(keeper: \"alpha\") { keeperCount } }" )
    ; ( "keeperToolStats"
      , "{ keeperToolStats(keeper: \"alpha\") { totalEntries } }" )
    ; ( "keeperToolCalls"
      , "{ keeperToolCalls(keeper: \"alpha\") { count } }" )
    ; ( "keeperToolCallsBetween"
      , "{ keeperToolCallsBetween(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperConnectorCalls"
      , "{ keeperConnectorCalls(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperConnectorFailures"
      , "{ keeperConnectorFailures(keeper: \"alpha\", from: 1.0, until: 2.0) { truncated } }" )
    ; ( "keeperTurnToolCalls"
      , "{ keeperTurnToolCalls(keeper: \"alpha\", turnRef: \"trace#1\") { turnRef } }" )
    ; ( "keeperToolCallsByExecutionIds"
      , "{ keeperToolCallsByExecutionIds(keeper: \"alpha\", executionIds: [\"e1\"]) { tool } }" )
    ; ( "keeperTurnRecords"
      , "{ keeperTurnRecords(keeper: \"alpha\") { skippedRows } }" )
    ; ( "causalWaterfall"
      , "{ causalWaterfall(keeper: \"alpha\", turnRef: \"trace#1\") { scopeNotice } }" )
    ; ("reliabilityScorecard", "{ reliabilityScorecard { status } }")
    ; ( "keeperTurnDiagnostics"
      , "{ keeperTurnDiagnostics(keeper: \"alpha\", turnRef: \"trace#1\") { keeper } }" )
    ; ( "keeperFailedTurns"
      , "{ keeperFailedTurns(keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperTurnCollaboration"
      , {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#1") { partial } }|} )
    ; ( "connectorTurns"
      , "{ connectorTurns(first: 1, keepers: [\"alpha\"]) { hiddenKeepers } }" )
    ; ( "keeperCheckpoints"
      , "{ keeperCheckpoints(keeper: \"alpha\") { keeper } }" )
    ; ("laneRuns", "{ laneRuns { runId } }")
    ; ("laneRunsPage", "{ laneRunsPage { count } }")
    ; ("laneRun", "{ laneRun(runId: \"run-1\") { __typename } }")
    ; ( "keeperMetrics"
      , "{ keeperMetrics(keeper: \"alpha\") { keeper } }" )
    ; ( "keeperPromptCaptures"
      , "{ keeperPromptCaptures(keeper: \"alpha\") { keeper } }" )
    ; ("taskLoop", "{ taskLoop(window: WEEK) { __typename } }")
    ; ("setupInventory", "{ setupInventory { integrations { id } } }")
    ; ("harnessHealth", "{ harnessHealth { generatedAt } }")
    ; ("harnessCorrections", "{ harnessCorrections { unreadableRecordCount } }")
    ; ("prompts", "{ prompts { heldBack { key } } }")
    ; ("repositoryPulls", "{ repositoryPulls { repositoriesError } }")
    ; ("publishedArtifactChecks", "{ publishedArtifactChecks { __typename } }")
    ; ("runtimeConfigRaw", "{ runtimeConfigRaw { path } }")
    ; ("runtimeAccounts", "{ runtimeAccounts { label } }")
    ; ("modelSettings", "{ modelSettings { generatedAt } }")
    ; ("modelConnections", "{ modelConnections { found { label } } }")
    ; ( "verificationEvidence"
      , "{ verificationEvidence(taskId: \"t\", verificationId: \"v\") { taskId } }" )
    ; ("toolQuality", "{ toolQuality(windowHours: 24.0) { total } }")
    ; ("keeperEfficiency", "{ keeperEfficiency { month } }")
    ; ("keeperGatewaySpend", "{ keeperGatewaySpend(days: 1) { daysWithRows } }")
    ; ("candleLedger", "{ candleLedger { __typename } }")
    ; ( "goalCandle"
      , "{ goalCandle(goalId: \"g1\", expectedBasePath: \"/tmp\", expectedMascRoot: \"/tmp/.masc\") { __typename } }" )
    ; ("dashboardTools", "{ dashboardTools { __typename } }")
    ; ("providerUsageHistory", "{ providerUsageHistory { __typename } }")
    ; ("dashboardLogs", "{ dashboardLogs { entries { seq } } }")
    ; ("keeperSandboxLogs", "{ keeperSandboxLogs(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryFacts", "{ keeperMemoryFacts(keeper: \"alpha\") { keeper } }")
    ; ("keeperMemoryJournal", "{ keeperMemoryJournal(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryOsInternals", "{ keeperMemoryOsInternals(keeper: \"alpha\") { keeper } }")
    ; ("keeperPersonalMemory", "{ keeperPersonalMemory(keeper: \"alpha\") { __typename } }")
    ; ("keeperMemoryHealth", "{ keeperMemoryHealth(keeper: \"alpha\") { facts } }")
    ; ("keeperMemoryHealthFleet", "{ keeperMemoryHealthFleet { facts } }")
    ; ("keeperMemoryDiff", "{ keeperMemoryDiff(keeper: \"alpha\") { __typename } }")
    ; ("worldMemoryDiff", "{ worldMemoryDiff { __typename } }")
    ; ("configSchema", "{ configSchema(target: \"runtime\") { __typename } }")
    ; ("taskInspection", "{ taskInspection(taskId: \"t1\") { __typename } }")
    ; ("laneAddons", "{ laneAddons { __typename } }")
    ; ("laneAddonAsks", "{ laneAddonAsks { __typename } }")
    ; ("laneAddonPackageCatalog", "{ laneAddonPackageCatalog { __typename } }")
    ; ( "laneAddonPackagePreview"
      , "{ laneAddonPackagePreview(manifestPath: \"lane.toml\") { __typename } }" )
    ; ( "laneAddonDeclaration"
      , "{ laneAddonDeclaration(sourcePath: \"demo.toml\") { __typename } }" )
    ; ("laneAddonSlice", "{ laneAddonSlice { __typename } }")
    ; ( "laneAddonActionStatus"
      , "{ laneAddonActionStatus(instanceId: \"i1\", requestId: \"r1\") { __typename } }" )
    ]

let test_gate_connectors_parity_and_names_cursor_pagination () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let module Slack_stub : Channel_gate_connector.STATUS = struct
    let connector_id = "w2d-slack-stub"
    let display_name = "W2D Slack Stub"
    let channel = "slack"
    let snapshot () : Channel_gate_connector.snapshot =
      { available = true
      ; connected = true
      ; stale = false
      ; error = ""
      ; updated_at = "2026-12-15T00:00:00Z"
      ; bot_token_present = None
      ; credential_source = None
      ; imessage = None
      ; imessage_config = None
      ; runtime =
          Channel_gate_connector.Gateway
            { Channel_gate_connector.state = Channel_gate_connector.Gateway_connected
            ; enabled = true
            ; config_state = Channel_gate_connector.Config_enabled
            ; trigger_policy = "mention_only"
            ; sockets =
                Channel_gate_connector.Keeper_app_sockets
                  { Channel_gate_connector.apps =
                      [ { Channel_gate_connector.keeper_name = "k-alpha"
                        ; phase = Channel_gate_connector.Slack_app_open
                        ; connected = true
                        ; gateway_state = Channel_gate_connector.Gateway_connected
                        ; bot_user_id = Some "U123"
                        ; bot_name = Some "alpha"
                        ; workspace_id = Some "T123"
                        ; workspace_name = None
                        ; error = None
                        ; granted_scopes = None
                        } ]
                  ; stray_files = []
                  ; folder_error = None
                  }
            }
      ; details = []
      }
    let status_json () =
      Channel_gate_connector.snapshot_status_json ~channel (snapshot ())
    let connected () = true
  end in
  let module Imessage_stub : Channel_gate_connector.ROWS = struct
    let connector_id = "w2d-imessage-stub"
    let display_name = "W2D iMessage Stub"
    let channel = "imessage"
    let snapshot () : Channel_gate_connector.snapshot =
      { available = false
      ; connected = false
      ; stale = false
      ; error = "disabled"
      ; updated_at = "2026-12-15T00:00:00Z"
      ; bot_token_present = None
      ; credential_source = None
      ; imessage =
          Some
            { Channel_gate_connector.poll_state =
                Channel_gate_connector.Imessage_polling
            ; reply_mode = Channel_gate_connector.Imessage_self_chat
            ; self_chat = Channel_gate_connector.Self_chat_unreadable "chat.db is busy"
            ; cursor_rowid = 42
            ; chat_db_readable = true
            }
      ; imessage_config =
          Some
            { Channel_gate_connector.reply_mode = "self-chat"
            ; poll_interval_sec =
                Result.to_option (Env_config_imessage.Poll_interval.of_seconds 2.5)
            ; chat_db_path = "/tmp/chat.db"
            ; self_chat_guid = "iMessage;-;***1234"
            ; self_chat_guid_configured = true
            ; cursor_path = "/tmp/cursor"
            }
      ; runtime = Channel_gate_connector.Polling (Config_invalid "invalid polling settings")
      ; details = []
      }
    let rows ?(audit_limit = 10) () : Channel_gate_connector.rows =
      ignore audit_limit;
      { binding_read = Ok []
      ; target_rows = Channel_gate_connector.Channel_rows
      ; binding_store_path = ""
      ; audit_path = ""
      ; recent_audit = []
      }
    let read ?audit_limit () = (snapshot (), rows ?audit_limit ())
    let status_json () =
      let snapshot, rows = read () in
      Channel_gate_connector.snapshot_status_json ~channel ~rows snapshot
    let bind ~channel_id:_ ~keeper_name:_ ~actor_name:_ = Ok (`Assoc [])
    let unbind ~channel_id:_ ~actor_name:_ = Ok (`Assoc [])
    let unbind_if_keeper ~channel_id:_ ~expected_keeper_name:_ ~actor_name:_ =
      Ok (`Assoc [])
    let bound_channels ~keeper_name:_ = Ok []
    let connected () = false
  end in
  Channel_gate_connector.register (module Slack_stub);
  Channel_gate_connector.register_rows (module Imessage_stub);
  let res =
    exec_ok ~config
      {|{
          gateConnectors {
            connectorId
            displayName
            channel
            enabled
            configState { state reason }
            botTokenPresent
            credentialSource
            bindingShape
            bindings { __typename }
            gateway {
              enabled
              botTokenPresent
              lastReadyAt
              slackApps { apps { keeperName phase connected workspaceId } }
            }
            imessageConfig { replyMode pollIntervalSec selfChatGuidConfigured }
            imessage {
              pollState replyMode cursorRowid chatDbReadable
              selfChat { state reason }
            }
          }
        }|}
  in
  let connectors = res |> member "data" |> member "gateConnectors" |> to_list in
  let find_conn id =
    List.find (fun c -> c |> member "connectorId" |> to_string = id) connectors
  in
  let slack = find_conn "w2d-slack-stub" in
  Alcotest.(check string) "slack channel" "slack" (slack |> member "channel" |> to_string);
  Alcotest.(check bool) "slack enabled" true (slack |> member "enabled" |> to_bool);
  let is_null field json = json |> member field = `Null in
  Alcotest.(check bool) "slack botTokenPresent is null" true
    (is_null "botTokenPresent" slack);
  Alcotest.(check bool) "slack credentialSource is null" true
    (is_null "credentialSource" slack);
  Alcotest.(check bool) "slack keeps no bindings" true (is_null "bindings" slack);
  Alcotest.(check bool) "slack bindingShape is null" true
    (is_null "bindingShape" slack);
  let gateway = slack |> member "gateway" in
  Alcotest.(check bool) "slack gateway.enabled" true
    (gateway |> member "enabled" |> to_bool);
  Alcotest.(check bool) "slack gateway names no one bot token" true
    (is_null "botTokenPresent" gateway);
  Alcotest.(check bool) "slack gateway has no one ready time" true
    (is_null "lastReadyAt" gateway);
  (match gateway |> member "slackApps" |> member "apps" |> to_list with
   | [ app ] ->
     Alcotest.(check string) "slack app keeperName" "k-alpha"
       (app |> member "keeperName" |> to_string);
     Alcotest.(check string) "slack app phase" "OPEN"
       (app |> member "phase" |> to_string);
     Alcotest.(check string) "slack app workspaceId" "T123"
       (app |> member "workspaceId" |> to_string)
   | apps -> Alcotest.failf "expected one Slack app row, got %d" (List.length apps));
  let imsg = find_conn "w2d-imessage-stub" in
  Alcotest.(check string) "imessage bindings read" "GateConnectorBindingsRead"
    (imsg |> member "bindings" |> member "__typename" |> to_string);
  Alcotest.(check string) "imessage channel" "imessage" (imsg |> member "channel" |> to_string);
  Alcotest.(check bool) "imessage enabled" false (imsg |> member "enabled" |> to_bool);
  Alcotest.(check string) "imessage bindingShape" "CHANNEL_ONLY"
    (imsg |> member "bindingShape" |> to_string);
  Alcotest.(check bool) "imessage chatDbReadable" true
    (imsg |> member "imessage" |> member "chatDbReadable" |> to_bool);
  Alcotest.(check int) "imessage cursorRowid" 42
    (imsg |> member "imessage" |> member "cursorRowid" |> to_int);
  let self_chat = imsg |> member "imessage" |> member "selfChat" in
  Alcotest.(check (pair string string)) "a failed look for the self chat has its reason"
    ("UNREADABLE", "chat.db is busy")
    (self_chat |> member "state" |> to_string, self_chat |> member "reason" |> to_string);
  Alcotest.(check string) "polling configuration failure is distinguishable from off" "INVALID"
    (imsg |> member "configState" |> member "state" |> to_string);
  Alcotest.(check string) "polling configuration reason" "invalid polling settings"
    (imsg |> member "configState" |> member "reason" |> to_string);
  Alcotest.(check bool) "imessageConfig selfChatGuidConfigured" true
    (imsg |> member "imessageConfig" |> member "selfChatGuidConfigured" |> to_bool);
  (* Query.gateConnectors requires CanAdmin (matching sibling gateConnectorNames
     and gateSlackAppChannels): both a Worker and an Admin PAT are refused. *)
  let connectors_probe = "{ gateConnectors { connectorId } }" in
  let worker_connectors =
    exec_ok ~config ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ()) connectors_probe
  in
  Alcotest.(check bool) "a worker gets no gateConnectors data" true
    (member "data" worker_connectors = `Null
     || member "gateConnectors" (member "data" worker_connectors) = `Null);
  Alcotest.(check bool) "a worker is refused gateConnectors" true
    (List.length (member "errors" worker_connectors |> to_list) >= 1);
  let admin_pat_caller =
    let pat_binding =
      Authz_types.Pat_binding.Pat
        { Authz_types.Pat_scope.scope = Authz_local_operator.mcp_pat_scope; expires_at = None }
    in
    Masc_test_deps.gate_caller ~role:Masc_domain.Admin ~pat_binding "test-admin-pat"
  in
  let admin_pat_connectors = exec_ok ~config ~caller:admin_pat_caller connectors_probe in
  Alcotest.(check bool) "an admin PAT gets no gateConnectors data" true
    (member "data" admin_pat_connectors = `Null
     || member "gateConnectors" (member "data" admin_pat_connectors) = `Null);
  Alcotest.(check bool) "an admin PAT is refused gateConnectors" true
    (List.length (member "errors" admin_pat_connectors |> to_list) >= 1);
  (* Cursor pagination on gateConnectorNames *)
  Masc.Keeper_connector_names.remember_many ~base_dir:base_path
    ~connector:"w2d-slack-stub" ~scope:Masc.Keeper_connector_names.Channel
    [ ("C01", "general"); ("C02", "ops"); ("C03", "random") ];
  let p1 =
    exec_ok ~config
      {|{
          gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL, limit: 2) {
            connectorId
            scope
            total
            hasMore
            afterId
            nextAfterId
            mappings { id name }
          }
        }|}
    |> member "data" |> member "gateConnectorNames"
  in
  Alcotest.(check string) "page1 scope" "CHANNEL" (p1 |> member "scope" |> to_string);
  Alcotest.(check int) "page1 total" 3 (p1 |> member "total" |> to_int);
  Alcotest.(check bool) "page1 hasMore" true (p1 |> member "hasMore" |> to_bool);
  Alcotest.(check bool) "page1 afterId is null" true (p1 |> member "afterId" = `Null);
  let next_id = p1 |> member "nextAfterId" |> to_string in
  Alcotest.(check string) "page1 nextAfterId" "C02" next_id;
  let p2 =
    exec_ok ~config
      ~variables_json:(`Assoc [ ("afterId", `String next_id) ])
      {|query NextNames($afterId: String) {
          gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL, afterId: $afterId, limit: 2) {
            total
            hasMore
            afterId
            nextAfterId
            mappings { id name }
          }
        }|}
    |> member "data" |> member "gateConnectorNames"
  in
  Alcotest.(check bool) "page2 hasMore" false (p2 |> member "hasMore" |> to_bool);
  Alcotest.(check string) "page2 echoes afterId" "C02" (p2 |> member "afterId" |> to_string);
  let p2_ids =
    p2 |> member "mappings" |> to_list
    |> List.map (fun m -> m |> member "id" |> to_string)
  in
  Alcotest.(check (list string)) "page2 remaining ids" [ "C03" ] p2_ids;
  (* An invited member is a Worker: the list of every Keeper's learned names
     is the operator's (RFC
     the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D1). *)
  let member_read =
    exec_ok ~config ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ())
      {|{ gateConnectorNames(connector: "w2d-slack-stub", scope: CHANNEL) {
            mappings { id name } } }|}
  in
  Alcotest.(check bool) "a worker gets no names" true
    (member "data" member_read = `Null
     || member "gateConnectorNames" (member "data" member_read) = `Null);
  Alcotest.(check bool) "a worker is refused" true
    (List.length (member "errors" member_read |> to_list) >= 1);
  (* A Keeper's list holds the channels of its own app, not another's. *)
  let module Channels = Masc.Keeper_slack_channel_names in
  let desk = Channels.open_app ~keeper_name:"w2d-desk" ~team_id:"TDESK" in
  let other = Channels.open_app ~keeper_name:"w2d-other" ~team_id:"TOTHER" in
  Fun.protect ~finally:(fun () -> Channels.close desk; Channels.close other) @@ fun () ->
  Channels.remember desk ~channel_id:"C12" ~name:"ops";
  Channels.remember desk ~channel_id:"C11" ~name:"general";
  Channels.remember other ~channel_id:"C11" ~name:"private";
  let app_channels = {|{ gateSlackAppChannels(keeper: "w2d-desk") { id name } }|} in
  Alcotest.(check (list (pair string string)))
    "the channels of the Keeper's own app, by name"
    [ ("C11", "general"); ("C12", "ops") ]
    (exec_ok ~config app_channels
     |> member "data" |> member "gateSlackAppChannels" |> to_list
     |> List.map (fun row ->
          (row |> member "id" |> to_string, row |> member "name" |> to_string)));
  Alcotest.(check bool) "a worker is refused the app's channels" true
    (List.length
       (exec_ok ~config ~caller:(make_worker_caller ~narrowing:Auth.Unnarrowed ()) app_channels
        |> member "errors" |> to_list)
     >= 1);
  Channels.close desk;
  Alcotest.(check int) "removing an app removes its picker entries" 0
    (exec_ok ~config app_channels
     |> member "data" |> member "gateSlackAppChannels" |> to_list |> List.length)

let test_preset_detail_query_union_and_cache () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let query =
    {|query PresetDetail($name: String!) {
        preset(name: $name) {
          __typename
          ... on PresetDetailFound {
            directory
            savedSettings { status reason }
            defaultPrompts { status changes { key } }
            preset {
              name
              description
              createdAt
              promptOverrides { key value bytes templateVariables }
              instructions { keeperFile bytes text }
              assignments { keeper runtime }
              lanes {
                laneId
                enabled
                steps { service model effort thinking ownAccounts request { key valueJson } }
                maxOutputTokens
              }
            }
          }
          ... on PresetDetailNotFound { name }
          ... on PresetDetailUnavailable { name reason }
        }
      }|}
  in
  (* A file in place of the preset store is a failed lookup, not a missing preset. *)
  let blocked_base = Filename.concat base_path "blocked-preset-base" in
  Unix.mkdir blocked_base 0o755;
  let workspace = Filename.concat blocked_base ".masc" in
  Unix.mkdir workspace 0o755;
  let blocked_root = Filename.concat workspace Masc.Prompt_preset.presets_dirname in
  Out_channel.with_open_text blocked_root (fun out -> output_string out "unavailable");
  (match Masc.Prompt_preset.load_detail ~base_path:blocked_base "night-shift" with
   | Masc.Prompt_preset.Preset_unavailable { reason; _ } ->
     Alcotest.(check bool) "preset lookup failure has a reason" true (String.length reason > 0)
   | Masc.Prompt_preset.Preset_loaded _
   | Masc.Prompt_preset.Preset_not_found _
   | Masc.Prompt_preset.Preset_invalid_name _ ->
     Alcotest.fail "failed preset store lookup must be unavailable");
  (* 1. Absent preset -> PresetDetailNotFound *)
  let not_found =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "missing-preset") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "missing preset typename" "PresetDetailNotFound"
    (not_found |> member "__typename" |> to_string);
  Alcotest.(check string) "missing preset name" "missing-preset"
    (not_found |> member "name" |> to_string);
  (* 2. Corrupt preset directory (missing manifest.json) -> PresetDetailUnavailable *)
  let presets_root =
    Filename.concat (Filename.concat base_path ".masc") Masc.Prompt_preset.presets_dirname
  in
  if not (Sys.file_exists presets_root) then Unix.mkdir presets_root 0o755;
  let corrupt_dir = Filename.concat presets_root "corrupt-preset" in
  Unix.mkdir corrupt_dir 0o755;
  let unavail =
    exec_ok ~config ~variables_json:(`Assoc [ ("name", `String "corrupt-preset") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "corrupt preset typename" "PresetDetailUnavailable"
    (unavail |> member "__typename" |> to_string);
  Alcotest.(check bool) "corrupt preset has non-empty reason" true
    (String.length (unavail |> member "reason" |> to_string) > 0);
  (* 3. Valid saved preset and cache invalidation *)
  let make_snapshot description : Masc.Prompt_preset.snapshot =
    { name = "night-shift"
    ; description
    ; created_at = "2026-12-15T00:00:00Z"
    ; default_revisions = None
    ; prompt_overrides =
        [ { Prompt_override_persistence.key = "keeper.system"
          ; value = "Be concise."
          ; authored_against = "abc123"
          ; template_variables = [ "agent" ]
          }
        ]
    ; instructions = [ ("alpha.toml", "Focus on tests.") ]
    ; assignments = [ ("alpha", "default-runtime") ]
    ; lanes =
        [ { owner = Runtime_schema.Builtin Standalone_lane.Librarian
          ; enabled = true
          ; steps =
              Some
                [ { service = Runtime_service.of_name "claude-code"
                  ; model = "claude-opus-5-6"
                  ; effort = None
                  ; thinking = Some true
                  ; accounts = Some [ "second" ]
                  ; request = []
                  }
                ]
          ; max_output_tokens = Some 2048
          }
        ; { owner = Runtime_schema.Builtin Standalone_lane.Verifier
          ; enabled = false
          ; steps = None
          ; max_output_tokens = None
          }
        ]
    }
  in
  ok_or_fail "save preset v1"
    (Masc.Prompt_preset.save ~base_path (make_snapshot "v1 description"));
  let found_v1 =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      ~variables_json:(`Assoc [ ("name", `String "night-shift") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "found preset typename" "PresetDetailFound"
    (found_v1 |> member "__typename" |> to_string);
  let snap_v1 = found_v1 |> member "preset" in
  Alcotest.(check string) "v1 description" "v1 description"
    (snap_v1 |> member "description" |> to_string);
  let lanes = snap_v1 |> member "lanes" |> to_list in
  Alcotest.(check (list string)) "the jobs" [ "librarian_exact"; "verifier_exact" ]
    (List.map (fun lane -> lane |> member "laneId" |> to_string) lanes);
  let own = List.nth lanes 0 in
  let following = List.nth lanes 1 in
  Alcotest.(check (list string)) "the models of a job that lists steps" [ "claude-opus-5-6" ]
    (own |> member "steps" |> to_list
     |> List.map (fun step -> step |> member "model" |> to_string));
  Alcotest.(check int) "its output limit" 2048 (own |> member "maxOutputTokens" |> to_int);
  Alcotest.(check bool) "a job that follows the default order has no steps" true
    (Yojson.Safe.equal (following |> member "steps") `Null);
  (* Overwriting preset invalidates detail cache *)
  ok_or_fail "save preset v2"
    (Masc.Prompt_preset.save ~base_path (make_snapshot "v2 updated"));
  let found_v2 =
    exec_ok ~config ~reads_keeper:(Fun.const true)
      ~variables_json:(`Assoc [ ("name", `String "night-shift") ]) query
    |> member "data" |> member "preset"
  in
  Alcotest.(check string) "v2 description after cache invalidation" "v2 updated"
    (found_v2 |> member "preset" |> member "description" |> to_string)

(* The names stay for everybody, as in the list of presets. The words are the
   Keeper's own. *)
let test_preset_instructions_are_for_who_reads_the_keeper () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path ~config ->
  let snapshot : Masc.Prompt_preset.snapshot =
    { name = "night-shift"
    ; description = "two Keepers"
    ; created_at = "2026-12-15T00:00:00Z"
    ; default_revisions = None
    ; prompt_overrides = []
    ; instructions = [ ("alpha", "Focus on tests."); ("beta", "Keep the notes.") ]
    ; assignments = []
    ; lanes = []
    }
  in
  ok_or_fail "save the preset" (Masc.Prompt_preset.save ~base_path snapshot);
  let read_by reads_keeper =
    exec_ok ~config ~reads_keeper
      {|{ preset(name: "night-shift") {
            ... on PresetDetailFound { preset { instructions { keeperFile text } } }
          } }|}
    |> member "data" |> member "preset" |> member "preset"
    |> member "instructions" |> to_list
    |> List.map (fun row ->
         (row |> member "keeperFile" |> to_string, row |> member "text" |> to_string_option))
  in
  let rows = Alcotest.(list (pair string (option string))) in
  Alcotest.check rows "a caller who reads both"
    [ ("alpha", Some "Focus on tests."); ("beta", Some "Keep the notes.") ]
    (read_by (Fun.const true));
  Alcotest.check rows "a caller who reads one"
    [ ("alpha", Some "Focus on tests."); ("beta", None) ]
    (read_by (String.equal "alpha"))

let test_lane_runs_filters_page_and_detail () =
  let open Yojson.Safe.Util in
  with_workspace @@ fun ~base_path:_ ~config ->
  List.iter
    (fun field_name ->
      Alcotest.(check bool)
        ("field_permissions declares Query." ^ field_name ^ " as CanAdmin")
        true
        (List.exists
           (fun (parent, field, perm) ->
             parent = "Query"
             && field = field_name
             && perm = Graphql_field_permissions.Holds Masc_domain.CanAdmin)
           Graphql_field_permissions.field_permissions))
    [ "laneRuns"; "laneRunsPage"; "laneRun" ];
  let reg = Masc.Exact_lane_run_registry.global () in
  let base_ts = Unix.gettimeofday () +. 10_000.0 in
  let run_done = "w2d-gql-exact-done" in
  let run_running = "w2d-gql-exact-running" in
  Masc.Exact_lane_run_registry.register_running reg ~run_id:run_done
    ~lane:Masc.Exact_lane_run_registry.Librarian ~actor:"w2d-actor"
    ~started_at:base_ts
    ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [ ("q", `String "first") ]));
  ignore
    (Masc.Exact_lane_run_registry.mark_completed reg ~run_id:run_done
       ~outcome:Masc.Exact_lane_run_registry.Succeeded ~elapsed_s:1.25
       ~selected_slot:(Some "slot-1")
       ~usage:
         { input_tokens = 120
         ; output_tokens = 30
         ; cache_creation_input_tokens = 10
         ; cache_read_input_tokens = 5
         ; cost_usd = Some 0.002
         }
       ~output:(`Assoc [ ("ok", `Bool true) ]) ());
  Masc.Exact_lane_run_registry.register_running reg ~run_id:run_running
    ~lane:Masc.Exact_lane_run_registry.Librarian ~actor:"w2d-actor-2"
    ~started_at:(base_ts +. 100.0)
    ~input:(Masc.Exact_lane_run_registry.Exact_input (`Assoc [ ("q", `String "second") ]));
  let admin = make_admin_caller ~narrowing:Auth.Unnarrowed () in
  let loads = ref [] in
  let together =
    Graphql_response_cache.For_testing.with_memo_load_observer
      (fun label -> loads := label :: !loads)
      (fun () ->
        exec_ok ~config ~caller:admin
          {|{
              laneRuns(limit: 1, runKind: EXACT_OUTPUT) { runId }
              page: laneRunsPage(limit: 1, runKind: EXACT_OUTPUT) {
                runs { runId }
                generatedAt
              }
              other: laneRunsPage(status: RUNNING) { generatedAt }
              detail: laneRun(runId: "w2d-gql-exact-running") {
                ... on LaneRunDetailFound { generatedAt run { runId } }
              }
            }|})
    |> member "data"
  in
  let page = member "page" together in
  Alcotest.(check bool) "list and page select the same rows" true
    (member "laneRuns" together = member "runs" page);
  Alcotest.(check string) "aliases share their observation time"
    (member "generatedAt" page |> to_string)
    (member "other" together |> member "generatedAt" |> to_string);
  let detail = member "detail" together in
  Alcotest.(check string) "detail shares the same observation"
    (member "generatedAt" page |> to_string)
    (member "generatedAt" detail |> to_string);
  List.iter (fun key ->
    Alcotest.(check int) ("one request snapshot for " ^ key) 1
      (List.length (List.filter (String.equal key) !loads)))
    [ "lane_runs"; "verification_runs"; "goal_verification_runs" ];
  (* 1. Filter by status=RUNNING + laneId + runKind *)
  let running_only =
    exec_ok ~config ~caller:admin
      {|{
          laneRuns(laneId: "librarian_exact", runKind: EXACT_OUTPUT, status: RUNNING) {
            runId
            actor
            status
            cursor
            elapsedSeconds
            selectedSlot
            slotObservations { state }
          }
        }|}
    |> member "data" |> member "laneRuns" |> to_list
  in
  Alcotest.(check bool) "running run present" true
    (List.exists (fun r -> r |> member "runId" |> to_string = run_running) running_only);
  Alcotest.(check bool) "completed run excluded by status=RUNNING" false
    (List.exists (fun r -> r |> member "runId" |> to_string = run_done) running_only);
  (* 2. Paged query + cursor progression *)
  let page1 =
    exec_ok ~config ~caller:admin
      {|{
          laneRunsPage(laneId: "librarian_exact", runKind: EXACT_OUTPUT, limit: 1) {
            count
            total
            hasMore
            nextCursor
            generatedAt
            runs { runId cursor }
          }
        }|}
    |> member "data" |> member "laneRunsPage"
  in
  Alcotest.(check int) "page1 count" 1 (page1 |> member "count" |> to_int);
  Alcotest.(check bool) "page1 total >= 2" true (page1 |> member "total" |> to_int >= 2);
  Alcotest.(check bool) "page1 hasMore" true (page1 |> member "hasMore" |> to_bool);
  let next_cursor = page1 |> member "nextCursor" |> to_string in
  let page2 =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("cursor", `String next_cursor) ])
      {|query NextLanePage($cursor: String) {
          laneRunsPage(laneId: "librarian_exact", runKind: EXACT_OUTPUT, limit: 1, cursor: $cursor) {
            runs {
              runId
              actor
              elapsedSeconds
              selectedSlot
              completionOrigin
              usage { inputTokens outputTokens cacheCreationInputTokens cacheReadInputTokens costUsd }
            }
          }
        }|}
    |> member "data" |> member "laneRunsPage" |> member "runs" |> to_list
  in
  Alcotest.(check int) "page2 returns 1 row" 1 (List.length page2);
  let r_done = List.hd page2 in
  Alcotest.(check string) "page2 runId is older completed run" run_done
    (r_done |> member "runId" |> to_string);
  Alcotest.(check string) "page2 completionOrigin" "PRODUCER"
    (r_done |> member "completionOrigin" |> to_string);
  Alcotest.(check string) "page2 selectedSlot" "slot-1"
    (r_done |> member "selectedSlot" |> to_string);
  Alcotest.(check int) "page2 usage inputTokens" 120
    (r_done |> member "usage" |> member "inputTokens" |> to_int);
  (* 3. Single-run detail query: Found and NotFound *)
  let detail_query =
    {|query RunDetail($runId: String!) {
        laneRun(runId: $runId) {
          __typename
          ... on LaneRunDetailFound {
            generatedAt
            inputJson
            outputJson
            inputAvailability { state }
            outputAvailability { state }
            skillEvidenceState
            run { runId actor status selectedSlot }
          }
          ... on LaneRunDetailNotFound { runId }
        }
      }|}
  in
  let found =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String run_done) ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "laneRun found typename" "LaneRunDetailFound"
    (found |> member "__typename" |> to_string);
  Alcotest.(check string) "laneRun inputAvailability" "AVAILABLE"
    (found |> member "inputAvailability" |> member "state" |> to_string);
  Alcotest.(check string) "laneRun outputAvailability" "AVAILABLE"
    (found |> member "outputAvailability" |> member "state" |> to_string);
  Alcotest.(check string) "laneRun skillEvidenceState" "NO_KEEPER_SKILLS"
    (found |> member "skillEvidenceState" |> to_string);
  Alcotest.(check bool) "laneRun outputJson present" true
    (found |> member "outputJson" <> `Null);
  let missing =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String "w2d-nonexistent-run") ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "laneRun missing typename" "LaneRunDetailNotFound"
    (missing |> member "__typename" |> to_string);
  Alcotest.(check string) "laneRun missing runId" "w2d-nonexistent-run"
    (missing |> member "runId" |> to_string);
  (* Complete the exact run after its list is captured but before detail hydration. *)
  let completed = ref false in
  let complete_after_list label =
    if String.equal label "verification_runs" && not !completed then (
      completed := true;
      match Masc.Exact_lane_run_registry.mark_completed reg ~run_id:run_running
              ~outcome:Masc.Exact_lane_run_registry.Succeeded ~elapsed_s:1.
              ~selected_slot:(Some "slot-1") ~output:(`String "finished") () with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "fixture could not complete the selected run")
  in
  let observed =
    Graphql_response_cache.For_testing.with_memo_load_observer complete_after_list (fun () ->
      exec_ok ~config ~caller:admin
        {|{
            laneRunsPage(status: RUNNING, runKind: EXACT_OUTPUT, limit: 1) {
              runs { runId status }
            }
            laneRun(runId: "w2d-gql-exact-running") {
              ... on LaneRunDetailFound {
                run { runId status }
                inputAvailability { error { code } }
                outputJson
              }
            }
          }|})
    |> member "data"
  in
  let detail = member "laneRun" observed in
  Alcotest.(check bool) "a completion does not split one observation" true
    (member "run" detail = (member "laneRunsPage" observed |> member "runs" |> to_list |> List.hd));
  Alcotest.(check string) "the result has moved since selection" "SNAPSHOT_CHANGED"
    (member "inputAvailability" detail |> member "error" |> member "code" |> to_string);
  Alcotest.(check bool) "no late result on the running row" true
    (member "outputJson" detail = `Null);
  let fresh =
    exec_ok ~config ~caller:admin
      ~variables_json:(`Assoc [ ("runId", `String run_running) ]) detail_query
    |> member "data" |> member "laneRun"
  in
  Alcotest.(check string) "a new request sees the completion" "SUCCEEDED"
    (member "run" fresh |> member "status" |> to_string)

let suites =
  let open Alcotest in
  [ ( "player"
    , [ test_case "is refused the reads of the workspace"
            `Quick test_player_is_refused_workspace_reads
      ] )
  ; ( "setupInventory"
    , [ test_case "names the runtimes of an account and looks up its login"
            `Quick test_setup_inventory_names_the_runtimes_of_an_account
      ] )
  ; ( "personIntegrations"
    , [ test_case "answers a member and refuses a Player and a service"
            `Quick test_person_integrations_query
      ] )
  ; ( "personalKeepers"
    , [ test_case "maps the Keepers a person owns"
            `Quick test_personal_keepers_view_maps_owned
      ; test_case "answers a person, and refuses a Player, a service and a missing state"
            `Quick test_personal_keepers_query
      ] )
  ; ( "connectorsLanesPreset"
    , [ test_case "GateConnector parity fields and gateConnectorNames cursor pagination"
            `Quick test_gate_connectors_parity_and_names_cursor_pagination
      ; test_case "Query.preset detail union (Found/NotFound/Unavailable) and cache invalidation"
            `Quick test_preset_detail_query_union_and_cache
      ; test_case "a preset's instructions are for who reads the Keeper"
            `Quick test_preset_instructions_are_for_who_reads_the_keeper
      ; test_case "Query.laneRuns filters, laneRunsPage cursor pagination, and laneRun detail"
            `Quick test_lane_runs_filters_page_and_detail
      ] )
  ]
