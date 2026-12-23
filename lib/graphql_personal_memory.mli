(** What a Keeper remembers of its conversations with one person. *)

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

val read_keeper_personal_memory : auth:Graphql_keeper_read_access.authorized -> keeper:string -> personal_memory_result_view
