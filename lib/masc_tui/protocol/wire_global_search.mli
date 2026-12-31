(** Wire codec and request path builders for GraphQL [Query.globalSearch]. *)

open Masc_tui_core
module G = Global_search_graphql_t

type scope = G.global_search_scope =
  | Scope_board_posts
  | Scope_board_comments
  | Scope_wiki
  | Scope_tasks
  | Scope_goals
  | Scope_files
  | Scope_memos

type bucket_status = G.global_search_bucket_status =
  | Bucket_ok
  | Bucket_truncated
  | Bucket_unsearched
  | Bucket_unauthorized
  | Bucket_degraded

type degraded_reason = G.global_search_degraded_reason =
  | Reason_unauthorized
  | Reason_truncated
  | Reason_file_cap_reached
  | Reason_byte_cap_reached
  | Reason_file_truncated
  | Reason_timeout
  | Reason_store_unavailable
  | Reason_partial_checkout_read
  | Reason_sandbox_unsearched

type board_visibility = G.global_search_board_visibility =
  | Vis_public
  | Vis_unlisted
  | Vis_internal
  | Vis_direct

type task_status = G.global_search_task_status =
  | Task_todo
  | Task_claimed
  | Task_in_progress
  | Task_awaiting_verification
  | Task_done
  | Task_cancelled

type goal_phase = G.global_search_goal_phase =
  | Goal_executing
  | Goal_verifying
  | Goal_awaiting_confirmation
  | Goal_completed
  | Goal_dropped
  | Goal_paused
  | Goal_blocked

type file_match_kind = G.global_search_file_match_kind =
  | Match_path
  | Match_content

type memo_kind = G.global_search_memo_kind =
  | Memo_comment
  | Memo_decision
  | Memo_question
  | Memo_bookmark

type sandbox_backend = G.global_search_sandbox_backend =
  | Sandbox_docker
  | Sandbox_micro_vm
  | Sandbox_remote_ssh
  | Sandbox_unknown

type sandbox_skip_reason = G.global_search_sandbox_skip_reason =
  | Skip_host_only_mode
  | Skip_stopped_vm_not_booted
  | Skip_endpoint_owned_tree
  | Skip_profile_unreadable

(** TUI scope filter corresponding to the generated GraphQL query operations. *)
type scope_filter =
  | Filter_all
  | Filter_files
  | Filter_memos
  | Filter_board
  | Filter_wiki
  | Filter_work

val equal_scope_filter : scope_filter -> scope_filter -> bool
val equal_scope : scope -> scope -> bool
val equal_bucket_status : bucket_status -> bucket_status -> bool
val equal_degraded_reason : degraded_reason -> degraded_reason -> bool

type board_post_hit = {
  node_id : string;
  post_id : string;
  title : string;
  snippet : string;
  author : string;
  hearth : string option;
  visibility : board_visibility;
  reply_count : int;
  updated_at : string;
}

type board_comment_hit = {
  node_id : string;
  comment_id : string;
  post_id : string;
  post_title : string;
  offset : int;
  author : string;
  snippet : string;
  created_at : string;
}

type wiki_hit = {
  node_id : string;
  slug : string;
  title : string;
  summary : string;
  snippet : string;
  snippet_line : int option;
  score : float;
  updated : string;
  tags : string list;
}

type task_hit = {
  node_id : string;
  task_id : string;
  title : string;
  snippet : string;
  status : task_status;
  priority : int;
  assignee : string option;
  updated_at : string;
}

type goal_hit = {
  node_id : string;
  goal_id : string;
  title : string;
  snippet : string;
  phase : goal_phase;
  priority : int;
  updated_at : string;
}

type file_hit = {
  repository_id : string;
  repository_name : string;
  path : string;
  matched_line : int option;
  snippet : string;
  match_kind : file_match_kind;
}

type memo_hit = {
  repository_id : string;
  repository_name : string;
  path : string;
  memo_line : int;
  author : string;
  kind : memo_kind;
  text : string;
}

type hit =
  | Hit_board_post of board_post_hit
  | Hit_board_comment of board_comment_hit
  | Hit_wiki of wiki_hit
  | Hit_task of task_hit
  | Hit_goal of goal_hit
  | Hit_file of file_hit
  | Hit_memo of memo_hit

type bucket = {
  scope : scope;
  status : bucket_status;
  hit_count : int;
  truncated : bool;
  searched_root_count : int;
  unsearched_sandbox_count : int;
  hits : hit list;
}

type degraded_bucket = {
  scope : scope;
  reason : degraded_reason;
  message : string;
}

type unsearched_sandbox = {
  keeper : string;
  backend : sandbox_backend;
  reason : sandbox_skip_reason;
  message : string;
}

type global_search_result = {
  query : string;
  limit_per_bucket : int;
  scopes : scope list;
  total_hit_count : int;
  buckets : bucket list;
  degraded_buckets : degraded_bucket list;
  unsearched_sandboxes : unsearched_sandbox list;
}

type global_search_error_class =
  | Error_forbidden
  | Error_invalid_query
  | Error_server_transient

type global_search_read =
  | Search_ready of global_search_result
  | Search_refused of {
      kind : global_search_error_class;
      message : string;
    }

val global_search_path :
  scope:scope_filter ->
  query:string ->
  ?limit_per_bucket:int ->
  unit ->
  string
(** Percent-encoded [GET /graphql?query=...] path for [Query.globalSearch]. *)

val decode_global_search_read :
  Yojson.Safe.t -> (global_search_read, string) result
(** Decode a GraphQL envelope for [Query.globalSearch]. Typed GraphQL errors
    become [Ok (Search_refused _)] so the executor preserves HTTP retryability;
    malformed envelopes or invalid field shapes return [Error _]. *)

val scope_label : scope -> Say.t
val memo_kind_tag : memo_kind -> string
val degraded_reason_label : degraded_reason -> Say.t
val sandbox_skip_reason_label : sandbox_skip_reason -> Say.t
val sandbox_backend_label : sandbox_backend -> string
