open Masc_board_handlers


(** Board_tool_handlers — non-post mutating / read handlers.

    Hosts the vote / search / profile / reaction / hearths / stats /
    delete / board_cleanup handlers. Post handlers live in
    {!Board_tool_post}, sub-board handlers in {!Board_tool_sub_board},
    curation handlers in {!Board_tool_curation}.

    Stage 10 split of lib/board_tool_adapter/board_tool.ml. *)

open Tool_args

let agent_id_arg ~field args =
  let raw = get_string args field "" |> String.trim in
  if String.equal raw ""
  then Error (Board.Validation_error (field ^ " is required"))
  else Board.Agent_id.of_string raw
;;

let same_agent_id left right =
  String.equal (Board.Agent_id.to_string left) (Board.Agent_id.to_string right)
;;

let board_moderators_from_toml ~missing contents =
  (* A malformed moderator configuration is an operator-side fault: no change
     to the Board call arguments can repair it, so it travels as [Io_error]
     (runtime failure at the tool boundary), not [Validation_error] (which
     maps to a caller-correctable workflow rejection). *)
  let invalid reason =
    Error (Board.Io_error ("board.moderators configuration: " ^ reason))
  in
  match Otoml.Parser.from_string_result contents with
  | Error _ -> invalid "runtime.toml is invalid TOML"
  | Ok toml ->
    (match Otoml.find_opt toml Fun.id [ "board" ] with
     | None -> missing
     | Some board ->
       (match Otoml.get_table board with
        | exception Otoml.Type_error _ -> invalid "[board] must be a table"
        | _ ->
          (match Otoml.find_opt board (Otoml.get_array Otoml.get_string) [ "moderators" ] with
           | exception Otoml.Type_error _ -> invalid "moderators must be an array of keeper names"
           | None -> missing
           | Some names ->
             let rec validate acc = function
               | [] -> Ok (List.rev acc)
               | name :: rest ->
                 (match Board.Agent_id.of_string name with
                  | Ok id -> validate (Board.Agent_id.to_string id :: acc) rest
                  | Error _ -> invalid "moderators contains an invalid keeper name")
             in
             validate [] names)))
;;

let default_board_moderators =
  match Embedded_config.read Config_dir_resolver.runtime_toml_filename with
  | None -> Error (Board.Io_error "embedded runtime.toml is missing")
  | Some contents ->
    board_moderators_from_toml
      ~missing:(Error (Board.Io_error "embedded board.moderators is missing"))
      contents
;;

let configured_board_moderators () =
  match default_board_moderators with
  | Error _ as err -> err
  | Ok default ->
    let resolution =
      Config_dir_resolver.resolve_for_base_path
        ~base_path:(Env_config_core.base_path ())
    in
    let path =
      Filename.concat
        resolution.Config_dir_resolver.config_root.path
        Config_dir_resolver.runtime_toml_filename
    in
    match resolution.config_root.source with
    | Config_dir_resolver.Invalid_env ->
      Error (Board.Io_error ("invalid Board config directory: " ^ resolution.config_root.path))
    | Config_dir_resolver.Env
    | Config_dir_resolver.Local_masc
    | Config_dir_resolver.Missing ->
      (match Unix.lstat path with
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok default
       | exception Unix.Unix_error _ ->
         Error (Board.Io_error ("cannot read Board moderator config: " ^ path))
       | _ ->
         (match Safe_ops.read_file_safe path with
          | Error _ -> Error (Board.Io_error ("cannot read Board moderator config: " ^ path))
          | Ok contents -> board_moderators_from_toml ~missing:(Ok default) contents))
;;

let post_close_authorization ~reader ~action ~post_id ~actor =
  let moderators = configured_board_moderators () in
  let actor_name = Board.Agent_id.to_string actor in
  fun (post : Board.post) ->
    if not (Board_access.can_read ~reader post) then Error (Board.Post_not_found post_id)
    else if same_agent_id post.author actor then Ok ()
    else
      match moderators with
      | Error _ as err -> err
      | Ok names when List.exists (String.equal actor_name) names -> Ok ()
      | Ok _ ->
        Error
          (Board.Unauthorized
             (Printf.sprintf
                "agent %s cannot %s post %s owned by %s: not author or configured Board moderator"
                actor_name action post_id (Board.Agent_id.to_string post.author)))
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

(** Search posts by keyword. With compact=false the first hits are full and the
    rest one line each once the full text would pass the call's inline ceiling. *)
let handle_search ~reader ~result_boundary ~tool_name ~start_time args : Tool_result.result =
  let query = get_string args "query" "" in
  let limit = get_int args "limit" 20 |> max 1 |> min 100 in
  let compact = get_bool args "compact" true in
  if String.equal query ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "query required"
  else (
    let results = Board_dispatch.search ~reader ~query ~limit in
    if Stdlib.List.length results = 0
    then
      Tool_result.make_ok
        ~tool_name
        ~start_time
        ~data:(`String (Printf.sprintf "'%s' 검색 결과 없음" query))
        ()
    else (
      (* A listing does not read threads; the stored count is its only
         source for how many replies each post has. *)
      let header = Printf.sprintf "'%s' 검색 결과 (%d개):\n\n" query (List.length results) in
      let one_line ~intake (post : Board.post) =
        Board_tool_format.format_post_compact ~replies:post.reply_count ~intake post
      in
      let text =
        if compact
        then
          header
          ^ String.concat
              "\n"
              (List.map
                 (fun post ->
                    one_line ~intake:(Board_dispatch.comment_intake post) post)
                 results)
        else
          Board_tool_format.join_search_hits
            ~max_bytes:(Tool_output.result_ceiling_bytes result_boundary)
            ~header
            (List.map
               (fun (post : Board.post) ->
                 (* One read per hit, so its two shapes cannot disagree. *)
                 let intake = Board_dispatch.comment_intake post in
                 { Board_tool_format.full =
                     Board_tool_format.format_post
                       ~replies:post.reply_count
                       ~intake
                       post
                 ; one_line = one_line ~intake post
                 })
               results)
      in
      Tool_result.make_ok ~tool_name ~start_time ~data:(`String text) ()))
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

(** Agent profile. *)
let handle_profile ~reader ~tool_name ~start_time args : Tool_result.result =
  let agent = get_string args "agent" "" in
  if String.equal agent ""
  then
    Tool_result.make_err
      ~tool_name
      ~class_:Tool_result.Workflow_rejection
      ~start_time
      "agent required"
  else (
    let all_posts : Board.post list = Board_dispatch.list_posts ~reader ~limit:1000 () in
    let norm s = String.lowercase_ascii (String.trim s) in
    let agent_norm = norm agent in
    let agent_posts =
      List.filter
        (fun (p : Board.post) ->
           String.equal (norm (Board.Agent_id.to_string p.author)) agent_norm)
        all_posts
    in
    let post_votes =
      List.fold_left
        (fun acc (p : Board.post) -> acc + p.votes_up - p.votes_down)
        0
        agent_posts
    in
    let all_comments : Board.comment list = Board_dispatch.list_comments ~reader () in
    let agent_comments =
      List.filter
        (fun (c : Board.comment) ->
           String.equal (norm (Board.Agent_id.to_string c.author)) agent_norm)
        all_comments
    in
    let comment_votes =
      List.fold_left
        (fun acc (c : Board.comment) -> acc + c.votes_up - c.votes_down)
        0
        agent_comments
    in
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`String
           (Printf.sprintf
              "**%s** 프로필\n게시물: %d개 (%+d점)\n코멘트: %d개 (%+d점)\n총: %+d점"
              agent
              (List.length agent_posts)
              post_votes
              (List.length agent_comments)
              comment_votes
              (post_votes + comment_votes)))
      ())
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

(** Close a post (task-1758/#39356). The author or a configured Board
    moderator uses this agent-facing tool; the operator uses the [CanAdmin]
    dashboard route. The storage boundary requires a non-empty [summary]
    and an explicit successor decision on both surfaces. *)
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
    let authorize = post_close_authorization ~reader ~action:"close" ~post_id ~actor:closed_by in
    (* A non-author learns the refusal before the successor and summary
       checks, as before the in-lock check; set_closed checks again under
       the lock. *)
    match Result.bind (Board_dispatch.get_post ~reader ~post_id) authorize with
    | Error e -> Board_tool_format.error_of_board_error ~tool_name ~start_time e
    | Ok () ->
    let summary = get_string args "summary" "" in
    let successor_id = get_string_opt args "successor_id" in
    let no_successor = Safe_ops.json_bool_opt "no_successor" args in
    let successor =
      match successor_id, no_successor with
      | Some _, Some _ ->
        Error "give successor_id or no_successor, not both"
      | Some id, None -> Ok (Board.Successor id)
      | None, Some true -> Ok Board.No_successor
      | None, Some false ->
        Error
          "no_successor=false is not a decision; pass successor_id or \
           no_successor=true"
      | None, None -> Error "close requires successor_id or no_successor=true"
    in
    match successor with
    | Error msg ->
      Tool_result.make_err
        ~tool_name
        ~class_:Tool_result.Workflow_rejection
        ~start_time
        msg
    | Ok successor ->
    match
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
      post_state_change_error ~failure_prefix:"Close" ~tool_name ~start_time error)
;;

(** Reopen a closed post (task-1758/#39356). The author or a configured
    Board moderator uses this tool; the operator uses the dashboard route.
    Idempotent on an already-open post, same as {!Board_votes.reopen}. *)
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
    let authorize = post_close_authorization ~reader ~action:"reopen" ~post_id ~actor:reopened_by in
    match Board_dispatch.reopen_authorized ~authorize ~post_id with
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
