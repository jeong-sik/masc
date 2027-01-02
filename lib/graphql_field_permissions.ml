(* ------------------------------------------------------------------------- *)
(* Declarative field permission table (RFC #57418 §3.2 & §6.3)               *)
(* ------------------------------------------------------------------------- *)

(* Who may enter a field. [Holds] asks the role the caller has; [Owns_provider]
   and [Owns_keeper] ask whether the caller manages providers or Keepers of
   their own, which no role permission says. A service can read state
   without owning a Keeper. [Any_caller] admits every caller the route
   signed in: [node(id:)] leaves the check to the Node type the id names. *)
type field_gate =
  | Any_caller
  | Holds of Masc_domain.permission
  | Owns_provider
  | Owns_keeper

let field_permissions : (string * string * field_gate) list =
  [ ("Query", "node", Any_caller)
  ; ("Query", "planning", Holds Masc_domain.CanReadState)
  ; ("Query", "goals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperGroups", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationRocq", Holds Masc_domain.CanReadState)
  ; ("Query", "reliabilityScorecard", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationEvidence", Holds Masc_domain.CanAdmin)
  ; ("Query", "verificationSummary", Holds Masc_domain.CanReadState)
  ; ("Query", "verificationRequests", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeObservables", Holds Masc_domain.CanReadState)
  ; ("Query", "mcpClients", Holds Masc_domain.CanReadState)
  ; ("Query", "repositories", Holds Masc_domain.CanReadState)
  ; ("Query", "workspaceMemoryLedger", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeResolved", Holds Masc_domain.CanReadState)
  (* The accounts, their logins and the limits they have used, as
     runtimeAccounts is. *)
  ; ("Query", "modelSettings", Holds Masc_domain.CanAdmin)
  ; ("Query", "modelConnections", Holds Masc_domain.CanAdmin)
  ; ("Query", "runtimeAccounts", Holds Masc_domain.CanAdmin)
  (* The operator's Hive settings, schema publish and usage report state (RFC
     the-registry-knows-who-reads-each-field stages 1c and 3b): the
     installation's own outbound link, as runtimeAccounts is. *)
  ; ("Query", "graphqlHiveStatus", Holds Masc_domain.CanAdmin)
  ; ("Query", "presets", Holds Masc_domain.CanReadState)
  ; ("Query", "preset", Holds Masc_domain.CanReadState)
  ; ("Query", "skills", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeMetrics", Holds Masc_domain.CanAdmin)
  (* Connector status exposes every Keeper's bindings, Slack app metadata/scopes/
     errors/strayFiles, and host iMessage paths/selfChatGuid: only an operator
     reads them, matching sibling gateConnectorNames and gateSlackAppChannels. *)
  ; ("Query", "gateConnectors", Holds Masc_domain.CanAdmin)
  (* Every Keeper's learned names, private channels included, with no record
     of who saw them: only the operator who binds channels reads them (RFC
     the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
     D1). *)
  ; ("Query", "gateConnectorNames", Holds Masc_domain.CanAdmin)
  ; ("Query", "gateSlackAppChannels", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperBoardAttention", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperWaitingInventory", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolStats", Holds Masc_domain.CanReadState)
  (* Reads of one Keeper's records: the resolver's per-Keeper read judge
     decides which Keepers the caller sees, as for the REST read of the same
     record. *)
  ; ("Query", "keeperToolCalls", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolCallsBetween", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperConnectorCalls", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperConnectorFailures", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurnToolCalls", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolCallsByExecutionIds", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurnRecords", Holds Masc_domain.CanReadState)
  ; ("Query", "causalWaterfall", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurnDiagnostics", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperFailedTurns", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperCheckpoints", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperPromptCaptures", Holds Masc_domain.CanReadState)
  ; ("Query", "runtimeConfigRaw", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneRuns", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneRunsPage", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneRun", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperMetrics", Holds Masc_domain.CanReadState)
  ; ("Query", "taskLoop", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifactChecks", Holds Masc_domain.CanAdmin)
  ; ("Query", "workspaceMemoryContext", Holds Masc_domain.CanReadState)
  ; ("Query", "harnessHealth", Holds Masc_domain.CanReadState)
  ; ("Query", "harnessCorrections", Holds Masc_domain.CanAdmin)
  ; ("Query", "gateToolEvents", Holds Masc_domain.CanReadState)
  ; ("Query", "dashboardGate", Holds Masc_domain.CanReadState)
  ; ("Query", "candleLedger", Holds Masc_domain.CanReadState)
  ; ("Query", "goalCandle", Holds Masc_domain.CanAdmin)
  ; ("Query", "dashboardLogs", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperSandboxLogs", Holds Masc_domain.CanReadState)
  (* Keeper Memory rows are private reads. The resolver's per-Keeper read judge
     decides who sees them, as the REST routes do, so the table asks for no
     more than CanReadState. *)
  ; ("Query", "keeperMemoryFacts", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryJournal", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryOsInternals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperPersonalMemory", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryHealth", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryHealthFleet", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperMemoryDiff", Holds Masc_domain.CanReadState)
  ; ("Query", "worldMemoryDiff", Holds World_access.read_memory)
  ; ("Query", "configSchema", Holds Masc_domain.CanAdmin)
  ; ("Query", "taskInspection", Holds Masc_domain.CanReadState)
  (* A plan can only be reached through taskInspection. Its body also
     requires the permission that reads it through masc_run_get. *)
  ; ("TaskInspectionBacklog", "runPlan", Holds Masc_domain.CanBroadcast)
  ; ("TaskInspectionArchive", "runPlan", Holds Masc_domain.CanBroadcast)
  ; ("Query", "setupInventory", Holds Masc_domain.CanAdmin)
  ; ("Query", "dashboardShell", Holds Masc_domain.CanReadState)
  ; ("Query", "hostDisk", Holds Masc_domain.CanReadState)
  ; ("Query", "sharedStorage", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageCandidates", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageAddons", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStoragePresets", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageEntries", Holds Masc_domain.CanAdmin)
  ; ("Query", "sharedStorageFile", Holds Masc_domain.CanAdmin)
  ; ("Query", "toolQuality", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperEfficiency", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperGatewaySpend", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperCosts", Holds Masc_domain.CanReadState)
  ; ("Query", "toolSeries", Holds Masc_domain.CanReadState)
  ; ("Query", "modelsMetrics", Holds Masc_domain.CanReadState)
  ; ("Query", "tasks", Holds Masc_domain.CanReadState)
  ; ("Query", "repositoryPulls", Holds Masc_domain.CanReadState)
  ; ("Query", "tuiPreferences", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbay", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayDock", Holds Masc_domain.CanBroadcast)
  ; ("Query", "patchbayDockTargets", Holds Masc_domain.CanBroadcast)
  ; ("Query", "patchbayDraft", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayReseat", Holds Masc_domain.CanReadState)
  ; ("Query", "patchbayCablePassages", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperIdentityConnections", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperAddonSubscriptions", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolApprovals", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperLateApprovalAttempts", Holds Masc_domain.CanAdmin)
  ; ("Query", "prompts", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperToolApprovalModes", Holds Masc_domain.CanReadState)
  ; ("Query", "boardHearths", Holds Masc_domain.CanReadState)
  ; ("Query", "boardSubBoards", Holds Masc_domain.CanReadState)
  ; ("Query", "boardDirectRecipients", Holds Masc_domain.CanBroadcast)
  ; ("Query", "boardPost", Holds Masc_domain.CanReadState)
  ; ("Query", "boardPosts", Holds Masc_domain.CanReadState)
  ; ("Query", "asyncRequests", Holds Masc_domain.CanAdmin)
  ; ("Query", "wikiIndex", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiLog", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiLint", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiPage", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiPages", Holds Masc_domain.CanReadState)
  ; ("Query", "wikiSearch", Holds Masc_domain.CanReadState)
  ; ("Query", "globalSearch", Holds Masc_domain.CanReadState)
  ; ("Query", "worldMemory", Holds World_access.read_memory)
  ; ("Query", "worldConstitution", Holds Masc_domain.CanReadState)
  ; ("Query", "boardPostMemories", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperAsks", Holds Masc_domain.CanReadState)
  ; ("Query", "scheduledAutomation", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifacts", Holds Masc_domain.CanReadState)
  ; ("Query", "publishedArtifact", Holds Masc_domain.CanReadState)
  ; ("Query", "sandboxes", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperCleanup", Holds Masc_domain.CanAdmin)
  ; ("Query", "keeperSandbox", Holds Masc_domain.CanReadState)
  (* Whoever may read state may list the Keepers. What a row says of a Keeper
     its reader may not read is cut in [Keeper_roster_row.row_for_reader]. *)
  ; ("Query", "keepers", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurns", Holds Masc_domain.CanReadState)
  ; ("Query", "dashboardTools", Holds Masc_domain.CanReadState)
  ; ("Query", "providerUsageHistory", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneAddons", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonWebhookReceipts", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonAsks", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonPackageCatalog", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonPackagePreview", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonDeclaration", Holds Masc_domain.CanAdmin)
  ; ("Query", "laneAddonSlice", Holds Masc_domain.CanReadState)
  ; ("Query", "laneAddonActionStatus", Holds Masc_domain.CanReadState)
  ; ("Query", "mergedActivityConnection", Holds Masc_domain.CanReadState)
  ; ("Query", "connectorTurns", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperTurnCollaboration", Holds Masc_domain.CanReadState)
  ; ("Query", "keeperForksFleet", Holds Masc_domain.CanReadState)
  ; ("Query", "personIntegrations", Owns_provider)
  ; ("Query", "personalKeepers", Owns_keeper)
  ; ("Query", "providerAccounts", Owns_provider)
  ; ("Mutation", "saveWikiPage", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "savePatch", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "deletePatch", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "saveKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deleteKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "uploadCheckHarness", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "cancelCheckRun", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "setKeeperGroup", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "generateLaneCover", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "changeSharedStorageGrant", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "changeSharedStorageAddonGrant", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "registerSharedStoragePreset", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "removeSharedStorage", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "registerSharedStorageS3", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "testSharedStorageS3", Holds Masc_domain.CanAdmin)
  (* Web Push carries the operator's own Keepers' waits, so only an
     administrator saves, lists or removes a browser. *)
  ; ("Query", "webPushKey", Holds Masc_domain.CanAdmin)
  ; ("Query", "webPushSubscriptions", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "saveWebPushSubscription", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deleteWebPushSubscription", Holds Masc_domain.CanAdmin)
  (* A private annotation on a readable record. The resolver also requires
     the person's interactive session, including for an administrator. *)
  ; ("Mutation", "saveWorldMemoryReview", Holds Masc_domain.CanReadState)
  ; ("Mutation", "createDirectBoardPost", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "createBoardPost", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "createBoardSubBoard", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "editBoardPost", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "addBoardComment", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "castBoardVote", Holds Masc_domain.CanVote)
  ; ("Mutation", "toggleBoardReaction", Holds Masc_domain.CanVote)
  ; ("Mutation", "setBoardReaction", Holds Masc_domain.CanVote)
  ; ("Mutation", "closeBoardPost", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "reopenBoardPost", Holds Masc_domain.CanBroadcast)
  ; ("Mutation", "setBoardPostPinned", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deleteBoardPost", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "confirmGoal", Holds Masc_domain.CanAdmin)
  (* An override replaces a prompt for every Keeper this server runs. *)
  ; ("Mutation", "savePromptOverride", Holds Masc_domain.CanAdmin)
  ; ("Mutation", "deletePromptOverride", Holds Masc_domain.CanAdmin)
  ]

let authorize_caller (caller : Auth_gate.authenticated) (gate : field_gate) :
    (unit, Gql_field_error.t) result =
  let admitted =
    match gate with
    | Any_caller -> Ok ()
    | Holds perm -> Result.map ignore (Auth_gate.holds caller perm)
    | Owns_provider -> Result.map ignore (Auth_gate.owns_provider caller)
    | Owns_keeper -> Result.map ignore (Auth_gate.owns_keeper caller)
  in
  match admitted with
  | Ok () -> Ok ()
  | Error reason ->
      Error (Gql_field_error.Forbidden (Auth_gate.reason_to_string reason))

let authorize_caller_entry (caller : Auth_gate.authenticated) ~parent ~field :
    (unit, Gql_field_error.t) result =
  match
    List.find_opt
      (fun (p, f, _) -> String.equal p parent && String.equal f field)
      field_permissions
  with
  | None ->
      Error
        (Gql_field_error.Failed
           (Printf.sprintf "Missing permission declaration for %s.%s" parent
              field))
  | Some (_, _, gate) -> authorize_caller caller gate

let authorize_entry (ctx : Graphql_request_context.ctx) ~parent ~field =
  match ctx with
  | Graphql_request_context.Introspection_only ->
      Error (Gql_field_error.Failed "introspection-only context")
  | Graphql_request_context.Live { live; _ } ->
      Result.map (fun () -> live)
        (authorize_caller_entry live.Graphql_request_context.caller ~parent ~field)

(* The library runs the fields of a mutation one after another, each down to its
   leaves. A field answers with what it changed only when it reads nothing the
   field before it had read. *)
let start_mutation ctx ~field =
  Graphql_request_context.forget_reads ctx;
  authorize_entry ctx ~parent:"Mutation" ~field

(* Whether the caller may answer what a Keeper waits for. The two answer routes
   ([/api/v1/keepers/tool-approval] and [/ask-answer]) ask [Private_mutate] of
   the Keeper and, of a PAT, the scope to change a Keeper. A row says yes exactly
   when its POST would be let through: an Admin for an Operator Keeper, only the
   owner for a Person's Keeper. *)
let caller_answers_keeper (live : Graphql_request_context.live_ctx) keeper =
  Result.is_ok
    (Keeper_access.judge ~state:live.Graphql_request_context.sources.authz_state
       ~caller:(Keeper_access.Caller live.Graphql_request_context.caller)
       ~scope:Keeper_access_scope.Private_mutate ~keeper)

(* The root field whose check each Node type takes (RFC every-entity-is-a-node
   §3.1 point 2). [node(id:)] and every edge to the type ask a caller what this
   root asks, so the three answer the same caller the same way. A list root is
   chosen where the single-object root errors on a missing object, as
   [wikiPage] does: the list leaves the object out, as [node(id:)] does. A
   review run has no root of its own: its Goal or its Task leads to it. *)
let node_root_field = function
  | Graphql_node_ref.Goal_node
  | Graphql_node_ref.Goal_verification_review_run_node ->
      "goals"
  | Graphql_node_ref.Mcp_client_node -> "mcpClients"
  | Graphql_node_ref.Task_node
  | Graphql_node_ref.Verification_run_node ->
      "tasks"
  | Graphql_node_ref.Keeper_group_node -> "keeperGroups"
  | Graphql_node_ref.Keeper_tool_approval_node -> "keeperToolApprovals"
  | Graphql_node_ref.Wiki_page_node -> "wikiPages"
  | Graphql_node_ref.Board_post_node
  | Graphql_node_ref.Board_comment_node
  | Graphql_node_ref.Attachment_node ->
      "boardPost"
  | Graphql_node_ref.Board_sub_board_node -> "boardSubBoards"
  | Graphql_node_ref.Repository_node -> "repositories"
  | Graphql_node_ref.Published_artifact_node -> "publishedArtifact"
  | Graphql_node_ref.Keeper_ask_node -> "keeperAsks"
  | Graphql_node_ref.Lane_addon_ask_node -> "laneAddonAsks"
  | Graphql_node_ref.Keeper_node -> "keepers"
  | Graphql_node_ref.Keeper_turn_node -> "connectorTurns"
  | Graphql_node_ref.Prompt_item_node
  | Graphql_node_ref.Prompt_override_node ->
      "prompts"

(* The type check of a Node type whose read context is the request itself:
   the permission row of its root field. *)
let authorize_node_type ctx node_type =
  authorize_entry ctx ~parent:"Query" ~field:(node_root_field node_type)
