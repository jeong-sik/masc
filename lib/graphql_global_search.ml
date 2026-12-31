module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
open Result.Syntax

let board_visibility_name = function
  | Board_types.Public -> "PUBLIC"
  | Board_types.Unlisted -> "UNLISTED"
  | Board_types.Internal -> "INTERNAL"
  | Board_types.Direct -> "DIRECT"
;;

let task_status_name = function
  | Masc_domain.Task_status_tag.Todo -> "TODO"
  | Masc_domain.Task_status_tag.Claimed -> "CLAIMED"
  | Masc_domain.Task_status_tag.In_progress -> "IN_PROGRESS"
  | Masc_domain.Task_status_tag.Awaiting_verification -> "AWAITING_VERIFICATION"
  | Masc_domain.Task_status_tag.Done -> "DONE"
  | Masc_domain.Task_status_tag.Cancelled -> "CANCELLED"
;;

let goal_phase_name = function
  | Goal_phase.Kind.Executing -> "EXECUTING"
  | Goal_phase.Kind.Verifying -> "VERIFYING"
  | Goal_phase.Kind.Awaiting_confirmation -> "AWAITING_CONFIRMATION"
  | Goal_phase.Kind.Completed -> "COMPLETED"
  | Goal_phase.Kind.Dropped -> "DROPPED"
  | Goal_phase.Kind.Paused -> "PAUSED"
  | Goal_phase.Kind.Blocked -> "BLOCKED"
;;

let make_fields (type ctx)
    ~(authorize :
       ctx ->
       parent:string ->
       field:string ->
       (Global_search.reader, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let scope_values =
    List.map
      (fun v -> Schema.enum_value (Global_search.scope_name v) ~value:v)
      Global_search.all_of_scope
  in
  let scope_typ = Schema.enum "GlobalSearchScope" ~values:scope_values in
  let scope_arg = Arg.enum "GlobalSearchScope" ~values:scope_values in
  let bucket_status_typ =
    Schema.enum "GlobalSearchBucketStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Global_search.bucket_status_name v) ~value:v)
           Global_search.all_of_bucket_status)
  in
  let degraded_reason_typ =
    Schema.enum "GlobalSearchDegradedReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Global_search.degraded_reason_name v) ~value:v)
           Global_search.all_of_degraded_reason)
  in
  let file_match_kind_typ =
    Schema.enum "GlobalSearchFileMatchKind"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Global_search.file_match_kind_name v) ~value:v)
           Global_search.all_of_file_match_kind)
  in
  let sandbox_backend_typ =
    Schema.enum "GlobalSearchSandboxBackend"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Global_search.sandbox_backend_name v) ~value:v)
           Global_search.all_of_sandbox_backend)
  in
  let sandbox_skip_reason_typ =
    Schema.enum "GlobalSearchSandboxSkipReason"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (Global_search.sandbox_skip_reason_name v) ~value:v)
           Global_search.all_of_sandbox_skip_reason)
  in
  let board_visibility_typ =
    Schema.enum "GlobalSearchBoardVisibility"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (board_visibility_name v) ~value:v)
           [ Board_types.Public
           ; Board_types.Unlisted
           ; Board_types.Internal
           ; Board_types.Direct
           ])
  in
  let task_status_typ =
    Schema.enum "GlobalSearchTaskStatus"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (task_status_name v) ~value:v)
           Masc_domain.Task_status_tag.all)
  in
  let goal_phase_typ =
    Schema.enum "GlobalSearchGoalPhase"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (goal_phase_name v) ~value:v)
           Goal_phase.Kind.all)
  in
  let memo_kind_typ =
    Schema.enum "GlobalSearchMemoKind"
      ~values:
        (List.map
           (fun v ->
             Schema.enum_value (String.uppercase_ascii (Ide_memo.word_of_kind v)) ~value:v)
           Agent_observation.all_annotation_kinds)
  in
  let board_post_hit_typ =
    Schema.obj "GlobalSearchBoardPostHit"
      ~fields:
        [ Schema.field "nodeId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_node_id)
        ; Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_post_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_title)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_snippet)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_author)
        ; Schema.field "hearth"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_hearth)
        ; Schema.field "visibility"
            ~typ:(Schema.non_null board_visibility_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_visibility)
        ; Schema.field "replyCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) -> h.bp_reply_count)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_post_hit) ->
              Masc_domain.iso8601_of_unix_seconds h.bp_updated_at)
        ]
  in
  let board_comment_hit_typ =
    Schema.obj "GlobalSearchBoardCommentHit"
      ~fields:
        [ Schema.field "nodeId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_node_id)
        ; Schema.field "commentId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_comment_id)
        ; Schema.field "postId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_post_id)
        ; Schema.field "postTitle"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_post_title)
        ; Schema.field "offset"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_offset)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_author)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) -> h.bc_snippet)
        ; Schema.field "createdAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.board_comment_hit) ->
              Masc_domain.iso8601_of_unix_seconds h.bc_created_at)
        ]
  in
  let wiki_hit_typ =
    Schema.obj "GlobalSearchWikiHit"
      ~fields:
        [ Schema.field "nodeId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_node_id)
        ; Schema.field "slug"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_slug)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_title)
        ; Schema.field "summary"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_summary)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_snippet)
        ; Schema.field "snippetLine"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_snippet_line)
        ; Schema.field "score"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_score)
        ; Schema.field "updated"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_updated)
        ; Schema.field "tags"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.wiki_hit) -> h.wk_tags)
        ]
  in
  let task_hit_typ =
    Schema.obj "GlobalSearchTaskHit"
      ~fields:
        [ Schema.field "nodeId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_node_id)
        ; Schema.field "taskId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_task_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_title)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_snippet)
        ; Schema.field "status"
            ~typ:(Schema.non_null task_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_status)
        ; Schema.field "priority"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_priority)
        ; Schema.field "assignee"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_assignee)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.task_hit) -> h.tk_updated_at)
        ]
  in
  let goal_hit_typ =
    Schema.obj "GlobalSearchGoalHit"
      ~fields:
        [ Schema.field "nodeId"
            ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_node_id)
        ; Schema.field "goalId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_goal_id)
        ; Schema.field "title"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_title)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_snippet)
        ; Schema.field "phase"
            ~typ:(Schema.non_null goal_phase_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_phase)
        ; Schema.field "priority"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_priority)
        ; Schema.field "updatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.goal_hit) -> h.gl_updated_at)
        ]
  in
  let file_hit_typ =
    Schema.obj "GlobalSearchFileHit"
      ~fields:
        [ Schema.field "repositoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_repository_id)
        ; Schema.field "repositoryName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_repository_name)
        ; Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_path)
        ; Schema.field "matchedLine"
            ~typ:Schema.int
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_line)
        ; Schema.field "snippet"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_snippet)
        ; Schema.field "matchKind"
            ~typ:(Schema.non_null file_match_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.file_hit) -> h.fl_match_kind)
        ]
  in
  let memo_hit_typ =
    Schema.obj "GlobalSearchMemoHit"
      ~fields:
        [ Schema.field "repositoryId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_repository_id)
        ; Schema.field "repositoryName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_repository_name)
        ; Schema.field "path"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_path)
        ; Schema.field "memoLine"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_line)
        ; Schema.field "author"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_author)
        ; Schema.field "kind"
            ~typ:(Schema.non_null memo_kind_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_kind)
        ; Schema.field "text"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : Global_search.memo_hit) -> h.mm_text)
        ]
  in
  let hit_union : (ctx, [ `GlobalSearchHit ]) Schema.abstract_typ =
    Schema.union "GlobalSearchHit"
  in
  let hit_as_board_post = Schema.add_type hit_union board_post_hit_typ in
  let hit_as_board_comment = Schema.add_type hit_union board_comment_hit_typ in
  let hit_as_wiki = Schema.add_type hit_union wiki_hit_typ in
  let hit_as_task = Schema.add_type hit_union task_hit_typ in
  let hit_as_goal = Schema.add_type hit_union goal_hit_typ in
  let hit_as_file = Schema.add_type hit_union file_hit_typ in
  let hit_as_memo = Schema.add_type hit_union memo_hit_typ in
  let inject_hit = function
    | Global_search.Hit_board_post h -> hit_as_board_post h
    | Global_search.Hit_board_comment h -> hit_as_board_comment h
    | Global_search.Hit_wiki h -> hit_as_wiki h
    | Global_search.Hit_task h -> hit_as_task h
    | Global_search.Hit_goal h -> hit_as_goal h
    | Global_search.Hit_file h -> hit_as_file h
    | Global_search.Hit_memo h -> hit_as_memo h
  in
  let bucket_typ =
    Schema.obj "GlobalSearchBucket"
      ~fields:
        [ Schema.field "scope"
            ~typ:(Schema.non_null scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_scope)
        ; Schema.field "status"
            ~typ:(Schema.non_null bucket_status_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_status)
        ; Schema.field "hitCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_hit_count)
        ; Schema.field "truncated"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_truncated)
        ; Schema.field "searchedRootCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_searched_root_count)
        ; Schema.field "unsearchedSandboxCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> b.bk_unsearched_sandbox_count)
        ; Schema.field "hits"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null hit_union)))
            ~args:Arg.[]
            ~resolve:(fun _ (b : Global_search.bucket) -> List.map inject_hit b.bk_hits)
        ]
  in
  let degraded_bucket_typ =
    Schema.obj "GlobalSearchDegradedBucket"
      ~fields:
        [ Schema.field "scope"
            ~typ:(Schema.non_null scope_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Global_search.degraded_bucket) -> d.db_scope)
        ; Schema.field "reason"
            ~typ:(Schema.non_null degraded_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Global_search.degraded_bucket) -> d.db_reason)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Global_search.degraded_bucket) -> d.db_message)
        ]
  in
  let unsearched_sandbox_typ =
    Schema.obj "GlobalSearchUnsearchedSandbox"
      ~fields:
        [ Schema.field "keeper"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Global_search.unsearched_sandbox) -> s.us_keeper)
        ; Schema.field "backend"
            ~typ:(Schema.non_null sandbox_backend_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Global_search.unsearched_sandbox) -> s.us_backend)
        ; Schema.field "reason"
            ~typ:(Schema.non_null sandbox_skip_reason_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Global_search.unsearched_sandbox) -> s.us_reason)
        ; Schema.field "message"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Global_search.unsearched_sandbox) -> s.us_message)
        ]
  in
  let result_typ =
    Schema.obj "GlobalSearchResult"
      ~fields:
        [ Schema.field "query"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_query)
        ; Schema.field "limitPerBucket"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_limit_per_bucket)
        ; Schema.field "scopes"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null scope_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_scopes)
        ; Schema.field "totalHitCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_total_hit_count)
        ; Schema.field "buckets"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null bucket_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_buckets)
        ; Schema.field "degradedBuckets"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null degraded_bucket_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) -> r.gs_degraded_buckets)
        ; Schema.field "unsearchedSandboxes"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null unsearched_sandbox_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Global_search.result_bundle) ->
              r.gs_unsearched_sandboxes)
        ]
  in
  [ Schema.io_field "globalSearch"
      ~doc:
        "Bounded cross-domain search across Board posts, Board comments, \
         Wiki pages, Tasks, Goals, host-checkout files, and Ide_memo \
         annotations. Enforces Board_access and per-Keeper visibility, \
         searches host checkouts only without booting stopped VMs, and \
         reports unsearched sandboxes and degraded buckets explicitly."
      ~typ:(Schema.non_null result_typ)
      ~args:
        Arg.
          [ Arg.arg "limitPerBucket" ~typ:Arg.int
          ; Arg.arg "query" ~typ:(Arg.non_null Arg.string)
          ; Arg.arg "scopes" ~typ:(Arg.list (Arg.non_null scope_arg))
          ]
      ~resolve:(fun info () limit_per_bucket query scopes ->
        let* reader =
          authorize info.ctx ~parent:"Query" ~field:"globalSearch"
        in
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Global_search.search ?limit_per_bucket ?scopes ~reader ~query ()
          |> Result.map_error (fun err ->
            Gql_field_error.Failed (Global_search.query_error_to_string err))))
  ]
;;
