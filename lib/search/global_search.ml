module StringSet = Set.Make (String)

type scope =
  | Board_posts
  | Board_comments
  | Wiki
  | Tasks
  | Goals
  | Files
  | Memos
[@@deriving enumerate]

let scope_name = function
  | Board_posts -> "BOARD_POSTS"
  | Board_comments -> "BOARD_COMMENTS"
  | Wiki -> "WIKI"
  | Tasks -> "TASKS"
  | Goals -> "GOALS"
  | Files -> "FILES"
  | Memos -> "MEMOS"
;;

type bucket_status =
  | Bucket_ok
  | Bucket_truncated
  | Bucket_unsearched
  | Bucket_unauthorized
  | Bucket_degraded
[@@deriving enumerate]

let bucket_status_name = function
  | Bucket_ok -> "OK"
  | Bucket_truncated -> "TRUNCATED"
  | Bucket_unsearched -> "UNSEARCHED"
  | Bucket_unauthorized -> "UNAUTHORIZED"
  | Bucket_degraded -> "DEGRADED"
;;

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

let degraded_reason_name = function
  | Reason_unauthorized -> "UNAUTHORIZED"
  | Reason_truncated -> "TRUNCATED"
  | Reason_file_cap_reached -> "FILE_CAP_REACHED"
  | Reason_byte_cap_reached -> "BYTE_CAP_REACHED"
  | Reason_file_truncated -> "FILE_TRUNCATED"
  | Reason_timeout -> "TIMEOUT"
  | Reason_store_unavailable -> "STORE_UNAVAILABLE"
  | Reason_partial_checkout_read -> "PARTIAL_CHECKOUT_READ"
  | Reason_sandbox_unsearched -> "SANDBOX_UNSEARCHED"
;;

type file_match_kind =
  | Match_path
  | Match_content
[@@deriving enumerate]

let file_match_kind_name = function
  | Match_path -> "PATH"
  | Match_content -> "CONTENT"
;;

type sandbox_backend =
  | Sandbox_docker
  | Sandbox_micro_vm
  | Sandbox_remote_ssh
  | Sandbox_unknown
[@@deriving enumerate]

let sandbox_backend_name = function
  | Sandbox_docker -> "DOCKER"
  | Sandbox_micro_vm -> "MICRO_VM"
  | Sandbox_remote_ssh -> "REMOTE_SSH"
  | Sandbox_unknown -> "UNKNOWN"
;;

type sandbox_skip_reason =
  | Skip_host_only_mode
  | Skip_stopped_vm_not_booted
  | Skip_endpoint_owned_tree
  | Skip_profile_unreadable
[@@deriving enumerate]

let sandbox_skip_reason_name = function
  | Skip_host_only_mode -> "HOST_ONLY_MODE"
  | Skip_stopped_vm_not_booted -> "STOPPED_VM_NOT_BOOTED"
  | Skip_endpoint_owned_tree -> "ENDPOINT_OWNED_TREE"
  | Skip_profile_unreadable -> "PROFILE_UNREADABLE"
;;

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

let query_error_to_string = function
  | Blank_query -> "query must not be blank"
  | Query_too_long { actual_bytes; max_bytes } ->
    Printf.sprintf "query must be at most %d bytes (got %d)" max_bytes actual_bytes
  | Invalid_query_characters ->
    "query must be valid UTF-8 without control characters"
;;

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

let default_limits =
  { max_query_bytes = 200
  ; default_limit_per_bucket = 10
  ; max_limit_per_bucket = 50
  ; max_files_scanned = 2_000
  ; max_total_bytes_scanned = 16 * 1024 * 1024
  ; max_single_file_bytes = Ide_memo.default_scan_max_bytes
  ; max_dir_entries = 20_000
  ; max_content_hits_per_file = 2
  ; deadline_sec = 5.0
  }
;;

type reader =
  { base_path : string
  ; is_human_member : bool
  ; board_reader : Masc_board_handlers.Board_access.reader
  ; reads_keeper : string -> bool
  ; load_tasks : unit -> (Masc_domain.task list, string) result
  ; load_goals : unit -> (Goal_store.goal list, Goal_store.unavailable) result
  }

(* ------------------------------------------------------------------------- *)
(* Text and validation helpers                                               *)
(* ------------------------------------------------------------------------- *)

let snippet_max_bytes = 240

let validate_query ~limits raw =
  let query = String.trim raw in
  if String.equal query ""
  then Error Blank_query
  else if String.length query > limits.max_query_bytes
  then
    Error
      (Query_too_long
         { actual_bytes = String.length query; max_bytes = limits.max_query_bytes })
  else if
    (not (String_util.is_valid_utf8 query))
    || String.exists
         (fun c -> (not (Char.equal c '\t')) && (Char.code c < 0x20 || Char.code c = 0x7f))
         query
  then Error Invalid_query_characters
  else Ok query
;;

let normalize_scopes = function
  | None -> all_of_scope
  | Some requested -> List.filter (fun s -> List.mem s requested) all_of_scope
;;

let clip_text text =
  let clean = String_util.sanitize_utf8 (String_util.collapse_whitespace text) in
  String_util.utf8_safe ~max_bytes:snippet_max_bytes ~suffix:"..." clean
  |> String_util.to_string
;;

let make_snippet ~query text =
  let lines = String.split_on_char '\n' text in
  let matched =
    List.find_opt
      (fun line ->
        let trimmed = String.trim line in
        (not (String.equal trimmed ""))
        && (String_util.contains_query_term_ci trimmed query
            || String_util.contains_all_query_terms_ci trimmed query))
      lines
  in
  let chosen =
    match matched with
    | Some line -> line
    | None ->
      (match String_util.first_nonblank_line text with
       | Some line -> line
       | None -> text)
  in
  clip_text chosen
;;

let timeout_bucket ~scope ~unsearched_sandbox_count =
  ( { bk_scope = scope
    ; bk_status = Bucket_degraded
    ; bk_hit_count = 0
    ; bk_truncated = true
    ; bk_searched_root_count = 0
    ; bk_unsearched_sandbox_count = unsearched_sandbox_count
    ; bk_hits = []
    }
  , [ { db_scope = scope
      ; db_reason = Reason_timeout
      ; db_message = "search deadline reached before completing this bucket"
      }
    ] )
;;

(* ------------------------------------------------------------------------- *)
(* Board posts & comments (strict Board_access enforcement)                  *)
(* ------------------------------------------------------------------------- *)

let board_unauthorized_bucket ~scope =
  ( { bk_scope = scope
    ; bk_status = Bucket_unauthorized
    ; bk_hit_count = 0
    ; bk_truncated = false
    ; bk_searched_root_count = 0
    ; bk_unsearched_sandbox_count = 0
    ; bk_hits = []
    }
  , [ { db_scope = scope
      ; db_reason = Reason_unauthorized
      ; db_message = "member access requires an active workspace member"
      }
    ] )
;;

let search_board_posts ~reader ~query ~limit ~now ~deadline =
  if not reader.is_human_member
  then board_unauthorized_bucket ~scope:Board_posts
  else if now () >= deadline
  then timeout_bucket ~scope:Board_posts ~unsearched_sandbox_count:0
  else (
    match
      Board_dispatch.search ~reader:reader.board_reader
        ~scope:Board_dispatch.Posts_only ~query ~limit
    with
    | Error err ->
      ( { bk_scope = Board_posts
        ; bk_status = Bucket_degraded
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 0
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [ { db_scope = Board_posts
          ; db_reason = Reason_store_unavailable
          ; db_message = Board_tool_format.board_error_to_string err
          }
        ] )
    | Ok Board_dispatch.Nowhere ->
      ( { bk_scope = Board_posts
        ; bk_status = Bucket_ok
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [] )
    | Ok (Board_dispatch.In_posts { posts; more }) ->
      let hits =
        List.map
          (fun (post : Board.post) ->
            let snippet_src =
              if String_util.is_blank post.body then post.title else post.body
            in
            Hit_board_post
              { bp_post_id = Board.Post_id.to_string post.id
              ; bp_node_id =
                  Graphql_node_ref.encode
                    (Graphql_node_ref.Board (Graphql_node_ref.Post post.id))
              ; bp_title = post.title
              ; bp_snippet = make_snippet ~query snippet_src
              ; bp_author = Board.Agent_id.to_string post.author
              ; bp_hearth = post.hearth
              ; bp_visibility = post.visibility
              ; bp_reply_count = post.reply_count
              ; bp_updated_at = post.updated_at
              })
          posts
      in
      let degraded =
        if more
        then
          [ { db_scope = Board_posts
            ; db_reason = Reason_truncated
            ; db_message =
                Printf.sprintf "more than %d matching board posts exist" limit
            }
          ]
        else []
      in
      ( { bk_scope = Board_posts
        ; bk_status = (if more then Bucket_truncated else Bucket_ok)
        ; bk_hit_count = List.length hits
        ; bk_truncated = more
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = hits
        }
      , degraded )
    | Ok (Board_dispatch.In_comments _) ->
      ( { bk_scope = Board_posts
        ; bk_status = Bucket_ok
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [] ))
;;

let search_board_comments ~reader ~query ~limit ~now ~deadline =
  if not reader.is_human_member
  then board_unauthorized_bucket ~scope:Board_comments
  else if now () >= deadline
  then timeout_bucket ~scope:Board_comments ~unsearched_sandbox_count:0
  else (
    match
      Board_dispatch.search ~reader:reader.board_reader
        ~scope:Board_dispatch.Comments_only ~query ~limit
    with
    | Error err ->
      ( { bk_scope = Board_comments
        ; bk_status = Bucket_degraded
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 0
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [ { db_scope = Board_comments
          ; db_reason = Reason_store_unavailable
          ; db_message = Board_tool_format.board_error_to_string err
          }
        ] )
    | Ok Board_dispatch.Nowhere ->
      ( { bk_scope = Board_comments
        ; bk_status = Bucket_ok
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [] )
    | Ok (Board_dispatch.In_comments { comments; more }) ->
      let hits =
        List.map
          (fun ({ Board_dispatch.post; comment; offset } : Board_dispatch.comment_hit) ->
            Hit_board_comment
              { bc_comment_id = Board.Comment_id.to_string comment.id
              ; bc_node_id =
                  Graphql_node_ref.encode
                    (Graphql_node_ref.Board (Graphql_node_ref.Comment comment.id))
              ; bc_post_id = Board.Post_id.to_string post.id
              ; bc_post_title = post.title
              ; bc_offset = offset
              ; bc_author = Board.Agent_id.to_string comment.author
              ; bc_snippet = make_snippet ~query comment.content
              ; bc_created_at = comment.created_at
              })
          comments
      in
      let degraded =
        if more
        then
          [ { db_scope = Board_comments
            ; db_reason = Reason_truncated
            ; db_message =
                Printf.sprintf "more than %d matching board comments exist" limit
            }
          ]
        else []
      in
      ( { bk_scope = Board_comments
        ; bk_status = (if more then Bucket_truncated else Bucket_ok)
        ; bk_hit_count = List.length hits
        ; bk_truncated = more
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = hits
        }
      , degraded )
    | Ok (Board_dispatch.In_posts _) ->
      ( { bk_scope = Board_comments
        ; bk_status = Bucket_ok
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [] ))
;;

(* ------------------------------------------------------------------------- *)
(* Wiki                                                                      *)
(* ------------------------------------------------------------------------- *)

let search_wiki ~reader ~query ~limit ~now ~deadline =
  if now () >= deadline
  then timeout_bucket ~scope:Wiki ~unsearched_sandbox_count:0
  else (
    match Wiki_pages.load ~base_path:reader.base_path with
    | Error detail ->
      ( { bk_scope = Wiki
        ; bk_status = Bucket_degraded
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 0
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [ { db_scope = Wiki
          ; db_reason = Reason_store_unavailable
          ; db_message = "wiki pages unavailable: " ^ detail
          }
        ] )
    | Ok pages ->
      let unreadable_count =
        List.fold_left
          (fun acc page ->
            match page with
            | Wiki_pages.Loaded_readable _ -> acc
            | Wiki_pages.Loaded_unreadable _ -> acc + 1)
          0 pages
      in
      (match Wiki_search.search_loaded ~limit:(limit + 1) ~query pages with
       | Error Wiki_search.Blank_query ->
         ( { bk_scope = Wiki
           ; bk_status = Bucket_ok
           ; bk_hit_count = 0
           ; bk_truncated = false
           ; bk_searched_root_count = 1
           ; bk_unsearched_sandbox_count = 0
           ; bk_hits = []
           }
         , [] )
       | Ok found ->
         let truncated = List.compare_length_with found.Wiki_search.hits limit > 0 in
         let hits =
           List.take limit found.Wiki_search.hits
           |> List.map (fun (h : Wiki_search.hit) ->
             let page : Wiki_pages.readable_page = h.Wiki_search.page in
             let fm : Wiki_page.frontmatter = page.Wiki_pages.fm in
             let wk_snippet, wk_snippet_line =
               match h.Wiki_search.snippets with
               | (first : Wiki_search.snippet) :: _ ->
                 first.Wiki_search.text, Some first.Wiki_search.line
               | [] -> (fm.Wiki_page.summary :> string), None
             in
             Hit_wiki
               { wk_slug = page.Wiki_pages.slug
               ; wk_node_id =
                   Graphql_node_ref.encode (Graphql_node_ref.Wiki_page page.Wiki_pages.slug)
               ; wk_title = (fm.Wiki_page.title :> string)
               ; wk_summary = (fm.Wiki_page.summary :> string)
               ; wk_snippet
               ; wk_snippet_line
               ; wk_score = h.Wiki_search.score
               ; wk_updated = page.Wiki_pages.updated
               ; wk_tags =
                   List.map
                     (fun (tag : Wiki_page.Tag.t) -> (tag :> string))
                     fm.Wiki_page.tags
               })
         in
         let degraded =
           (if truncated
            then
              [ { db_scope = Wiki
                ; db_reason = Reason_truncated
                ; db_message =
                    Printf.sprintf "more than %d matching wiki pages exist" limit
                }
              ]
            else [])
           @
           if unreadable_count > 0
           then
             [ { db_scope = Wiki
               ; db_reason = Reason_store_unavailable
               ; db_message =
                   Printf.sprintf
                     "%d wiki page(s) could not be read and were excluded from search"
                     unreadable_count
               }
             ]
           else []
         in
         let status =
           if truncated
           then Bucket_truncated
           else if unreadable_count > 0
           then Bucket_degraded
           else Bucket_ok
         in
         ( { bk_scope = Wiki
           ; bk_status = status
           ; bk_hit_count = List.length hits
           ; bk_truncated = truncated
           ; bk_searched_root_count = 1
           ; bk_unsearched_sandbox_count = 0
           ; bk_hits = hits
           }
         , degraded )))
;;

(* ------------------------------------------------------------------------- *)
(* Tasks                                                                     *)
(* ------------------------------------------------------------------------- *)

let task_search_text (task : Masc_domain.task) =
  String.concat "\n"
    [ task.id; task.title; task.description; String.concat " " task.files ]
;;

let search_tasks ~reader ~query ~limit ~now ~deadline =
  if now () >= deadline
  then timeout_bucket ~scope:Tasks ~unsearched_sandbox_count:0
  else (
    match reader.load_tasks () with
    | Error detail ->
      ( { bk_scope = Tasks
        ; bk_status = Bucket_degraded
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 0
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [ { db_scope = Tasks
          ; db_reason = Reason_store_unavailable
          ; db_message = detail
          }
        ] )
    | Ok tasks ->
      let matched =
        tasks
        |> List.filter_map (fun (task : Masc_domain.task) ->
          let text = task_search_text task in
          if String_util.contains_all_query_terms_ci text query
          then
            Some
              ( String_util.contains_query_term_ci text query
              , Masc_domain.task_last_transition_at task
              , task )
          else None)
        |> List.sort (fun (whole_a, at_a, (a : Masc_domain.task))
                          (whole_b, at_b, (b : Masc_domain.task)) ->
          let c = Bool.compare whole_b whole_a in
          if c <> 0
          then c
          else (
            let c = Int.compare a.priority b.priority in
            if c <> 0
            then c
            else (
              let c = String.compare at_b at_a in
              if c <> 0 then c else String.compare a.id b.id)))
      in
      let truncated = List.compare_length_with matched limit > 0 in
      let hits =
        List.take limit matched
        |> List.map (fun (_, updated_at, (task : Masc_domain.task)) ->
          let snippet_src =
            if String_util.is_blank task.description then task.title else task.description
          in
          Hit_task
            { tk_task_id = task.id
            ; tk_node_id = Graphql_node_ref.encode (Graphql_node_ref.Task task.id)
            ; tk_title = task.title
            ; tk_snippet = make_snippet ~query snippet_src
            ; tk_status = Masc_domain.task_status_tag task.task_status
            ; tk_priority = task.priority
            ; tk_assignee = Masc_domain.task_assignee_of_status task.task_status
            ; tk_updated_at = updated_at
            })
      in
      let degraded =
        if truncated
        then
          [ { db_scope = Tasks
            ; db_reason = Reason_truncated
            ; db_message = Printf.sprintf "more than %d matching tasks exist" limit
            }
          ]
        else []
      in
      ( { bk_scope = Tasks
        ; bk_status = (if truncated then Bucket_truncated else Bucket_ok)
        ; bk_hit_count = List.length hits
        ; bk_truncated = truncated
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = hits
        }
      , degraded ))
;;

(* ------------------------------------------------------------------------- *)
(* Goals                                                                     *)
(* ------------------------------------------------------------------------- *)

let goal_measure_text (m : Goal_measure.t) =
  match m with
  | Goal_measure.Count { noun; total } ->
    Printf.sprintf "%s %d" (noun :> string) (total :> int)
  | Goal_measure.Quantity { unit; direction; target } ->
    let dir =
      match direction with
      | Goal_measure.At_least -> ">="
      | Goal_measure.At_most -> "<="
    in
    Printf.sprintf "%s %s %g" (unit :> string) dir (target :> float)
  | Goal_measure.Done_when { condition } -> (condition :> string)
;;

let goal_search_text (goal : Goal_store.goal) =
  String.concat "\n"
    [ goal.id
    ; goal.title
    ; goal.procedure
    ; goal_measure_text goal.measure
    ; Option.value ~default:"" goal.last_review_note
    ]
;;

let search_goals ~reader ~query ~limit ~now ~deadline =
  if now () >= deadline
  then timeout_bucket ~scope:Goals ~unsearched_sandbox_count:0
  else (
    match reader.load_goals () with
    | Error unavail ->
      ( { bk_scope = Goals
        ; bk_status = Bucket_degraded
        ; bk_hit_count = 0
        ; bk_truncated = false
        ; bk_searched_root_count = 0
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = []
        }
      , [ { db_scope = Goals
          ; db_reason = Reason_store_unavailable
          ; db_message = Goal_store.unavailable_to_string unavail
          }
        ] )
    | Ok goals ->
      let matched =
        goals
        |> List.filter_map (fun (goal : Goal_store.goal) ->
          let text = goal_search_text goal in
          if String_util.contains_all_query_terms_ci text query
          then Some (String_util.contains_query_term_ci text query, goal)
          else None)
        |> List.sort (fun (whole_a, (a : Goal_store.goal))
                          (whole_b, (b : Goal_store.goal)) ->
          let c = Bool.compare whole_b whole_a in
          if c <> 0
          then c
          else (
            let c = Int.compare a.priority b.priority in
            if c <> 0
            then c
            else (
              let c = String.compare b.updated_at a.updated_at in
              if c <> 0 then c else String.compare a.id b.id)))
      in
      let truncated = List.compare_length_with matched limit > 0 in
      let hits =
        List.take limit matched
        |> List.map (fun (_, (goal : Goal_store.goal)) ->
          let snippet_src =
            if String_util.is_blank goal.procedure then goal.title else goal.procedure
          in
          Hit_goal
            { gl_goal_id = goal.id
            ; gl_node_id = Graphql_node_ref.encode (Graphql_node_ref.Goal goal.id)
            ; gl_title = goal.title
            ; gl_snippet = make_snippet ~query snippet_src
            ; gl_phase = Goal_phase.kind goal.phase
            ; gl_priority = goal.priority
            ; gl_updated_at = goal.updated_at
            })
      in
      let degraded =
        if truncated
        then
          [ { db_scope = Goals
            ; db_reason = Reason_truncated
            ; db_message = Printf.sprintf "more than %d matching goals exist" limit
            }
          ]
        else []
      in
      ( { bk_scope = Goals
        ; bk_status = (if truncated then Bucket_truncated else Bucket_ok)
        ; bk_hit_count = List.length hits
        ; bk_truncated = truncated
        ; bk_searched_root_count = 1
        ; bk_unsearched_sandbox_count = 0
        ; bk_hits = hits
        }
      , degraded ))
;;

(* ------------------------------------------------------------------------- *)
(* Host checkouts & unsearched sandbox inventory (zero VM booting!)          *)
(* ------------------------------------------------------------------------- *)

type host_checkout =
  { hc_repo_id : string
  ; hc_repo_name : string
  ; hc_root_path : string
  }

type host_fs_inventory =
  { inv_checkouts : host_checkout list
  ; inv_catalog_error : string option
  ; inv_partial_checkout_notes : string list
  ; inv_unsearched_sandboxes : unsearched_sandbox list
  ; inv_sandbox_discovery_error : string option
  }

let exact_path_kind_safe ~follow path =
  try Ok (Fs_compat.exact_path_kind ~follow path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (code, op, _) ->
    Error (Printf.sprintf "%s: %s" op (Unix.error_message code))
;;

let is_git_checkout_dir path =
  let dot_git = Filename.concat path ".git" in
  match exact_path_kind_safe ~follow:false dot_git with
  | Ok (Fs_compat.Exact_kind Unix.S_REG) -> true
  | Ok (Fs_compat.Exact_kind Unix.S_DIR) ->
    (match exact_path_kind_safe ~follow:false (Filename.concat dot_git "HEAD") with
     | Ok (Fs_compat.Exact_kind Unix.S_REG) -> true
     | Ok
         ( Fs_compat.Exact_kind
             Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
         | Fs_compat.Exact_missing
         | Fs_compat.Exact_unknown )
     | Error _ ->
       false)
  | Ok
      ( Fs_compat.Exact_kind
          Unix.(S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
      | Fs_compat.Exact_missing
      | Fs_compat.Exact_unknown )
  | Error _ ->
    false
;;

let discover_host_checkouts ~base_path =
  match Repo_store.load_all ~base_path with
  | Error detail -> [], Some ("repositories catalog unavailable: " ^ detail), []
  | Ok (catalog : Repo_store.catalog) ->
    let notes = ref [] in
    let add_note msg = notes := msg :: !notes in
    List.iter
      (fun (row : Repo_store.unreadable_row) ->
        add_note (Printf.sprintf "repository %s unreadable: %s" row.row_id row.reason))
      catalog.unreadable;
    let seen = ref StringSet.empty in
    let checkouts = ref [] in
    let add_checkout repo_id repo_name root_path =
      let canonical = Fs_compat.realpath_lenient root_path in
      if not (StringSet.mem canonical !seen)
      then (
        seen := StringSet.add canonical !seen;
        checkouts := { hc_repo_id = repo_id; hc_repo_name = repo_name; hc_root_path = canonical } :: !checkouts)
    in
    List.iter
      (fun (repo : Repo_manager_types.repository) ->
        match Repo_store.validate_local_path ~base_path repo.local_path with
        | Error reason ->
          add_note (Printf.sprintf "repository %s skipped: %s" repo.id reason)
        | Ok () ->
          let local_path = Repo_store.local_path ~base_path repo in
          (match exact_path_kind_safe ~follow:true local_path with
           | Ok (Fs_compat.Exact_kind Unix.S_DIR) ->
             add_checkout repo.id repo.name local_path
           | Ok
               ( Fs_compat.Exact_missing
               | Fs_compat.Exact_unknown
               | Fs_compat.Exact_kind
                   Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK) ) ->
             add_note
               (Printf.sprintf "repository %s checkout directory is unavailable" repo.id)
           | Error detail ->
             add_note
               (Printf.sprintf "repository %s checkout unreadable: %s" repo.id detail)))
      catalog.repositories;
    if
      catalog.Repo_store.repositories = []
      && catalog.Repo_store.unreadable = []
      && is_git_checkout_dir base_path
    then (
      let name = Filename.basename base_path in
      let id = if String.equal name "" || String.equal name "/" then "workspace" else name in
      add_checkout id id base_path);
    let sorted =
      List.sort (fun a b -> String.compare a.hc_repo_id b.hc_repo_id) !checkouts
    in
    sorted, None, List.rev !notes
;;

(* Passive local declaration inspection ONLY. Never spawns subprocesses, never
   boots a microVM, never queries Docker, never opens SSH. Filtered by
   [reads_keeper] so another person's private Person Keeper is never revealed. *)
let discover_unsearched_sandboxes ~base_path ~reads_keeper =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match exact_path_kind_safe ~follow:false keepers_dir with
  | Error detail -> [], Some ("keeper profiles unavailable: " ^ detail)
  | Ok Fs_compat.Exact_missing -> [], None
  | Ok (Fs_compat.Exact_kind Unix.S_DIR) ->
    (match Keeper_types_profile.read_available_keeper_profile_snapshot ~base_path with
     | Error detail -> [], Some ("keeper profiles unavailable: " ^ detail)
     | Ok snapshot ->
       let names =
         (Keeper_types_profile.snapshot_configured_keeper_names snapshot :> string list)
         |> List.filter reads_keeper
         |> List.sort_uniq String.compare
       in
       let sandboxes =
         List.map
           (fun keeper ->
             match Keeper_types_profile.snapshot_profile_defaults snapshot keeper with
             | Error _ ->
               { us_keeper = keeper
               ; us_backend = Sandbox_unknown
               ; us_reason = Skip_profile_unreadable
               ; us_message = "Keeper sandbox profile unreadable; sandbox not searched"
               }
             | Ok defaults ->
               (match defaults.sandbox_profile with
                | Some Keeper_types_profile_sandbox.Micro_vm ->
                  { us_keeper = keeper
                  ; us_backend = Sandbox_micro_vm
                  ; us_reason = Skip_stopped_vm_not_booted
                  ; us_message =
                      "MicroVM sandbox not searched in host-only mode; stopped VMs are never booted"
                  }
                | Some Keeper_types_profile_sandbox.Remote_ssh ->
                  { us_keeper = keeper
                  ; us_backend = Sandbox_remote_ssh
                  ; us_reason = Skip_endpoint_owned_tree
                  ; us_message = "Remote SSH sandbox not searched in host-only mode"
                  }
                | Some Keeper_types_profile_sandbox.Docker ->
                  { us_keeper = keeper
                  ; us_backend = Sandbox_docker
                  ; us_reason = Skip_host_only_mode
                  ; us_message =
                      "Docker sandbox playground not searched in host-only mode"
                  }
                | None ->
                  { us_keeper = keeper
                  ; us_backend = Sandbox_unknown
                  ; us_reason = Skip_profile_unreadable
                  ; us_message = "Keeper declares no sandbox profile; sandbox not searched"
                  }))
           names
       in
       sandboxes, None)
  | Ok
      ( Fs_compat.Exact_kind
          Unix.(S_REG | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
      | Fs_compat.Exact_unknown ) ->
    [], Some "keeper profiles path is not a directory"
;;

let discover_host_fs_inventory ~reader =
  let inv_checkouts, inv_catalog_error, inv_partial_checkout_notes =
    discover_host_checkouts ~base_path:reader.base_path
  in
  let inv_unsearched_sandboxes, inv_sandbox_discovery_error =
    discover_unsearched_sandboxes ~base_path:reader.base_path
      ~reads_keeper:reader.reads_keeper
  in
  { inv_checkouts
  ; inv_catalog_error
  ; inv_partial_checkout_notes
  ; inv_unsearched_sandboxes
  ; inv_sandbox_discovery_error
  }
;;

(* ------------------------------------------------------------------------- *)
(* Bounded host-checkout file & Ide_memo scanning                            *)
(* ------------------------------------------------------------------------- *)

(* Raw row caps passed to [Repo_git.grep_at_bounded] per checkout.
   - For [FILES], [git_grep_scan_matches] leaves headroom above
     [max_limit_per_bucket] (50) so filtering confidential paths, multi-token
     AND clauses, and per-file caps does not starve genuine hits.
   - For [MEMOS], [git_memo_grep_max_matches] bounds candidate-file discovery
     for ["masc("] lines before [Ide_memo.scan_content] parses each candidate. *)
let git_grep_scan_matches = 1_000
let git_memo_grep_max_matches = 2_000

(* The word rule of [String_util.contains_all_query_terms_ci], so the row cap
   does not fill with lines that rule drops: "rc" is in every "src". *)
let query_grep_terms query =
  let seen = Hashtbl.create 8 in
  let tokens =
    List.filter
      (fun tok ->
        let key = String.lowercase_ascii tok in
        if Hashtbl.mem seen key
        then false
        else (
          Hashtbl.add seen key ();
          true))
      (String_util.query_tokens query)
  in
  match tokens with
  | [] -> [ Repo_git.Literal query ]
  | _ :: _ ->
    List.map
      (fun token ->
        if String_util.query_token_is_whole_word token
        then Repo_git.Literal_word token
        else Repo_git.Literal token)
      tokens
;;

let root_prefix_of root =
  if String.equal root "/"
  then "/"
  else if String.ends_with ~suffix:"/" root
  then root
  else root ^ "/"
;;

(* Vet a checkout-relative path before surfacing it or opening its contents.
   Rejects empty/absolute/backslash/NUL/traversal paths, confidential path
   components (both lexical and post-realpath), symlinks, deleted tracked
   paths, non-regular entries, and directory symlink escapes outside [root]. *)
let vet_checkout_relative_path ~root ~root_prefix rel_path =
  if
    String.equal rel_path ""
    || Char.equal rel_path.[0] '/'
    || String.contains rel_path '\x00'
    || String.contains rel_path '\\'
  then None
  else (
    let segments = String.split_on_char '/' rel_path in
    let bad_segment seg =
      String.equal seg ""
      || String.equal seg "."
      || String.equal seg ".."
      || Workspace_confidential_path.component_is_confidential seg
    in
    if List.exists bad_segment segments
    then None
    else (
      let abs_path = Filename.concat root rel_path in
      match exact_path_kind_safe ~follow:false abs_path with
      | Ok (Fs_compat.Exact_kind Unix.S_REG) ->
        (match Fs_compat.realpath abs_path with
         | resolved ->
           if not (String.starts_with ~prefix:root_prefix resolved)
           then None
           else (
             let pfx_len = String.length root_prefix in
             let resolved_rel =
               String.sub resolved pfx_len (String.length resolved - pfx_len)
             in
             if Workspace_confidential_path.path_has_confidential_component resolved_rel
             then None
             else Some resolved)
         | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
         | exception (Unix.Unix_error _ | Sys_error _ | Invalid_argument _) -> None)
      | Ok
          ( Fs_compat.Exact_kind
              Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK)
          | Fs_compat.Exact_missing
          | Fs_compat.Exact_unknown )
      | Error _ ->
        None))
;;

let fair_share ~remaining ~remaining_checkouts =
  if remaining <= 0
  then 0
  else if remaining_checkouts <= 1
  then remaining
  else max 1 (remaining / remaining_checkouts)
;;

type checkout_budget =
  { cb_deadline : float
  ; cb_file_limit : int
  ; cb_byte_limit : int
  ; cb_dir_entry_limit : int
  }

let read_fd_bounded ~max_bytes fd =
  let cap = max 0 max_bytes in
  let target = cap + 1 in
  let buf = Buffer.create (min 4096 (max 1 target)) in
  let chunk = Bytes.create (min 8192 (max 1 target)) in
  let rec loop remaining =
    if remaining <= 0
    then ()
    else (
      let to_read = min (Bytes.length chunk) remaining in
      match Unix.read fd chunk 0 to_read with
      | 0 -> ()
      | n ->
        Buffer.add_subbytes buf chunk 0 n;
        loop (remaining - n)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop remaining)
  in
  loop target;
  let raw = Buffer.contents buf in
  if String.length raw > cap
  then String.sub raw 0 cap, Char.equal raw.[cap] '\n', true
  else raw, false, false
;;

let read_regular_file_bounded ~max_bytes path =
  match Fs_compat.with_regular_file_opt path (read_fd_bounded ~max_bytes) with
  | Ok (Some triple) -> Ok (Some triple)
  | Ok None -> Ok None
  | Error err -> Error (Fs_compat.regular_file_read_error_to_string err)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception Unix.Unix_error (code, op, _) ->
    Error (Printf.sprintf "%s: %s" op (Unix.error_message code))
  | exception Sys_error detail -> Error detail
;;

let is_binary_content content = String.contains content '\x00'

let drop_incomplete_trailing_line ~truncated ~next_is_newline content =
  if (not truncated) || next_is_newline
  then content
  else (
    match String.rindex_opt content '\n' with
    | Some idx -> String.sub content 0 (idx + 1)
    | None -> "")
;;

let scan_content_lines ~query ~max_hits ~on_hit content =
  let len = String.length content in
  let rec loop pos line_no emitted =
    if pos >= len || emitted >= max_hits
    then ()
    else (
      let line_end, next_pos =
        match String.index_from_opt content pos '\n' with
        | Some nl -> nl, nl + 1
        | None -> len, len
      in
      let raw_line =
        String_util.strip_trailing_cr (String.sub content pos (line_end - pos))
      in
      if String_util.contains_all_query_terms_ci raw_line query
      then (
        on_hit line_no (clip_text raw_line);
        loop next_pos (line_no + 1) (emitted + 1))
      else loop next_pos (line_no + 1) emitted)
  in
  loop 0 1 0
;;

exception Stop_host_scan
exception Stop_checkout_scan

type host_scan_mode =
  | Scan_files
  | Scan_memos

let search_host_checkouts ~mode ~inventory ~limits ~query ~limit ~now ~deadline =
  let scope =
    match mode with
    | Scan_files -> Files
    | Scan_memos -> Memos
  in
  let unsearched_count = List.length inventory.inv_unsearched_sandboxes in
  let sandbox_degraded =
    if unsearched_count > 0
    then
      [ { db_scope = scope
        ; db_reason = Reason_sandbox_unsearched
        ; db_message =
            Printf.sprintf
              "%d sandbox(es) were not searched (host checkouts only; stopped VMs are never booted)"
              unsearched_count
        }
      ]
    else []
  in
  let partial_base_degraded =
    List.map
      (fun msg ->
        { db_scope = scope
        ; db_reason = Reason_partial_checkout_read
        ; db_message = msg
        })
      (inventory.inv_partial_checkout_notes
       @ Option.to_list inventory.inv_sandbox_discovery_error)
  in
  match inventory.inv_catalog_error with
  | Some detail ->
    ( { bk_scope = scope
      ; bk_status = Bucket_degraded
      ; bk_hit_count = 0
      ; bk_truncated = false
      ; bk_searched_root_count = 0
      ; bk_unsearched_sandbox_count = unsearched_count
      ; bk_hits = []
      }
    , { db_scope = scope
      ; db_reason = Reason_store_unavailable
      ; db_message = detail
      }
      :: (partial_base_degraded @ sandbox_degraded) )
  | None ->
    (match inventory.inv_checkouts with
     | [] ->
       let status =
         if unsearched_count > 0
         then Bucket_unsearched
         else if partial_base_degraded <> []
         then Bucket_degraded
         else Bucket_ok
       in
       ( { bk_scope = scope
         ; bk_status = status
         ; bk_hit_count = 0
         ; bk_truncated = false
         ; bk_searched_root_count = 0
         ; bk_unsearched_sandbox_count = unsearched_count
         ; bk_hits = []
         }
       , partial_base_degraded @ sandbox_degraded )
     | checkouts ->
       let hits_rev = ref [] in
       let hit_count = ref 0 in
       let hit_limit_truncated = ref false in
       let files_scanned = ref 0 in
       let bytes_scanned = ref 0 in
       let dir_entries_scanned = ref 0 in
       let file_cap_reached = ref false in
       let byte_cap_reached = ref false in
       let single_file_truncated_count = ref 0 in
       let timed_out = ref false in
       let read_error_count = ref 0 in
       let searched_roots = ref 0 in
       let check_checkout_deadline cb_deadline =
         let t = now () in
         if t >= deadline
         then (
           timed_out := true;
           raise Stop_host_scan)
         else if t >= cb_deadline
         then (
           timed_out := true;
           raise Stop_checkout_scan)
       in
       let remaining_checkout_timeout cb_deadline =
         let t = now () in
         if t >= deadline
         then (
           timed_out := true;
           raise Stop_host_scan)
         else if t >= cb_deadline
         then (
           timed_out := true;
           raise Stop_checkout_scan)
         else Float.max 0.05 (cb_deadline -. t)
       in
       let emit_hit hit =
         if !hit_count >= limit
         then (
           hit_limit_truncated := true;
           raise Stop_host_scan)
         else (
           hits_rev := hit :: !hits_rev;
           incr hit_count)
       in
       let scan_regular_file ~emit_path_hits (checkout : host_checkout)
           (budget : checkout_budget) ~rel_path ~abs_path
         =
         Eio_guard.fair_yield ();
         check_checkout_deadline budget.cb_deadline;
         if !files_scanned >= budget.cb_file_limit
         then (
           file_cap_reached := true;
           raise Stop_checkout_scan);
         if !bytes_scanned >= budget.cb_byte_limit
         then (
           byte_cap_reached := true;
           raise Stop_checkout_scan);
         incr files_scanned;
         if emit_path_hits
         then (
           let path_matched =
             match mode with
             | Scan_files -> String_util.contains_all_query_terms_ci rel_path query
             | Scan_memos -> false
           in
           if path_matched
           then
             emit_hit
               (Hit_file
                  { fl_repository_id = checkout.hc_repo_id
                  ; fl_repository_name = checkout.hc_repo_name
                  ; fl_path = rel_path
                  ; fl_line = None
                  ; fl_snippet = clip_text rel_path
                  ; fl_match_kind = Match_path
                  }));
         let remaining_bytes = budget.cb_byte_limit - !bytes_scanned in
         if remaining_bytes <= 0
         then (
           byte_cap_reached := true;
           raise Stop_checkout_scan);
         let read_cap = min limits.max_single_file_bytes remaining_bytes in
         let counted_file_truncated = ref false in
         let mark_file_truncated () =
           if not !counted_file_truncated
           then (
             counted_file_truncated := true;
             incr single_file_truncated_count)
         in
         match read_regular_file_bounded ~max_bytes:read_cap abs_path with
         | Ok None -> ()
         | Error _ -> incr read_error_count
         | Ok (Some (content, next_is_newline, file_truncated)) ->
           bytes_scanned := !bytes_scanned + String.length content;
           let binary = is_binary_content content in
           if file_truncated
           then (
             if !bytes_scanned >= budget.cb_byte_limit
             then byte_cap_reached := true
             else if not binary
             then mark_file_truncated ());
           if not binary
           then (
             let scannable =
               drop_incomplete_trailing_line ~truncated:file_truncated ~next_is_newline
                 content
             in
             match mode with
             | Scan_files ->
               scan_content_lines ~query ~max_hits:limits.max_content_hits_per_file
                 ~on_hit:(fun line_no snippet ->
                   emit_hit
                     (Hit_file
                        { fl_repository_id = checkout.hc_repo_id
                        ; fl_repository_name = checkout.hc_repo_name
                        ; fl_path = rel_path
                        ; fl_line = Some line_no
                        ; fl_snippet = snippet
                        ; fl_match_kind = Match_content
                        }))
                 scannable
             | Scan_memos ->
               if Ide_memo.contains ~sub:"masc(" scannable
               then (
                 let scan =
                   Ide_memo.scan_content ~max_bytes:limits.max_single_file_bytes scannable
                 in
                 if scan.Ide_memo.truncated then mark_file_truncated ();
                 List.iter
                   (fun ({ Ide_memo.line; memo } : Ide_memo.located) ->
                     let haystack =
                       String.concat " "
                         [ memo.Ide_memo.author
                         ; Ide_memo.word_of_kind memo.Ide_memo.kind
                         ; memo.Ide_memo.text
                         ; rel_path
                         ]
                     in
                     if String_util.contains_all_query_terms_ci haystack query
                     then
                       emit_hit
                         (Hit_memo
                            { mm_repository_id = checkout.hc_repo_id
                            ; mm_repository_name = checkout.hc_repo_name
                            ; mm_path = rel_path
                            ; mm_line = line
                            ; mm_author = memo.Ide_memo.author
                            ; mm_kind = memo.Ide_memo.kind
                            ; mm_text = memo.Ide_memo.text
                            }))
                   scan.Ide_memo.entries))
       in
       let scan_git_path_list ~emit_path_hits checkout budget ~vet paths =
         List.iter
           (fun rel_path ->
             match vet rel_path with
             | None -> ()
             | Some resolved_path ->
               scan_regular_file ~emit_path_hits checkout budget ~rel_path
                 ~abs_path:resolved_path)
           paths
       in
       let scan_checkout_git_files (checkout : host_checkout) (budget : checkout_budget) =
         let root = checkout.hc_root_path in
         let root_prefix = root_prefix_of root in
         let vetted = Hashtbl.create 64 in
         let vet rel_path =
           match Hashtbl.find_opt vetted rel_path with
           | Some answer -> answer
           | None ->
             let answer = vet_checkout_relative_path ~root ~root_prefix rel_path in
             Hashtbl.add vetted rel_path answer;
             answer
         in
         let counted_root = ref false in
         let mark_root_searched () =
           if not !counted_root
           then (
             counted_root := true;
             incr searched_roots)
         in
         let ls_timeout = remaining_checkout_timeout budget.cb_deadline in
         let git_paths, ls_failed =
           match Repo_git.file_paths_at_bounded ~timeout_sec:ls_timeout ~local_path:root () with
           | Ok paths ->
             mark_root_searched ();
             List.iteri
               (fun idx rel_path ->
                 if idx land 255 = 0
                 then (
                   Eio_guard.fair_yield ();
                   check_checkout_deadline budget.cb_deadline);
                 if String_util.contains_all_query_terms_ci rel_path query
                 then (
                   match vet rel_path with
                   | Some _ ->
                     emit_hit
                       (Hit_file
                          { fl_repository_id = checkout.hc_repo_id
                          ; fl_repository_name = checkout.hc_repo_name
                          ; fl_path = rel_path
                          ; fl_line = None
                          ; fl_snippet = clip_text rel_path
                          ; fl_match_kind = Match_path
                          })
                   | None -> ()))
               paths;
             Some paths, false
           | Error (Repo_git.Read_timed_out _) ->
             timed_out := true;
             raise Stop_checkout_scan
           | Error (Repo_git.Read_too_large _) ->
             file_cap_reached := true;
             None, false
           | Error (Repo_git.Read_failed _) ->
             incr read_error_count;
             None, true
         in
         if not ls_failed
         then (
           let grep_timeout = remaining_checkout_timeout budget.cb_deadline in
           let terms = query_grep_terms query in
           match
             Repo_git.grep_all_at_bounded ~timeout_sec:grep_timeout ~local_path:root
               ~pathspec:"" ~terms ~ignore_case:true
               ~max_matches:git_grep_scan_matches ()
           with
           | Ok found ->
             mark_root_searched ();
             let emitted_per_path = Hashtbl.create 32 in
             let raw_per_vetted_path = Hashtbl.create 32 in
             List.iteri
               (fun idx (gm : Repo_git.grep_match) ->
                 if idx land 31 = 0
                 then (
                   Eio_guard.fair_yield ();
                   check_checkout_deadline budget.cb_deadline);
                 match vet gm.gm_path with
                 | None -> ()
                 | Some _ ->
                   let seen_raw =
                     1
                     + Option.value ~default:0
                         (Hashtbl.find_opt raw_per_vetted_path gm.gm_path)
                   in
                   Hashtbl.replace raw_per_vetted_path gm.gm_path seen_raw;
                   let emitted =
                     Option.value ~default:0 (Hashtbl.find_opt emitted_per_path gm.gm_path)
                   in
                   if emitted < limits.max_content_hits_per_file
                   then (
                     let raw_line = String_util.strip_trailing_cr gm.gm_text in
                     if String_util.contains_all_query_terms_ci raw_line query
                     then (
                       Hashtbl.replace emitted_per_path gm.gm_path (emitted + 1);
                       emit_hit
                         (Hit_file
                            { fl_repository_id = checkout.hc_repo_id
                            ; fl_repository_name = checkout.hc_repo_name
                            ; fl_path = gm.gm_path
                            ; fl_line = Some gm.gm_line
                            ; fl_snippet = clip_text raw_line
                            ; fl_match_kind = Match_content
                            }))))
               found.gr_matches;
             if found.gr_truncated
             then (
               Hashtbl.iter
                 (fun path raw_count ->
                   let emitted =
                     Option.value ~default:0 (Hashtbl.find_opt emitted_per_path path)
                   in
                   if
                     raw_count >= Repo_git.grep_max_matches_per_file
                     && emitted < limits.max_content_hits_per_file
                   then incr single_file_truncated_count)
                 raw_per_vetted_path;
               if List.length found.gr_matches >= git_grep_scan_matches
               then file_cap_reached := true)
           | Error (Repo_git.Read_timed_out _) ->
             timed_out := true;
             raise Stop_checkout_scan
           | Error (Repo_git.Read_too_large _) ->
             (match git_paths with
              | Some paths ->
                scan_git_path_list ~emit_path_hits:false checkout budget ~vet paths
              | None -> file_cap_reached := true)
           | Error (Repo_git.Read_failed _) -> incr read_error_count)
       in
       let scan_checkout_git_memos (checkout : host_checkout) (budget : checkout_budget) =
         let root = checkout.hc_root_path in
         let root_prefix = root_prefix_of root in
         let vetted = Hashtbl.create 64 in
         let vet rel_path =
           match Hashtbl.find_opt vetted rel_path with
           | Some answer -> answer
           | None ->
             let answer = vet_checkout_relative_path ~root ~root_prefix rel_path in
             Hashtbl.add vetted rel_path answer;
             answer
         in
         let counted_root = ref false in
         let mark_root_searched () =
           if not !counted_root
           then (
             counted_root := true;
             incr searched_roots)
         in
         let grep_timeout = remaining_checkout_timeout budget.cb_deadline in
         match
           Repo_git.grep_at_bounded ~timeout_sec:grep_timeout ~local_path:root
             ~pathspec:"" ~pattern:"masc(" ~ignore_case:false
             ~max_matches:git_memo_grep_max_matches ()
         with
         | Ok found ->
           mark_root_searched ();
           let seen_paths = Hashtbl.create 32 in
           let candidate_paths =
             List.filter_map
               (fun (gm : Repo_git.grep_match) ->
                 if Hashtbl.mem seen_paths gm.gm_path
                 then None
                 else (
                   Hashtbl.add seen_paths gm.gm_path ();
                   Some gm.gm_path))
               found.gr_matches
           in
           scan_git_path_list ~emit_path_hits:false checkout budget ~vet candidate_paths;
           if found.gr_truncated && List.length found.gr_matches >= git_memo_grep_max_matches
           then file_cap_reached := true
         | Error (Repo_git.Read_timed_out _) ->
           timed_out := true;
           raise Stop_checkout_scan
         | Error (Repo_git.Read_too_large _) ->
           let ls_timeout = remaining_checkout_timeout budget.cb_deadline in
           (match Repo_git.file_paths_at_bounded ~timeout_sec:ls_timeout ~local_path:root () with
            | Ok paths ->
              mark_root_searched ();
              scan_git_path_list ~emit_path_hits:false checkout budget ~vet paths
            | Error (Repo_git.Read_timed_out _) ->
              timed_out := true;
              raise Stop_checkout_scan
            | Error (Repo_git.Read_too_large _) -> file_cap_reached := true
            | Error (Repo_git.Read_failed _) -> incr read_error_count)
         | Error (Repo_git.Read_failed _) -> incr read_error_count
       in
       let walk_checkout_nongit (checkout : host_checkout) (budget : checkout_budget) =
         check_checkout_deadline budget.cb_deadline;
         let queue = Queue.create () in
         Queue.add [] queue;
         let counted_root = ref false in
         while not (Queue.is_empty queue) do
           let segments = Queue.pop queue in
           Eio_guard.fair_yield ();
           check_checkout_deadline budget.cb_deadline;
           let abs_dir =
             match segments with
             | [] -> checkout.hc_root_path
             | _ -> Filename.concat checkout.hc_root_path (String.concat "/" segments)
           in
           let entries =
             match Fs_compat.read_dir abs_dir with
             | names ->
               if not !counted_root
               then (
                 counted_root := true;
                 incr searched_roots);
               names
             | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
             | exception (Sys_error _ | Unix.Unix_error _) ->
               incr read_error_count;
               []
           in
           List.iter
             (fun name ->
               if !dir_entries_scanned >= budget.cb_dir_entry_limit
               then (
                 file_cap_reached := true;
                 raise Stop_checkout_scan);
               incr dir_entries_scanned;
               if not (Workspace_confidential_path.component_is_confidential name)
               then (
                 let child_abs = Filename.concat abs_dir name in
                 let child_segments = segments @ [ name ] in
                 match exact_path_kind_safe ~follow:false child_abs with
                 | Ok (Fs_compat.Exact_kind Unix.S_DIR) ->
                   if not (Workspace_confidential_path.is_noise_dir name)
                   then Queue.add child_segments queue
                 | Ok (Fs_compat.Exact_kind Unix.S_REG) ->
                   let rel_path = String.concat "/" child_segments in
                   scan_regular_file ~emit_path_hits:true checkout budget ~rel_path
                     ~abs_path:child_abs
                 | Ok
                     ( Fs_compat.Exact_kind
                         Unix.(S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK)
                     | Fs_compat.Exact_missing
                     | Fs_compat.Exact_unknown ) ->
                   ()
                 | Error _ -> incr read_error_count))
             entries
         done
       in
       let rec scan_checkouts remaining_count = function
         | [] -> ()
         | checkout :: rest ->
           let current_time = now () in
           if current_time >= deadline
           then (
             timed_out := true;
             raise Stop_host_scan);
           let rem_time = deadline -. current_time in
           let cb_deadline =
             if remaining_count <= 1
             then deadline
             else current_time +. (rem_time /. float_of_int remaining_count)
           in
           let cb_file_limit =
             !files_scanned
             + fair_share
                 ~remaining:(max 0 (limits.max_files_scanned - !files_scanned))
                 ~remaining_checkouts:remaining_count
           in
           let cb_byte_limit =
             !bytes_scanned
             + fair_share
                 ~remaining:(max 0 (limits.max_total_bytes_scanned - !bytes_scanned))
                 ~remaining_checkouts:remaining_count
           in
           let cb_dir_entry_limit =
             !dir_entries_scanned
             + fair_share
                 ~remaining:(max 0 (limits.max_dir_entries - !dir_entries_scanned))
                 ~remaining_checkouts:remaining_count
           in
           let budget =
             { cb_deadline; cb_file_limit; cb_byte_limit; cb_dir_entry_limit }
           in
           (try
              if is_git_checkout_dir checkout.hc_root_path
              then (
                match mode with
                | Scan_files -> scan_checkout_git_files checkout budget
                | Scan_memos -> scan_checkout_git_memos checkout budget)
              else walk_checkout_nongit checkout budget
            with
            | Stop_checkout_scan -> ());
           scan_checkouts (remaining_count - 1) rest
       in
       (try scan_checkouts (List.length checkouts) checkouts with
        | Stop_host_scan -> ());
       let hits = List.rev !hits_rev in
       let cap_degraded =
         (if !timed_out
          then
            [ { db_scope = scope
              ; db_reason = Reason_timeout
              ; db_message = "search deadline reached during host checkout scan"
              }
            ]
          else [])
         @ (if !file_cap_reached
            then
              [ { db_scope = scope
                ; db_reason = Reason_file_cap_reached
                ; db_message =
                    Printf.sprintf
                      "host checkout scan stopped at file/entry cap (%d files / %d entries)"
                      limits.max_files_scanned limits.max_dir_entries
                }
              ]
            else [])
         @ (if !byte_cap_reached
            then
              [ { db_scope = scope
                ; db_reason = Reason_byte_cap_reached
                ; db_message =
                    Printf.sprintf
                      "host checkout scan stopped at byte cap (%d bytes)"
                      limits.max_total_bytes_scanned
                }
              ]
            else [])
         @ (if !single_file_truncated_count > 0
            then
              [ { db_scope = scope
                ; db_reason = Reason_file_truncated
                ; db_message =
                    Printf.sprintf
                      "%d file(s) exceeded per-file scan limits and were only partially scanned"
                      !single_file_truncated_count
                }
              ]
            else [])
         @ (if !hit_limit_truncated
            then
              [ { db_scope = scope
                ; db_reason = Reason_truncated
                ; db_message =
                    Printf.sprintf "more than %d matching results exist" limit
                }
              ]
            else [])
         @
         if !read_error_count > 0
         then
           [ { db_scope = scope
             ; db_reason = Reason_partial_checkout_read
             ; db_message =
                 Printf.sprintf
                   "%d host file(s) or director(ies) could not be read during scan"
                   !read_error_count
             }
           ]
         else []
       in
       let degraded = cap_degraded @ partial_base_degraded @ sandbox_degraded in
       let truncated =
         !hit_limit_truncated
         || !file_cap_reached
         || !byte_cap_reached
         || !single_file_truncated_count > 0
         || !timed_out
       in
       let status =
         if !timed_out
         then Bucket_degraded
         else if !searched_roots = 0 && unsearched_count > 0
         then Bucket_unsearched
         else if truncated
         then Bucket_truncated
         else if !read_error_count > 0 || partial_base_degraded <> []
         then Bucket_degraded
         else Bucket_ok
       in
       ( { bk_scope = scope
         ; bk_status = status
         ; bk_hit_count = List.length hits
         ; bk_truncated = truncated
         ; bk_searched_root_count = !searched_roots
         ; bk_unsearched_sandbox_count = unsearched_count
         ; bk_hits = hits
         }
       , degraded ))
;;

(* ------------------------------------------------------------------------- *)
(* Entry point                                                               *)
(* ------------------------------------------------------------------------- *)

let search
    ?(limits = default_limits)
    ?(now = Time_compat.now)
    ?limit_per_bucket
    ?scopes
    ~reader
    ~query
    ()
  =
  match validate_query ~limits query with
  | Error err -> Error err
  | Ok query ->
    let limit =
      Option.value ~default:limits.default_limit_per_bucket limit_per_bucket
      |> max 1
      |> min limits.max_limit_per_bucket
    in
    let scopes = normalize_scopes scopes in
    let needs_fs =
      List.exists
        (function
          | Files | Memos -> true
          | Board_posts | Board_comments | Wiki | Tasks | Goals -> false)
        scopes
    in
    let fs_inventory =
      if needs_fs then Some (discover_host_fs_inventory ~reader) else None
    in
    let buckets_and_degraded =
      List.map
        (fun scope ->
          Eio_guard.fair_yield ();
          let deadline = now () +. limits.deadline_sec in
          match scope with
          | Board_posts -> search_board_posts ~reader ~query ~limit ~now ~deadline
          | Board_comments -> search_board_comments ~reader ~query ~limit ~now ~deadline
          | Wiki -> search_wiki ~reader ~query ~limit ~now ~deadline
          | Tasks -> search_tasks ~reader ~query ~limit ~now ~deadline
          | Goals -> search_goals ~reader ~query ~limit ~now ~deadline
          | Files ->
            (match fs_inventory with
             | Some inventory ->
               search_host_checkouts ~mode:Scan_files ~inventory ~limits ~query ~limit
                 ~now ~deadline
             | None ->
               ( { bk_scope = Files
                 ; bk_status = Bucket_unsearched
                 ; bk_hit_count = 0
                 ; bk_truncated = false
                 ; bk_searched_root_count = 0
                 ; bk_unsearched_sandbox_count = 0
                 ; bk_hits = []
                 }
               , [] ))
          | Memos ->
            (match fs_inventory with
             | Some inventory ->
               search_host_checkouts ~mode:Scan_memos ~inventory ~limits ~query ~limit
                 ~now ~deadline
             | None ->
               ( { bk_scope = Memos
                 ; bk_status = Bucket_unsearched
                 ; bk_hit_count = 0
                 ; bk_truncated = false
                 ; bk_searched_root_count = 0
                 ; bk_unsearched_sandbox_count = 0
                 ; bk_hits = []
                 }
               , [] )))
        scopes
    in
    let gs_buckets = List.map fst buckets_and_degraded in
    let gs_degraded_buckets = List.concat_map snd buckets_and_degraded in
    let gs_total_hit_count =
      List.fold_left (fun acc (b : bucket) -> acc + b.bk_hit_count) 0 gs_buckets
    in
    let gs_unsearched_sandboxes =
      match fs_inventory with
      | Some inv -> inv.inv_unsearched_sandboxes
      | None -> []
    in
    Ok
      { gs_query = query
      ; gs_limit_per_bucket = limit
      ; gs_scopes = scopes
      ; gs_total_hit_count
      ; gs_buckets
      ; gs_degraded_buckets
      ; gs_unsearched_sandboxes
      }
;;
