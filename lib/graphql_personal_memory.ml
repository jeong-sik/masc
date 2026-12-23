(* ========================================================================= *)
(* 6. Query.keeperPersonalMemory (/api/v1/keepers/:k/memory/personal)        *)
(* ========================================================================= *)

type personal_memory_account_view =
  { pma_kind : string
  ; pma_version : int
  ; pma_user_id : string
  }

type personal_memory_conversation_view =
  { pmc_kind : string
  ; pmc_guild_id : string option
  ; pmc_channel_id : string
  }

type personal_memory_fact_view =
  { pmf_memory_id : string
  ; pmf_account : personal_memory_account_view
  ; pmf_account_name : string option
  ; pmf_conversation : personal_memory_conversation_view
  ; pmf_server_name : string option
  ; pmf_channel_name : string option
  ; pmf_claim : string
  ; pmf_first_seen : float
  ; pmf_last_seen : float
  ; pmf_evidence_message_ids : string list
  }

type personal_memory_present_view =
  { pmp_keeper : string
  ; pmp_revision : int
  ; pmp_facts : personal_memory_fact_view list
  }

type personal_memory_read_error_view =
  { pmre_keeper : string
  ; pmre_read_error : string
  }

type personal_memory_result_view =
  | Pmr_absent of string
  | Pmr_present of personal_memory_present_view
  | Pmr_read_error of personal_memory_read_error_view

let seen_discord_name ~base_path scope id =
  Keeper_connector_names.recall ~base_dir:base_path
    ~connector:Channel_gate_discord_state.channel ~scope ~id

let project_personal_fact ~base_path
    ((fact : Keeper_memory_os_types.fact),
     (observation : Keeper_memory_os_types.personal_observation)) :
    personal_memory_fact_view =
  let (Connector_memory_scope.Discord { account; guild_id; channel_id }) =
    observation.scope
  in
  let user_id = Connector_account_ref.discord_user_id account in
  { pmf_memory_id = Keeper_memory_os_types.memory_id fact
  ; pmf_account =
      { pma_kind = "discord_user"; pma_version = 1; pma_user_id = user_id }
  ; pmf_account_name =
      seen_discord_name ~base_path Keeper_connector_names.Person user_id
  ; pmf_conversation =
      { pmc_kind = "discord"
      ; pmc_guild_id = guild_id
      ; pmc_channel_id = channel_id
      }
  ; pmf_server_name =
      Option.bind guild_id (fun id ->
          seen_discord_name ~base_path Keeper_connector_names.Server id)
  ; pmf_channel_name =
      seen_discord_name ~base_path Keeper_connector_names.Channel channel_id
  ; pmf_claim = fact.claim
  ; pmf_first_seen = fact.first_seen
  ; pmf_last_seen = fact.last_seen
  ; pmf_evidence_message_ids = observation.message_ids
  }

let read_keeper_personal_memory ~(auth : Graphql_keeper_read_access.authorized) ~keeper :
    personal_memory_result_view =
  let base_path = auth.Graphql_keeper_read_access.config.Workspace.base_path in
  let keepers_dir = Graphql_keeper_memory.memory_os_keepers_dir auth.Graphql_keeper_read_access.config in
  let outcome =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_logs_and_keeper_memory.keeperPersonalMemory" (fun () ->
        match
          Keeper_memory_os_current.read_personal_inventory ~keepers_dir
            ~keeper_id:keeper
        with
        | Error detail -> Error detail
        | Ok None -> Ok None
        | Ok
            (Some
               ({ snapshot_revision; personal_facts } :
                 Keeper_memory_os_current.personal_inventory)) ->
            let facts =
              List.map (project_personal_fact ~base_path) personal_facts
            in
            Ok
              (Some
                 { pmp_keeper = keeper
                 ; pmp_revision = snapshot_revision
                 ; pmp_facts = facts
                 }))
  in
  match outcome with
  | Error detail ->
      Pmr_read_error { pmre_keeper = keeper; pmre_read_error = detail }
  | Ok inventory_opt -> (
      let actor = Auth_gate.actor_of_principal auth.Graphql_keeper_read_access.caller.Auth_gate.principal in
      Log.Keeper.info "admin personal Memory read keeper=%s actor=%s" keeper
        actor;
      match inventory_opt with
      | None -> Pmr_absent keeper
      | Some present -> Pmr_present present)
