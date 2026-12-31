(** Cross-domain bounded global search over MASC workspace stores and host
    checkouts.

    Privacy & authorization invariants:
    - Board posts and comments require an active human workspace member
      ([is_human_member = true]) and enforce {!Masc_board_handlers.Board_access}
      on every post and parent post before counting or limiting results.
    - Sandboxes listed in [gs_unsearched_sandboxes] are filtered by
      [reads_keeper] so another person's private Person Keeper is never leaked.
    - File and memo scans inspect host checkouts only (skipping confidential
      components and symlinks) and never boot stopped VMs or contact remote
      sandboxes. *)

type scope =
  | Board_posts
  | Board_comments
  | Wiki
  | Tasks
  | Goals
  | Files
  | Memos
[@@deriving enumerate]

val scope_name : scope -> string

type bucket_status =
  | Bucket_ok
  | Bucket_truncated
  | Bucket_unsearched
  | Bucket_unauthorized
  | Bucket_degraded
[@@deriving enumerate]

val bucket_status_name : bucket_status -> string

type degraded_reason =
  | Reason_unauthorized
  | Reason_truncated
  | Reason_file_cap_reached
  | Reason_byte_cap_reached
  | Reason_file_truncated
  | Reason_timeout
  | Reason_store_unavailable
  | Reason_partial_checkout_read
  | Reason_sandbox_unsearched
[@@deriving enumerate]

val degraded_reason_name : degraded_reason -> string

type file_match_kind =
  | Match_path
  | Match_content
[@@deriving enumerate]

val file_match_kind_name : file_match_kind -> string

type sandbox_backend =
  | Sandbox_docker
  | Sandbox_micro_vm
  | Sandbox_remote_ssh
  | Sandbox_unknown
[@@deriving enumerate]

val sandbox_backend_name : sandbox_backend -> string

type sandbox_skip_reason =
  | Skip_host_only_mode
  | Skip_stopped_vm_not_booted
  | Skip_endpoint_owned_tree
  | Skip_profile_unreadable
[@@deriving enumerate]

val sandbox_skip_reason_name : sandbox_skip_reason -> string

type board_post_hit =
  { bp_post_id : string
  ; bp_node_id : string
  ; bp_title : string
  ; bp_snippet : string
  ; bp_author : string
  ; bp_hearth : string option
  ; bp_visibility : Board_types.visibility
  ; bp_reply_count : int
  ; bp_updated_at : float
  }

type board_comment_hit =
  { bc_comment_id : string
  ; bc_node_id : string
  ; bc_post_id : string
  ; bc_post_title : string
  ; bc_offset : int
  ; bc_author : string
  ; bc_snippet : string
  ; bc_created_at : float
  }

type wiki_hit =
  { wk_slug : string
  ; wk_node_id : string
  ; wk_title : string
  ; wk_summary : string
  ; wk_snippet : string
  ; wk_snippet_line : int option
  ; wk_score : float
  ; wk_updated : string
  ; wk_tags : string list
  }

type task_hit =
  { tk_task_id : string
  ; tk_node_id : string
  ; tk_title : string
  ; tk_snippet : string
  ; tk_status : Masc_domain.Task_status_tag.t
  ; tk_priority : int
  ; tk_assignee : string option
  ; tk_updated_at : string
  }

type goal_hit =
  { gl_goal_id : string
  ; gl_node_id : string
  ; gl_title : string
  ; gl_snippet : string
  ; gl_phase : Goal_phase.Kind.t
  ; gl_priority : int
  ; gl_updated_at : string
  }

type file_hit =
  { fl_repository_id : string
  ; fl_repository_name : string
  ; fl_path : string
  ; fl_line : int option
  ; fl_snippet : string
  ; fl_match_kind : file_match_kind
  }

type memo_hit =
  { mm_repository_id : string
  ; mm_repository_name : string
  ; mm_path : string
  ; mm_line : int
  ; mm_author : string
  ; mm_kind : Agent_observation.annotation_kind
  ; mm_text : string
  }

type hit =
  | Hit_board_post of board_post_hit
  | Hit_board_comment of board_comment_hit
  | Hit_wiki of wiki_hit
  | Hit_task of task_hit
  | Hit_goal of goal_hit
  | Hit_file of file_hit
  | Hit_memo of memo_hit

type bucket =
  { bk_scope : scope
  ; bk_status : bucket_status
  ; bk_hit_count : int
  ; bk_truncated : bool
  ; bk_searched_root_count : int
  ; bk_unsearched_sandbox_count : int
  ; bk_hits : hit list
  }

type degraded_bucket =
  { db_scope : scope
  ; db_reason : degraded_reason
  ; db_message : string
  }

type unsearched_sandbox =
  { us_keeper : string
  ; us_backend : sandbox_backend
  ; us_reason : sandbox_skip_reason
  ; us_message : string
  }

type result_bundle =
  { gs_query : string
  ; gs_limit_per_bucket : int
  ; gs_scopes : scope list
  ; gs_total_hit_count : int
  ; gs_buckets : bucket list
  ; gs_degraded_buckets : degraded_bucket list
  ; gs_unsearched_sandboxes : unsearched_sandbox list
  }

type query_error =
  | Blank_query
  | Query_too_long of
      { actual_bytes : int
      ; max_bytes : int
      }
  | Invalid_query_characters

val query_error_to_string : query_error -> string

type limits =
  { max_query_bytes : int
  ; default_limit_per_bucket : int
  ; max_limit_per_bucket : int
  ; max_files_scanned : int
  ; max_total_bytes_scanned : int
  ; max_single_file_bytes : int
  ; max_dir_entries : int
  ; max_content_hits_per_file : int
  ; deadline_sec : float
  }

val default_limits : limits

type reader =
  { base_path : string
  ; is_human_member : bool
  ; board_reader : Masc_board_handlers.Board_access.reader
  ; reads_keeper : string -> bool
  ; load_tasks : unit -> (Masc_domain.task list, string) result
  ; load_goals : unit -> (Goal_store.goal list, Goal_store.unavailable) result
  }

val search
  :  ?limits:limits
  -> ?now:(unit -> float)
  -> ?limit_per_bucket:int
  -> ?scopes:scope list
  -> reader:reader
  -> query:string
  -> unit
  -> (result_bundle, query_error) result
(** Run bounded search across the requested [scopes] (defaulting to
    {!all_of_scope} when omitted). Propagates [Eio.Cancel.Cancelled]. *)
