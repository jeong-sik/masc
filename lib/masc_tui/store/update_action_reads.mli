(** What the key and slash reducers of [Update_actions] and the key handling
    of [Update_input] look up before they act: the Keeper, lane, post, artifact
    or wardrobe an action applies to, and a few values derived from them.

    No function here returns a model or a command. [sync_settings_live_tui]
    returns the settings store it is given with the live theme, language and
    board sort written into it; its caller puts that store back into the
    model. *)

open Masc_tui_core
open Masc_tui_protocol

val file_peek_context_lines : int

val active_memory_reading :
  Model.t -> Knowledge_store.memory_reading_entry option

val next_theme_preset : Theme.preset -> Theme.preset

val extract_first_http_url : string -> string option

val viewed_keeper_name : Model.t -> string option

val latest_keeper_reply_text : Model.t -> (string * string) option

val loaded_alphatex_sources : Model.t -> string list option

val find_actionable_ask : Model.t -> Wire_work.ask_row option

val sync_settings_live_tui : Model.t -> Config_store.t -> Config_store.t

val resolve_memory_act_keeper : Model.t -> string option

val runtime_config_revision_opt : Model.t -> string option

val selected_lane_for_crud : Model.t -> Wire_runtime.failover_lane option

val selected_board_post_for_crud : Model.t -> Wire_knowledge.board_post option

val thread_vote_target :
  post_id:string -> Knowledge_store.t -> Knowledge_store.vote_target option

val keeper_is_offline : Wire_fleet.keeper_health -> bool

val selected_keeper_name_for_lifecycle : Model.t -> string option

val selected_keeper_for_lifecycle : Model.t -> Wire_fleet.keeper_summary option

val active_keeper_for_tab : Nav.keeper_tab -> Model.t -> string option

val next_code_scope : Model.t -> Wire_infra.workspace_scope

val active_artifact_target : Model.t -> Wire_knowledge.artifact_entry option

val active_keeper_for_context : Model.t -> string option

val flow_pager_keeper : Model.t -> string option

val board_work_keeper : Model.t -> string option

val active_wardrobe_target : Model.t -> Wire_wardrobe.target option
(** The wardrobe the Keepers work tab shows, if any. *)

val board_recovery_keeper : Model.t -> string option

val resolve_slash_lifecycle_keeper : Model.t -> string option -> string option
