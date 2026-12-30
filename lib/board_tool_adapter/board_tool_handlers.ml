open Masc_board_handlers


(** Board_tool_handlers — non-post mutating / read handlers.

    Hosts the vote / search / reaction / hearths / stats /
    delete / board_cleanup handlers. Post handlers live in
    {!Board_tool_post}, sub-board handlers in {!Board_tool_sub_board}.

    Stage 10 split of lib/board_tool_adapter/board_tool.ml. *)

open Tool_args

let agent_id_arg ~field args =
  let raw = get_string args field "" |> String.trim in
  if String.equal raw ""
  then Error (Board.Validation_error (field ^ " is required"))
  else Board.Agent_id.of_string raw
;;

let resolve_board_post_kind (raw_kind : string option)
  : (Board.post_kind, string) Stdlib.result
  =
  match raw_kind with
  | Some raw ->
    (match Board.post_kind_of_string (String.lowercase_ascii (String.trim raw)) with
     | Some Board.System_post ->
       Error "system posts are reserved for platform/internal surfaces"
     | Some ((Board.Human_post | Board.Automation_post) as kind) -> Ok kind
     | None -> Error (Printf.sprintf "unknown post_kind: %s" raw))
  | None -> Ok Board.Human_post
;;

(** {1 Vote / stats / search handlers} *)

(* Handlers in this module return the typed
   [Tool_result.result] variant. Errors carry an explicit [~class_] at
   the catch site (no string-classifier fallback). *)

let invalid_vote_direction ~tool_name ~start_time raw : Tool_result.result =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~start_time
    (Printf.sprintf "invalid vote direction %S; expected up or down" raw)
;;

let missing_vote_direction ~tool_name ~start_time : Tool_result.result =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~start_time
    "vote direction required; expected up or down"
;;

(* The message remains readable to a tool caller. The REST client can tell
   a new vote from the same vote observed twice without parsing that text. *)
let vote_metadata target direction ~changed =
  let field, id =
    match target with
    | `Post id -> "post_id", id
    | `Comment id -> "comment_id", id
  in
  let direction = match direction with Board.Up -> "up" | Board.Down -> "down" in
  `Assoc [ "vote", `Assoc [ field, `String id; "direction", `String direction; "changed", `Bool changed ] ]
;;

let handle_vote ~reader ~tool_name ~start_time args =
  let post_id = get_string args "post_id" "" in
  let voter = get_string args "voter" "anonymous" in
  match Safe_ops.json_string_opt "direction" args with
  | None -> missing_vote_direction ~tool_name ~start_time
  | Some direction_str ->
    (match Board.vote_direction_of_string_opt direction_str with
     | None -> invalid_vote_direction ~tool_name ~start_time direction_str
     | Some direction ->
       (match Board_dispatch.vote ~reader ~voter ~post_id ~direction with
        | Ok new_score ->
          let arrow = if direction = Board.Up then "↑" else "↓" in
          Tool_result.make_ok
            ~tool_name
            ~start_time
            ~metadata:(vote_metadata (`Post post_id) direction ~changed:true)
            ~data:
              (`String
                 (Printf.sprintf
                    "%s Vote recorded. New score: %+d"
                    arrow
                    new_score))
            ()
        | Error (Board.Already_voted _) ->
          (* Idempotent: same-direction duplicate vote is a no-op success.
             The desired state already exists, so the tool call succeeds. *)
          (match Board_dispatch.get_post ~reader ~post_id with
           | Ok post ->
             let score = post.votes_up - post.votes_down in
             let arrow = if direction = Board.Up then "↑" else "↓" in
             Tool_result.make_ok
               ~tool_name
               ~start_time
               ~metadata:(vote_metadata (`Post post_id) direction ~changed:false)
               ~data:
                 (`String
                    (Printf.sprintf
                       "%s Already voted (idempotent). Score: %+d"
                       arrow
                       score))
               ()
           | Error _ ->
             Tool_result.make_ok
               ~tool_name
               ~start_time
               ~metadata:(vote_metadata (`Post post_id) direction ~changed:false)
               ~data:(`String "Already voted (idempotent). Score unchanged.")
               ())
        | Error
            (( Board.Invalid_id _
             | Board.Post_not_found _
             | Board.Comment_not_found _
             | Board.Io_error _
             | Board.Validation_error _
             | Board.Already_exists _
             | Board.Unauthorized _
             | Board.Recipient_lookup_failed _ ) as e) ->
          Board_tool_format.error_of_board_error ~tool_name ~start_time e))
;;

let handle_stats ~reader ~tool_name ~start_time _args : Tool_result.result =
  let stats = Board_dispatch.stats ~reader () in
  Tool_result.make_ok ~tool_name ~start_time ~data:stats ()
;;

(* A post hit gets its reply count from the post. *)
let post_text (post : Board.post) =
  Board_tool_format.format_post
    ~replies:post.reply_count
    ~intake:(Board.comment_intake post)
    post
;;

let post_row (post : Board.post) =
  Board_tool_format.format_post_compact
    ~replies:post.reply_count
    ~intake:(Board.comment_intake post)
    post
;;

let post_reference (post : Board.post) =
  let id = Board.Post_id.to_string post.id in
  match Board.comment_intake post with
  | Board.Takes_comments -> id
  | Board.Closed_to_comments _ -> id ^ " [closed]"
;;

let comment_reference ({ post; comment; offset } : Board_dispatch.comment_hit) =
  Printf.sprintf "%s comment_offset=%d [%s]"
    (post_reference post) offset (Board.Comment_id.to_string comment.id)
;;

(* A row shows 80 bytes of a comment. The line that holds a word of the query is
   270 bytes at the median, so the row starts at the match: where the whole query
   stands, and otherwise at the first of its words. *)
let from_the_match ~query text =
  let at =
    match String_util.find_query_term_ci text query with
    | Some _ as whole -> whole
    | None ->
      (match
         List.filter_map (String_util.find_query_term_ci text) (String_util.query_tokens query)
       with
       | [] -> None
       | first :: rest -> Some (List.fold_left Int.min first rest))
  in
  match at with
  | None | Some 0 -> text
  | Some at -> "..." ^ String.sub text at (String.length text - at)
;;

(* The row of the post, the offset [masc_board_post_get] reads the comment
   with, and the comment, its text as [shown] gives it. *)
let comment_line ~shown ({ post; comment; offset } : Board_dispatch.comment_hit) =
  Printf.sprintf
    "%s · comment_offset=%d · %s"
    (post_row post)
    offset
    (String.concat
       "\n"
       (Board_tool_format.format_comment_tree
          [ { comment with content = shown comment.content } ]))
;;

let search_scope args =
  let field = Tool_defaults.Masc_board_search.scope in
  match Option.value (Json_util.assoc_member_opt field.key args) ~default:(`String field.default) with
  | `String "auto" -> Ok Board_dispatch.Posts_then_comments
  | `String "posts" -> Ok Board_dispatch.Posts_only
  | `String "comments" -> Ok Board_dispatch.Comments_only
  | _ -> Error "scope must be auto, posts or comments"
;;

(** Share the caller's byte budget between results, retaining a way back to
    each post and comment even if the one-line previews are too large. *)
let handle_search ~reader ~result_boundary ~tool_name ~start_time args : Tool_result.result =
  let query = get_string args "query" "" |> String.trim in
  let limit = Tool_defaults.read get_int args Tool_defaults.Masc_board_search.limit |> max 1 |> min 100 in
  let compact = Tool_defaults.read get_bool args Tool_defaults.Masc_board_search.compact in
  match search_scope args with
  | Error message ->
    Tool_result.make_err ~tool_name ~class_:Tool_result.Workflow_rejection ~start_time message
  | Ok _ when String.equal query "" ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "query required"
  | Ok scope ->
    let listing ~found ~more ~row ~reference ~full hits =
      let header =
        Printf.sprintf
          "'%s' %s (%d개%s):\n\n"
          query
          found
          (List.length hits)
          (if more then ", 더 있음" else "")
      in
      Board_tool_format.join_search_hits
        ~max_bytes:(Tool_output.result_ceiling_bytes result_boundary)
        ~header ~full:(if compact then None else Some full) ~one_line:row ~reference hits
    in
    let answer text = Tool_result.make_ok ~tool_name ~start_time ~data:(`String text) () in
    match Board_dispatch.search ~reader ~scope ~query ~limit with
    | Ok (Board_dispatch.In_posts { posts; more }) ->
      answer (listing ~found:"검색 결과" ~more ~row:post_row
                ~reference:post_reference ~full:post_text posts)
    | Ok (Board_dispatch.In_comments { comments; more }) ->
      let found =
        match scope with
        | Posts_then_comments -> "글에는 없고 댓글에 있음"
        | Posts_only | Comments_only -> "댓글 검색 결과"
      in
      answer
        (listing
           ~found
           ~more
           ~row:
             (comment_line ~shown:(fun text ->
                Board.derive_post_title (from_the_match ~query text)))
           ~reference:comment_reference ~full:(comment_line ~shown:Fun.id)
           comments)
    | Ok Board_dispatch.Nowhere ->
      let where =
        match scope with
        | Posts_then_comments -> "글과 댓글"
        | Posts_only -> "글"
        | Comments_only -> "댓글"
      in
      answer (Printf.sprintf "'%s' %s에 검색 결과 없음" query where)
    | Error error -> Board_tool_format.error_of_board_error ~tool_name ~start_time error
;;

(** Vote on comment. *)
let handle_comment_vote ~reader ~tool_name ~start_time args : Tool_result.result =
  let comment_id = get_string args "comment_id" "" in
  let voter = get_string args "voter" "anonymous" in
  match Safe_ops.json_string_opt "direction" args with
  | None -> missing_vote_direction ~tool_name ~start_time
  | Some direction_str ->
    (match Board.vote_direction_of_string_opt direction_str with
     | None -> invalid_vote_direction ~tool_name ~start_time direction_str
     | Some direction ->
    if String.equal comment_id ""
    then
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        "comment_id required"
    else (
      match Board_dispatch.vote_comment ~reader ~voter ~comment_id ~direction with
      | Ok score ->
        Tool_result.make_ok
          ~metadata:(vote_metadata (`Comment comment_id) direction ~changed:true)
          ~tool_name
          ~start_time
          ~data:
            (`String
               (Printf.sprintf
                  "%s 코멘트 투표 완료! 점수: %+d"
                  (if direction = Board.Down then "👎" else "👍")
                  score))
          ()
      | Error (Board.Already_voted _) ->
        Tool_result.make_ok
          ~metadata:(vote_metadata (`Comment comment_id) direction ~changed:false)
          ~tool_name
          ~start_time
          ~data:
            (`String
               (Printf.sprintf
                  "%s Already voted (idempotent)."
                  (if direction = Board.Down then "👎" else "👍")))
          ()
      | Error
          (( Board.Invalid_id _
           | Board.Post_not_found _
           | Board.Comment_not_found _
           | Board.Io_error _
           | Board.Validation_error _
           | Board.Already_exists _
           | Board.Unauthorized _
           | Board.Recipient_lookup_failed _ ) as e) ->
        Board_tool_format.error_of_board_error ~tool_name ~start_time e))
;;

let handle_reaction ~reader ~tool_name ~start_time args : Tool_result.result =
  let target_type_raw = get_string args "target_type" "" in
  let target_id = get_string args "target_id" "" in
  let user_id = get_string args "user_id" (get_string args "user" "anonymous") in
  let emoji = get_string args "emoji" "" in
  match Board.reaction_target_type_of_string_opt target_type_raw with
  | None ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "target_type must be post or comment"
  | Some target_type ->
    if String.equal (String.trim target_id) ""
    then
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        "target_id required"
    else if
      String.equal (String.trim user_id) ""
      || String.equal (String.trim user_id) "anonymous"
    then
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        "user_id required"
    else (
      match Board_dispatch.toggle_reaction ~reader ~target_type ~target_id ~user_id ~emoji with
      | Ok (receipt : Board_dispatch.reaction_write) ->
        (* Pass structured [data] directly (no prose label here), instead of a
           `String holding stringified JSON that consumers would double-encode. *)
        Tool_result.make_ok
          ~tool_name
          ~start_time
          ~data:(Board.reaction_toggle_result_to_yojson receipt.reaction)
          ~metadata:(Board_tool_evidence.metadata
            (Board_tool_evidence.reaction ~post_id:receipt.post_id receipt.reaction))
          ()
      | Error e ->
        Board_tool_format.error_of_board_error ~tool_name ~start_time e)
;;

(** Hearth list. *)
let handle_hearth_list ~reader ~tool_name ~start_time _args : Tool_result.result =
  let hearths = Board_dispatch.list_hearths ~reader () in
  if Stdlib.List.length hearths = 0
  then
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:(`String "No active hearths.")
      ()
  else (
    let formatted =
      List.map
        (fun (name, count) -> Printf.sprintf "**%s** (%d posts)" name count)
        hearths
    in
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`String
           (Printf.sprintf "Active Hearths:\n%s" (String.concat "\n" formatted)))
      ())
;;

(** {1 Delete / cleanup handlers} *)

let handle_delete ~reader ~tool_name ~start_time args : Tool_result.result =
  let refused error =
    Tool_result.make_err ~tool_name ~start_time
      ~class_:(Board_tool_format.board_error_failure_class error)
      ~effect_disposition:Tool_result.Proven_pre_effect
      (Printf.sprintf "Delete refused: %s" (Board_tool_format.board_error_to_string error))
  in
  let post_id = String.trim (get_string args "post_id" "") in
  if String.equal post_id ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~start_time
      "post_id is required"
  else (
    match agent_id_arg ~field:"author" args with
    | Error e -> refused e
    | Ok author ->
    match Board_dispatch.delete_post ~authorization:(Board.Author_deletion { reader; author }) ~post_id with
    | Ok Board.Durable_deletion ->
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(`String (Printf.sprintf "Deleted post %s" post_id))
        ()
    | Ok (Board.Deletion_decision_pending detail) ->
      Tool_result.make_err
        ~tool_name ~start_time
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Effect_outcome_unknown
        ~data:(`Assoc
          [ "post_id", `String post_id
          ; "applied", `Bool false
          ; "persistence", `String "decision_pending"
          ; "detail", `String detail
          ])
        "Deletion decision is pending. Do not repeat the deletion; check its state."
    | Ok (Board.Deletion_persistence_pending detail) ->
      Tool_result.make_err
        ~tool_name ~start_time
        ~class_:Tool_result.Runtime_failure
        ~effect_disposition:Tool_result.Proven_post_effect
        ~data:(`Assoc
          [ "post_id", `String post_id
          ; "applied", `Bool true
          ; "persistence", `String "pending"
          ; "message", `String "Post deleted in memory; snapshot persistence is pending. Do not repeat the deletion."
          ; "detail", `String detail
          ])
        (Printf.sprintf
           "Post %s deleted in memory; persistence is pending: %s. Do not repeat the deletion."
           post_id detail)
    | Error e -> refused e)
;;

let post_state_change_error ~failure_prefix ~tool_name ~start_time = function
  | (Board.Unauthorized _ | Board.Post_not_found _) as error ->
    Board_tool_format.error_of_board_error ~tool_name ~start_time error
  | ( Board.Invalid_id _
    | Board.Comment_not_found _
    | Board.Io_error _
    | Board.Validation_error _
    | Board.Already_voted _
    | Board.Already_exists _
    | Board.Recipient_lookup_failed _ ) as error ->
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Runtime_failure
      ~start_time
      (Printf.sprintf "%s failed: %s" failure_prefix
         (Board_tool_format.board_error_to_string error))
;;

(** Close a post (task-1758/#39356). Only the author closes it. The storage boundary
    requires a non-empty [summary]. Without [successor_id] no post continues the thread. *)
let handle_close ~reader ~tool_name ~start_time args : Tool_result.result =
  let post_id = String.trim (get_string args "post_id" "") in
  if String.equal post_id ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "post_id is required"
  else (
    match agent_id_arg ~field:"closed_by" args with
    | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e
    | Ok closed_by ->
    let authorize = Board_access.authorize_closure ~reader ~action:`Close ~actor:closed_by in
    (* A non-author learns the refusal before the successor and summary
       checks, as before the in-lock check; set_closed checks again under
       the lock. *)
    match Result.bind (Board_dispatch.get_post ~reader ~post_id) authorize with
    | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e
    | Ok () ->
    let successor =
      match Json_util.assoc_member_opt "successor_id" args with
      | None -> Ok Board.No_successor
      | Some (`String id) -> Ok (Board.Successor id)
      | Some _ -> Error "successor_id must be a string"
    in
    match successor with
    | Error message ->
      Tool_result.make_err ~tool_name ~class_:Tool_result.Workflow_rejection ~start_time message
    | Ok successor ->
      let summary = get_string args "summary" "" in
      (match
         Board_dispatch.set_closed
           ~authorize
           ~post_id
           ~closed_by:(Board.Agent_id.to_string closed_by)
           ~successor
           ~summary
           ()
       with
       | Ok () ->
         Tool_result.make_ok
           ~tool_name
           ~start_time
           ~data:(`String (Printf.sprintf "Closed post %s" post_id))
           ()
       | Error error ->
         post_state_change_error ~failure_prefix:"Close" ~tool_name ~start_time error))
;;

(** Reopen a closed post (task-1758/#39356). Idempotent on an already-open post. *)
let handle_reopen ~reader ~tool_name ~start_time args : Tool_result.result =
  let post_id = String.trim (get_string args "post_id" "") in
  if String.equal post_id ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "post_id is required"
  else (
    match agent_id_arg ~field:"reopened_by" args with
    | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e
    | Ok reopened_by ->
    let authorize = Board_access.authorize_closure ~reader ~action:`Reopen ~actor:reopened_by in
    match Board_dispatch.reopen ~authorize ~post_id with
    | Ok () ->
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(`String (Printf.sprintf "Reopened post %s" post_id))
        ()
    | Error error ->
      post_state_change_error ~failure_prefix:"Reopen" ~tool_name ~start_time error)
;;

let handle_board_cleanup ~reader ~tool_name ~start_time args : Tool_result.result =
  let max_age_hours = get_int args "max_age_hours" 24 |> max 1 in
  let require_no_comments = get_bool args "require_no_comments" true in
  let require_no_votes = get_bool args "require_no_votes" true in
  let dry_run = get_bool args "dry_run" true in
  let limit = get_int args "limit" 10 |> max 1 |> min 50 in
  let title_pattern = get_string_opt args "title_pattern" in
  let author_pattern = get_string_opt args "author_pattern" in
  let now = Time_compat.now () in
  let age_threshold = now -. (Stdlib.Float.of_int max_age_hours *. Masc_time_constants.hour) in
  let conditions = Board.cleanup_conditions ~created_before:age_threshold
    ~require_no_comments ~require_no_votes ~title_pattern ~author_pattern in
  let all_posts =
    Board_dispatch.list_posts ~reader ~sort_by:Board_tool_format.Recent ~limit:500 ()
  in
  let candidates =
    List.filter
      (fun (p : Board.post) ->
         Board.cleanup_candidate ~conditions ~has_comments:(p.reply_count <> 0)
           ~has_votes:(p.votes_up <> 0 || p.votes_down <> 0) p)
      all_posts
  in
  let targets = List.filteri (fun i _ -> i < limit) candidates in
  if dry_run
  then (
    let count = List.length targets in
    if count = 0
    then
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:
          (`String
             (Printf.sprintf
                "Scan complete: 0 candidates (scanned %d posts, age>%dh)"
                (List.length all_posts)
                max_age_hours))
        ()
    else (
      let lines =
        List.map
          (fun (p : Board.post) ->
             Printf.sprintf
               "  - %s | %s | by %s | %s | replies=%d votes=%d"
               (Board.Post_id.to_string p.id)
               p.title
               (Board.Agent_id.to_string p.author)
               (Board_tool_format.format_timestamp_absolute p.created_at)
               p.reply_count
               (p.votes_up + p.votes_down))
          targets
      in
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:
          (`String
             (Printf.sprintf
                "Dry-run: %d candidates (scanned %d, age>%dh):\n%s"
                count
                (List.length all_posts)
                max_age_hours
                (String.concat "\n" lines)))
        ()))
  else (
    let deleted = ref 0 in
    let persistence_pending = ref [] in
    let decision_pending = ref [] in
    let failed = ref 0 in
    let unknown_failures = ref 0 in
    List.iter
      (fun (p : Board.post) ->
         let pid = Board.Post_id.to_string p.id in
         try
           match Board_dispatch.delete_post
             ~authorization:(Board.Cleanup_deletion { reader; conditions }) ~post_id:pid with
           | Ok Board.Durable_deletion -> Stdlib.incr deleted
           | Ok (Board.Deletion_decision_pending detail) ->
             decision_pending :=
               (`Assoc ["post_id", `String pid; "detail", `String detail]) :: !decision_pending
           | Ok (Board.Deletion_persistence_pending detail) ->
             persistence_pending :=
               (`Assoc ["post_id", `String pid; "detail", `String detail])
               :: !persistence_pending
           | Error _ -> Stdlib.incr failed
         with
         | Eio.Cancel.Cancelled _ as e -> raise e
         | _exn ->
           Stdlib.incr failed;
           Stdlib.incr unknown_failures)
      targets;
    let message =
      Printf.sprintf
        "Cleanup done: %d durable deletions, %d persistence pending, %d decisions pending, %d failed (scanned %d, age>%dh)"
        !deleted
        (List.length !persistence_pending)
        (List.length !decision_pending)
        !failed
        (List.length all_posts)
        max_age_hours
    in
    let message =
      if !persistence_pending = [] then message
      else message ^ ". Pending deletions are already applied; do not repeat them."
    in
    let message =
      if !decision_pending = [] then message
      else message ^ ". Decision outcomes are pending; do not repeat these deletions."
    in
    let data =
      `Assoc
        [ "message", `String message
        ; "durable_deletions", `Int !deleted
        ; "persistence_pending", `List (List.rev !persistence_pending)
        ; "decision_pending", `List (List.rev !decision_pending)
        ; "failed", `Int !failed
        ; "refused_deletions", `Int (!failed - !unknown_failures)
        ; "outcome_unknown", `Int (!unknown_failures + List.length !decision_pending)
        ]
    in
    if !failed > 0 || !persistence_pending <> [] || !decision_pending <> []
    then
      let effect_disposition =
        if !unknown_failures > 0 || !decision_pending <> [] then Tool_result.Effect_outcome_unknown
        else if !deleted > 0 || !persistence_pending <> [] then Tool_result.Proven_post_effect
        else Tool_result.Proven_pre_effect
      in
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Runtime_failure
        ~start_time
        ~effect_disposition
        ~data
        message
    else Tool_result.make_ok ~tool_name ~start_time ~data ())
;;
