open Result.Syntax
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

type scope_filter =
  | Filter_all
  | Filter_files
  | Filter_memos
  | Filter_board
  | Filter_wiki
  | Filter_work

let equal_scope_filter a b =
  match (a, b) with
  | Filter_all, Filter_all
  | Filter_files, Filter_files
  | Filter_memos, Filter_memos
  | Filter_board, Filter_board
  | Filter_wiki, Filter_wiki
  | Filter_work, Filter_work ->
      true
  | Filter_all, (Filter_files | Filter_memos | Filter_board | Filter_wiki | Filter_work)
  | Filter_files, (Filter_all | Filter_memos | Filter_board | Filter_wiki | Filter_work)
  | Filter_memos, (Filter_all | Filter_files | Filter_board | Filter_wiki | Filter_work)
  | Filter_board, (Filter_all | Filter_files | Filter_memos | Filter_wiki | Filter_work)
  | Filter_wiki, (Filter_all | Filter_files | Filter_memos | Filter_board | Filter_work)
  | Filter_work, (Filter_all | Filter_files | Filter_memos | Filter_board | Filter_wiki) ->
      false

let scope_rank = function
  | Scope_board_posts -> 0
  | Scope_board_comments -> 1
  | Scope_wiki -> 2
  | Scope_tasks -> 3
  | Scope_goals -> 4
  | Scope_files -> 5
  | Scope_memos -> 6

let equal_scope a b = Int.equal (scope_rank a) (scope_rank b)

let bucket_status_rank = function
  | Bucket_ok -> 0
  | Bucket_truncated -> 1
  | Bucket_unsearched -> 2
  | Bucket_unauthorized -> 3
  | Bucket_degraded -> 4

let equal_bucket_status a b = Int.equal (bucket_status_rank a) (bucket_status_rank b)

let degraded_reason_rank = function
  | Reason_unauthorized -> 0
  | Reason_truncated -> 1
  | Reason_file_cap_reached -> 2
  | Reason_byte_cap_reached -> 3
  | Reason_file_truncated -> 4
  | Reason_timeout -> 5
  | Reason_store_unavailable -> 6
  | Reason_partial_checkout_read -> 7
  | Reason_sandbox_unsearched -> 8

let equal_degraded_reason a b =
  Int.equal (degraded_reason_rank a) (degraded_reason_rank b)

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

let global_search_path ~scope ~query ?limit_per_bucket () =
  match scope with
  | Filter_all -> Global_search_graphql_query.get_path ~query ~limit_per_bucket
  | Filter_files -> Global_search_files_graphql_query.get_path ~query ~limit_per_bucket
  | Filter_memos -> Global_search_memos_graphql_query.get_path ~query ~limit_per_bucket
  | Filter_board -> Global_search_board_graphql_query.get_path ~query ~limit_per_bucket
  | Filter_wiki -> Global_search_wiki_graphql_query.get_path ~query ~limit_per_bucket
  | Filter_work -> Global_search_work_graphql_query.get_path ~query ~limit_per_bucket

let require_nonblank ~field value =
  if String.equal (String.trim value) "" then
    Error (Printf.sprintf "globalSearch %s must not be blank" field)
  else Ok value

let require_nonneg ~field value =
  if value < 0 then
    Error (Printf.sprintf "globalSearch %s must be non-negative (got %d)" field value)
  else Ok value

let require_positive ~field value =
  if value <= 0 then
    Error (Printf.sprintf "globalSearch %s must be positive (got %d)" field value)
  else Ok value

let decode_list ~label f items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match f item with
        | Ok value -> loop (idx + 1) (value :: acc) rest
        | Error reason ->
            Error (Printf.sprintf "%s[%d]: %s" label idx reason))
  in
  loop 0 [] items

let decode_hit = function
  | G.GlobalSearchBoardPostHit h ->
      let* post_id = require_nonblank ~field:"postId" h.post_id in
      let* reply_count = require_nonneg ~field:"replyCount" h.reply_count in
      Ok
        (Hit_board_post
           {
             node_id = h.node_id;
             post_id;
             title = h.title;
             snippet = h.snippet;
             author = h.author;
             hearth = Wire_common.nonblank_opt_str h.hearth;
             visibility = h.visibility;
             reply_count;
             updated_at = h.updated_at;
           })
  | G.GlobalSearchBoardCommentHit h ->
      let* comment_id = require_nonblank ~field:"commentId" h.comment_id in
      let* post_id = require_nonblank ~field:"postId" h.post_id in
      let* offset = require_nonneg ~field:"offset" h.offset in
      Ok
        (Hit_board_comment
           {
             node_id = h.node_id;
             comment_id;
             post_id;
             post_title = h.post_title;
             offset;
             author = h.author;
             snippet = h.snippet;
             created_at = h.created_at;
           })
  | G.GlobalSearchWikiHit h ->
      let* slug = require_nonblank ~field:"slug" h.slug in
      let* snippet_line =
        match h.snippet_line with
        | None -> Ok None
        | Some n -> Result.map Option.some (require_positive ~field:"snippetLine" n)
      in
      Ok
        (Hit_wiki
           {
             node_id = h.node_id;
             slug;
             title = h.title;
             summary = h.summary;
             snippet = h.snippet;
             snippet_line;
             score = h.score;
             updated = h.updated;
             tags = h.tags;
           })
  | G.GlobalSearchTaskHit h ->
      let* task_id = require_nonblank ~field:"taskId" h.task_id in
      Ok
        (Hit_task
           {
             node_id = h.node_id;
             task_id;
             title = h.title;
             snippet = h.snippet;
             status = h.status;
             priority = h.priority;
             assignee = Wire_common.nonblank_opt_str h.assignee;
             updated_at = h.updated_at;
           })
  | G.GlobalSearchGoalHit h ->
      let* goal_id = require_nonblank ~field:"goalId" h.goal_id in
      Ok
        (Hit_goal
           {
             node_id = h.node_id;
             goal_id;
             title = h.title;
             snippet = h.snippet;
             phase = h.phase;
             priority = h.priority;
             updated_at = h.updated_at;
           })
  | G.GlobalSearchFileHit h ->
      let* path = require_nonblank ~field:"path" h.path in
      let* matched_line =
        match h.matched_line with
        | None -> Ok None
        | Some n -> Result.map Option.some (require_positive ~field:"matchedLine" n)
      in
      Ok
        (Hit_file
           {
             repository_id = h.repository_id;
             repository_name = h.repository_name;
             path;
             matched_line;
             snippet = h.snippet;
             match_kind = h.match_kind;
           })
  | G.GlobalSearchMemoHit h ->
      let* path = require_nonblank ~field:"path" h.path in
      let* memo_line = require_positive ~field:"memoLine" h.memo_line in
      Ok
        (Hit_memo
           {
             repository_id = h.repository_id;
             repository_name = h.repository_name;
             path;
             memo_line;
             author = h.author;
             kind = h.kind;
             text = h.text;
           })

let decode_bucket (b : G.global_search_bucket) =
  let* hit_count = require_nonneg ~field:"hitCount" b.hit_count in
  let* searched_root_count =
    require_nonneg ~field:"searchedRootCount" b.searched_root_count
  in
  let* unsearched_sandbox_count =
    require_nonneg ~field:"unsearchedSandboxCount" b.unsearched_sandbox_count
  in
  let* hits = decode_list ~label:"hits" decode_hit b.hits in
  Ok
    {
      scope = b.scope;
      status = b.status;
      hit_count;
      truncated = b.truncated;
      searched_root_count;
      unsearched_sandbox_count;
      hits;
    }

let decode_degraded_bucket (d : G.global_search_degraded_bucket) =
  Ok { scope = d.scope; reason = d.reason; message = d.message }

let decode_unsearched_sandbox (u : G.global_search_unsearched_sandbox) =
  let* keeper = require_nonblank ~field:"keeper" u.keeper in
  Ok
    {
      keeper;
      backend = u.backend;
      reason = u.reason;
      message = u.message;
    }

let classify_graphql_error_code = function
  | Some "FORBIDDEN" -> Error_forbidden
  | Some ("UNAVAILABLE" | "INTERNAL_SERVER_ERROR" | "TIMEOUT" | "SERVICE_UNAVAILABLE") ->
      Error_server_transient
  | Some _ | None -> Error_invalid_query

let extract_graphql_error (envelope : Yojson.Safe.t) =
  match envelope with
  | `Assoc fields -> (
      match List.assoc_opt "errors" fields with
      | None | Some `Null | Some (`List []) -> Ok None
      | Some (`List (first :: _)) -> (
          match first with
          | `Assoc err_fields ->
              let message =
                match List.assoc_opt "message" err_fields with
                | Some (`String msg) when not (String.equal (String.trim msg) "") ->
                    String.trim msg
                | Some
                    ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                    | `List _ | `Null | `String _ )
                | None ->
                    "GraphQL query returned an error"
              in
              let code =
                match List.assoc_opt "extensions" err_fields with
                | Some (`Assoc ext_fields) -> (
                    match List.assoc_opt "code" ext_fields with
                    | Some (`String c) -> Some c
                    | Some
                        ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                        | `List _ | `Null )
                    | None ->
                        None)
                | Some
                    ( `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _
                    | `Null | `String _ )
                | None ->
                    None
              in
              Ok (Some (classify_graphql_error_code code, message))
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
          | `List _ ->
              Ok (Some (Error_invalid_query, "GraphQL query returned an error")))
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ ) ->
          Error "GraphQL response 'errors' field must be an array")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "GraphQL response envelope must be a JSON object"

let decode_global_search_read (json : Yojson.Safe.t) =
  let* err_opt = extract_graphql_error json in
  match err_opt with
  | Some (kind, message) -> Ok (Search_refused { kind; message })
  | None -> (
      let* data = Planning_graphql_normalize.extract_normalized_data json in
      match Global_search_graphql_j.query_root_of_string (Yojson.Safe.to_string data) with
      | exception Atdgen_runtime.Oj_run.Error msg ->
          Error ("globalSearch GraphQL decode: " ^ msg)
      | exception Yojson.Json_error msg ->
          Error ("globalSearch JSON decode: " ^ msg)
      | root ->
          let r = root.global_search in
          let* limit_per_bucket =
            require_positive ~field:"limitPerBucket" r.limit_per_bucket
          in
          let* total_hit_count =
            require_nonneg ~field:"totalHitCount" r.total_hit_count
          in
          let* buckets = decode_list ~label:"buckets" decode_bucket r.buckets in
          let* degraded_buckets =
            decode_list ~label:"degradedBuckets" decode_degraded_bucket
              r.degraded_buckets
          in
          let* unsearched_sandboxes =
            decode_list ~label:"unsearchedSandboxes" decode_unsearched_sandbox
              r.unsearched_sandboxes
          in
          Ok
            (Search_ready
               {
                 query = r.query;
                 limit_per_bucket;
                 scopes = r.scopes;
                 total_hit_count;
                 buckets;
                 degraded_buckets;
                 unsearched_sandboxes;
               }))

let scope_label = function
  | Scope_board_posts -> Say.make ~ko:"게시판 글" ~en:"Board posts"
  | Scope_board_comments -> Say.make ~ko:"게시판 댓글" ~en:"Board comments"
  | Scope_wiki -> Say.make ~ko:"위키" ~en:"Wiki"
  | Scope_tasks -> Say.make ~ko:"태스크" ~en:"Tasks"
  | Scope_goals -> Say.make ~ko:"목표" ~en:"Goals"
  | Scope_files -> Say.make ~ko:"파일" ~en:"Files"
  | Scope_memos -> Say.make ~ko:"메모" ~en:"Memos"

let memo_kind_tag = function
  | Memo_comment -> "NOTE"
  | Memo_decision -> "DECISION"
  | Memo_question -> "QUESTION"
  | Memo_bookmark -> "BOOKMARK"

let degraded_reason_label = function
  | Reason_unauthorized -> Say.make ~ko:"권한 없음" ~en:"unauthorized"
  | Reason_truncated -> Say.make ~ko:"일부 결과 생략" ~en:"results truncated"
  | Reason_file_cap_reached -> Say.make ~ko:"파일 상한 도달" ~en:"file cap reached"
  | Reason_byte_cap_reached -> Say.make ~ko:"바이트 상한 도달" ~en:"byte cap reached"
  | Reason_file_truncated -> Say.make ~ko:"일부 파일 부분 검색" ~en:"partial file scan"
  | Reason_timeout -> Say.make ~ko:"시간 초과" ~en:"timed out"
  | Reason_store_unavailable -> Say.make ~ko:"저장소 조회 불가" ~en:"store unavailable"
  | Reason_partial_checkout_read ->
      Say.make ~ko:"일부 체크아웃 읽기 실패" ~en:"partial checkout read"
  | Reason_sandbox_unsearched -> Say.make ~ko:"찾아보지 않음" ~en:"unsearched"

let sandbox_skip_reason_label = function
  | Skip_host_only_mode -> Say.make ~ko:"호스트 전용 검색" ~en:"host-only mode"
  | Skip_stopped_vm_not_booted ->
      Say.make ~ko:"중지된 VM 미부팅" ~en:"stopped VM not booted"
  | Skip_endpoint_owned_tree -> Say.make ~ko:"원격 SSH 트리" ~en:"remote SSH tree"
  | Skip_profile_unreadable ->
      Say.make ~ko:"프로필 읽기 불가" ~en:"profile unreadable"

let sandbox_backend_label = function
  | Sandbox_docker -> "Docker"
  | Sandbox_micro_vm -> "MicroVM"
  | Sandbox_remote_ssh -> "SSH"
  | Sandbox_unknown -> "Sandbox"
