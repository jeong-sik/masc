(** Branches of [Update_http.apply_http_reply] for these knowledge replies:
    the board feed and threads, sub-boards, wiki pages and their index, log,
    search and lint, artifacts with their checks and shares, World Memory,
    memory diffs, the memory internals, facts and activity of one Keeper, the
    fleet's memory health, and memory actions.

    Each function is named after one [Msg.http_reply] constructor without the
    [Reply_] prefix and takes its payload. A record field that no branch read
    is not passed. *)
open Masc_tui_core
open Masc_tui_protocol

val board_feed :
  now:Clock.Mono.t ->
  filter:Wire_board.Feed_filter.t ->
  (Wire_board.board_feed, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
(** A feed or a failure asked with another [filter] than the Board shows is
    dropped: the change of filter sent the read that answers it, or the
    Board sends it when it is shown again. *)

val board_feed_meta :
  filter:Wire_board.Feed_filter.t ->
  Wire_board.board_feed_meta ->
  Model.t ->
  Model.t * Cmd.t list

val board_thread :
  now:Clock.Mono.t ->
  post_id:string ->
  ( Wire_board.board_post * Wire_board.board_comment list , Msg.http_error ) result ->
  Model.t ->
  Model.t * Cmd.t list

val board_thread_meta :
  Wire_board.board_thread_meta ->
  Model.t ->
  Model.t * Cmd.t list

val board_hearths :
  now:Clock.Mono.t ->
  (Wire_board.board_hearth_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_index :
  now:Clock.Mono.t ->
  (Wire_wiki.wiki_index, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_page :
  now:Clock.Mono.t ->
  page:string ->
  (Wire_wiki.wiki_page_detail, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_log :
  now:Clock.Mono.t ->
  (Wire_wiki.wiki_log_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_search :
  now:Clock.Mono.t ->
  (Wire_wiki.wiki_search_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_lint :
  now:Clock.Mono.t ->
  (Wire_wiki.wiki_lint_report, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val wiki_put :
  now:Clock.Mono.t ->
  page:string ->
  (Wire_wiki.wiki_put_result, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val artifacts :
  now:Clock.Mono.t ->
  generation:int ->
  (Wire_artifacts.artifact_entry list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val artifact_detail :
  now:Clock.Mono.t ->
  id:string ->
  (Wire_artifacts.published_artifact_detail, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val artifact_checks :
  now:Clock.Mono.t ->
  (Wire_artifacts.artifact_check_listing, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val artifact_check :
  now:Clock.Mono.t ->
  (Wire_artifacts.artifact_check, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val artifact_share :
  now:Clock.Mono.t ->
  id:string ->
  (Wire_artifacts.artifact_share_result, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val world_memory :
  now:Clock.Mono.t ->
  (Wire_world_memory.world_memory, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val memory_diff :
  now:Clock.Mono.t ->
  keeper:(string option) ->
  window:Knowledge_state.memory_diff_window ->
  (Wire_memory_diff.memory_diff, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_memory_os_internals :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_memory_journal.memory_os_internals, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_memory_facts :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_memory.keeper_memory_facts, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_memory_activity :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_memory.keeper_memory_activity, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_memory_health :
  now:Clock.Mono.t ->
  (Wire_keeper_memory_health.keeper_memory_health_fleet, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val memory_act :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_world_memory.memory_act_answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
