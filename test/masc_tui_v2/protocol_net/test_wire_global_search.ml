(* Wire decoding and GraphQL path tests for [Query.globalSearch]. *)

open Masc_tui_protocol

let parse raw = Yojson.Safe.from_string raw

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec loop i =
    if i + nlen > hlen then false
    else if String.equal (String.sub haystack i nlen) needle then true
    else loop (i + 1)
  in
  if nlen = 0 then true else loop 0

let test_graphql_paths_for_all_scope_filters () =
  let cases =
    [
      (Wire_global_search.Filter_all, "TuiGlobalSearchQuery");
      (Wire_global_search.Filter_files, "TuiGlobalSearchFilesQuery");
      (Wire_global_search.Filter_memos, "TuiGlobalSearchMemosQuery");
      (Wire_global_search.Filter_board, "TuiGlobalSearchBoardQuery");
      (Wire_global_search.Filter_wiki, "TuiGlobalSearchWikiQuery");
      (Wire_global_search.Filter_work, "TuiGlobalSearchWorkQuery");
    ]
  in
  List.iter
    (fun (scope, op_name) ->
      let path =
        Wire_global_search.global_search_path ~scope ~query:"aurora"
          ~limit_per_bucket:8 ()
      in
      Alcotest.(check bool) (op_name ^ " starts with /graphql?query=") true
        (String.starts_with ~prefix:"/graphql?query=" path);
      Alcotest.(check bool) (op_name ^ " carries operation name") true
        (contains_substring ~needle:op_name path);
      Alcotest.(check bool) (op_name ^ " carries variables") true
        (contains_substring ~needle:"&variables=" path))
    cases

let full_payload_json =
  {|{
    "data": {
      "globalSearch": {
        "query": "aurora",
        "limitPerBucket": 8,
        "scopes": ["BOARD_POSTS", "BOARD_COMMENTS", "WIKI", "TASKS", "GOALS", "FILES", "MEMOS"],
        "totalHitCount": 8,
        "buckets": [
          {
            "scope": "BOARD_POSTS",
            "status": "OK",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 0,
            "hits": [
              {
                "__typename": "GlobalSearchBoardPostHit",
                "nodeId": "BoardPost:post-1",
                "postId": "post-1",
                "title": "Aurora rollout",
                "snippet": "Ship aurora safely",
                "author": "alice",
                "hearth": "ops",
                "visibility": "PUBLIC",
                "replyCount": 3,
                "updatedAt": "2026-12-31T00:00:00Z"
              }
            ]
          },
          {
            "scope": "BOARD_COMMENTS",
            "status": "OK",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 0,
            "hits": [
              {
                "__typename": "GlobalSearchBoardCommentHit",
                "nodeId": "BoardComment:cmt-1",
                "commentId": "cmt-1",
                "postId": "post-1",
                "postTitle": "Aurora rollout",
                "offset": 2,
                "author": "bob",
                "snippet": "Verified aurora metrics",
                "createdAt": "2026-12-31T01:00:00Z"
              }
            ]
          },
          {
            "scope": "WIKI",
            "status": "OK",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 0,
            "hits": [
              {
                "__typename": "GlobalSearchWikiHit",
                "nodeId": "WikiPage:aurora-guide",
                "slug": "aurora-guide",
                "title": "Aurora Guide",
                "summary": "Architecture notes",
                "snippet": "Bounded search details",
                "snippetLine": 14,
                "score": 9.5,
                "updated": "2026-12-31T00:00:00Z",
                "tags": ["search", "ops"]
              }
            ]
          },
          {
            "scope": "TASKS",
            "status": "OK",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 0,
            "hits": [
              {
                "__typename": "GlobalSearchTaskHit",
                "nodeId": "Task:task-42",
                "taskId": "task-42",
                "title": "Wire Ctrl+K search",
                "snippet": "Keep empty open zero-fetch",
                "status": "IN_PROGRESS",
                "priority": 1,
                "assignee": "alice",
                "updatedAt": "2026-12-31T00:00:00Z"
              }
            ]
          },
          {
            "scope": "GOALS",
            "status": "OK",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 0,
            "hits": [
              {
                "__typename": "GlobalSearchGoalHit",
                "nodeId": "Goal:goal-7",
                "goalId": "goal-7",
                "title": "Ship Phase 2 search",
                "snippet": "All 7 scopes live",
                "phase": "EXECUTING",
                "priority": 1,
                "updatedAt": "2026-12-31T00:00:00Z"
              }
            ]
          },
          {
            "scope": "FILES",
            "status": "TRUNCATED",
            "hitCount": 2,
            "truncated": true,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 2,
            "hits": [
              {
                "__typename": "GlobalSearchFileHit",
                "repositoryId": "repo-main",
                "repositoryName": "MASC",
                "path": "lib/search/aurora_index.ml",
                "matchedLine": null,
                "snippet": "lib/search/aurora_index.ml",
                "matchKind": "PATH"
              },
              {
                "__typename": "GlobalSearchFileHit",
                "repositoryId": "repo-main",
                "repositoryName": "MASC",
                "path": "lib/search/global_search.ml",
                "matchedLine": 26,
                "snippet": "let aurora_search = true",
                "matchKind": "CONTENT"
              }
            ]
          },
          {
            "scope": "MEMOS",
            "status": "UNSEARCHED",
            "hitCount": 1,
            "truncated": false,
            "searchedRootCount": 1,
            "unsearchedSandboxCount": 2,
            "hits": [
              {
                "__typename": "GlobalSearchMemoHit",
                "repositoryId": "repo-main",
                "repositoryName": "MASC",
                "path": "lib/ide_memo/ide_memo.ml",
                "memoLine": 12,
                "author": "alice",
                "kind": "DECISION",
                "text": "keep aurora parser zero-regex"
              }
            ]
          }
        ],
        "degradedBuckets": [
          {
            "scope": "FILES",
            "reason": "FILE_TRUNCATED",
            "message": "1 file exceeded per-file scan limits"
          },
          {
            "scope": "MEMOS",
            "reason": "SANDBOX_UNSEARCHED",
            "message": "2 sandboxes not searched"
          }
        ],
        "unsearchedSandboxes": [
          {
            "keeper": "microvm-stopped",
            "backend": "MICRO_VM",
            "reason": "STOPPED_VM_NOT_BOOTED",
            "message": "MicroVM sandbox not searched"
          },
          {
            "keeper": "ssh-gpu",
            "backend": "REMOTE_SSH",
            "reason": "ENDPOINT_OWNED_TREE",
            "message": "Remote SSH sandbox not searched"
          }
        ]
      }
    }
  }|}

let test_decode_all_seven_union_branches_and_metadata () =
  match Wire_global_search.decode_global_search_read (parse full_payload_json) with
  | Error reason -> Alcotest.fail ("expected valid globalSearch decode: " ^ reason)
  | Ok (Wire_global_search.Search_refused { message; _ }) ->
      Alcotest.fail ("unexpected Search_refused: " ^ message)
  | Ok (Wire_global_search.Search_ready res) ->
      Alcotest.(check string) "query" "aurora" res.query;
      Alcotest.(check int) "limit_per_bucket" 8 res.limit_per_bucket;
      Alcotest.(check int) "total_hit_count" 8 res.total_hit_count;
      Alcotest.(check int) "7 scopes" 7 (List.length res.scopes);
      Alcotest.(check int) "7 buckets" 7 (List.length res.buckets);
      Alcotest.(check int) "2 degraded buckets" 2 (List.length res.degraded_buckets);
      Alcotest.(check int) "2 unsearched sandboxes" 2
        (List.length res.unsearched_sandboxes);
      let all_hits =
        List.concat_map (fun (b : Wire_global_search.bucket) -> b.hits) res.buckets
      in
      Alcotest.(check int) "8 decoded hits across 7 union branches" 8
        (List.length all_hits);
      let has_post =
        List.exists
          (function
            | Wire_global_search.Hit_board_post h ->
                String.equal h.post_id "post-1"
                && String.equal h.updated_at "2026-12-31T00:00:00Z"
                && h.hearth = Some "ops"
            | Hit_board_comment _ | Hit_wiki _ | Hit_task _ | Hit_goal _
            | Hit_file _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_comment =
        List.exists
          (function
            | Wire_global_search.Hit_board_comment h ->
                String.equal h.comment_id "cmt-1" && h.offset = 2
            | Hit_board_post _ | Hit_wiki _ | Hit_task _ | Hit_goal _
            | Hit_file _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_wiki =
        List.exists
          (function
            | Wire_global_search.Hit_wiki h ->
                String.equal h.slug "aurora-guide" && h.snippet_line = Some 14
            | Hit_board_post _ | Hit_board_comment _ | Hit_task _ | Hit_goal _
            | Hit_file _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_task =
        List.exists
          (function
            | Wire_global_search.Hit_task h ->
                String.equal h.task_id "task-42"
                && h.status = Wire_global_search.Task_in_progress
            | Hit_board_post _ | Hit_board_comment _ | Hit_wiki _ | Hit_goal _
            | Hit_file _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_goal =
        List.exists
          (function
            | Wire_global_search.Hit_goal h ->
                String.equal h.goal_id "goal-7"
                && h.phase = Wire_global_search.Goal_executing
            | Hit_board_post _ | Hit_board_comment _ | Hit_wiki _ | Hit_task _
            | Hit_file _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_file_path =
        List.exists
          (function
            | Wire_global_search.Hit_file h ->
                String.equal h.path "lib/search/aurora_index.ml"
                && h.matched_line = None
                && h.match_kind = Wire_global_search.Match_path
            | Hit_board_post _ | Hit_board_comment _ | Hit_wiki _ | Hit_task _
            | Hit_goal _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_file_content =
        List.exists
          (function
            | Wire_global_search.Hit_file h ->
                String.equal h.path "lib/search/global_search.ml"
                && h.matched_line = Some 26
                && h.match_kind = Wire_global_search.Match_content
            | Hit_board_post _ | Hit_board_comment _ | Hit_wiki _ | Hit_task _
            | Hit_goal _ | Hit_memo _ ->
                false)
          all_hits
      in
      let has_memo =
        List.exists
          (function
            | Wire_global_search.Hit_memo h ->
                String.equal h.path "lib/ide_memo/ide_memo.ml"
                && h.memo_line = 12
                && h.kind = Wire_global_search.Memo_decision
            | Hit_board_post _ | Hit_board_comment _ | Hit_wiki _ | Hit_task _
            | Hit_goal _ | Hit_file _ ->
                false)
          all_hits
      in
      Alcotest.(check bool) "board post hit" true has_post;
      Alcotest.(check bool) "board comment hit" true has_comment;
      Alcotest.(check bool) "wiki hit" true has_wiki;
      Alcotest.(check bool) "task hit" true has_task;
      Alcotest.(check bool) "goal hit" true has_goal;
      Alcotest.(check bool) "file PATH hit" true has_file_path;
      Alcotest.(check bool) "file CONTENT hit" true has_file_content;
      Alcotest.(check bool) "memo hit" true has_memo;
      Alcotest.(check bool) "FILE_TRUNCATED reason decoded" true
        (List.exists
           (fun (d : Wire_global_search.degraded_bucket) ->
             Wire_global_search.equal_degraded_reason d.reason
               Wire_global_search.Reason_file_truncated)
           res.degraded_buckets);
      Alcotest.(check bool) "unsearched sandbox microvm-stopped decoded" true
        (List.exists
           (fun (u : Wire_global_search.unsearched_sandbox) ->
             String.equal u.keeper "microvm-stopped"
             && u.backend = Wire_global_search.Sandbox_micro_vm
             && u.reason = Wire_global_search.Skip_stopped_vm_not_booted)
           res.unsearched_sandboxes)

let test_graphql_error_classification_and_malformed_rejection () =
  let check_refused label expected_kind raw =
    match Wire_global_search.decode_global_search_read (parse raw) with
    | Ok (Wire_global_search.Search_refused { kind; message }) ->
        Alcotest.(check bool) (label ^ " kind matches") true (kind = expected_kind);
        Alcotest.(check bool) (label ^ " message non-empty") true
          (not (String.equal (String.trim message) ""))
    | Ok (Wire_global_search.Search_ready _) ->
        Alcotest.fail (label ^ ": expected Search_refused, got Search_ready")
    | Error msg -> Alcotest.fail (label ^ ": unexpected decode error: " ^ msg)
  in
  check_refused "FORBIDDEN error" Wire_global_search.Error_forbidden
    {|{"errors":[{"message":"permission denied","extensions":{"code":"FORBIDDEN"}}],"data":null}|};
  check_refused "UNAVAILABLE error" Wire_global_search.Error_server_transient
    {|{"errors":[{"message":"search backend busy","extensions":{"code":"UNAVAILABLE"}}],"data":null}|};
  check_refused "INTERNAL_SERVER_ERROR" Wire_global_search.Error_server_transient
    {|{"errors":[{"message":"internal failure","extensions":{"code":"INTERNAL_SERVER_ERROR"}}],"data":null}|};
  check_refused "query validation error" Wire_global_search.Error_invalid_query
    {|{"errors":[{"message":"query must be at most 200 bytes (got 240)"}],"data":null}|};
  let malformed =
    [
      ("non-object root", {|[]|});
      ("non-array errors", {|{"errors":"bad"}|});
      ("missing data", {|{}|});
      ("negative totalHitCount", {|{"data":{"globalSearch":{"query":"x","limitPerBucket":8,"scopes":[],"totalHitCount":-1,"buckets":[],"degradedBuckets":[],"unsearchedSandboxes":[]}}}|});
      ("unknown hit typename", {|{"data":{"globalSearch":{"query":"x","limitPerBucket":8,"scopes":["FILES"],"totalHitCount":1,"buckets":[{"scope":"FILES","status":"OK","hitCount":1,"truncated":false,"searchedRootCount":1,"unsearchedSandboxCount":0,"hits":[{"__typename":"GlobalSearchFutureHit"}]}],"degradedBuckets":[],"unsearchedSandboxes":[]}}}|});
      ("zero memoLine", {|{"data":{"globalSearch":{"query":"x","limitPerBucket":8,"scopes":["MEMOS"],"totalHitCount":1,"buckets":[{"scope":"MEMOS","status":"OK","hitCount":1,"truncated":false,"searchedRootCount":1,"unsearchedSandboxCount":0,"hits":[{"__typename":"GlobalSearchMemoHit","repositoryId":"r","repositoryName":"R","path":"a.ml","memoLine":0,"author":"a","kind":"COMMENT","text":"hi"}]}],"degradedBuckets":[],"unsearchedSandboxes":[]}}}|});
      ("blank sandbox keeper", {|{"data":{"globalSearch":{"query":"x","limitPerBucket":8,"scopes":["FILES"],"totalHitCount":0,"buckets":[],"degradedBuckets":[],"unsearchedSandboxes":[{"keeper":"  ","backend":"MICRO_VM","reason":"STOPPED_VM_NOT_BOOTED","message":"x"}]}}}|});
    ]
  in
  List.iter
    (fun (label, raw) ->
      Alcotest.(check bool) ("rejects malformed: " ^ label) true
        (Result.is_error (Wire_global_search.decode_global_search_read (parse raw))))
    malformed

let () =
  Alcotest.run "wire_global_search"
    [
      ( "wire_global_search",
        [
          Alcotest.test_case "GraphQL paths cover all 6 scope filters" `Quick
            test_graphql_paths_for_all_scope_filters;
          Alcotest.test_case "decodes all 7 union branches, degradedBuckets, unsearchedSandboxes"
            `Quick test_decode_all_seven_union_branches_and_metadata;
          Alcotest.test_case "classifies GraphQL errors and rejects malformed envelopes" `Quick
            test_graphql_error_classification_and_malformed_rejection;
        ] );
    ]
