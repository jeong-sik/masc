open Board_types
open Board_core_persist
open Result.Syntax

module Source = Board_deletion_source
module String_set = Set_util.StringSet
module String_map = Set_util.StringMap

type cleanup_conditions = {
  created_before : float;
  require_no_comments : bool;
  require_no_votes : bool;
  title_pattern : string option;
  author_pattern : string option;
}

let cleanup_conditions ~created_before ~require_no_comments ~require_no_votes
    ~title_pattern ~author_pattern =
  { created_before; require_no_comments; require_no_votes;
    title_pattern = Option.map String.lowercase_ascii title_pattern;
    author_pattern = Option.map String.lowercase_ascii author_pattern }

let cleanup_candidate ~conditions ~has_comments ~has_votes (post : post) =
  let matches pattern text = match pattern with
    | None -> true
    | Some needle -> String_util.contains_substring (String.lowercase_ascii text) needle in
  Float.compare post.created_at conditions.created_before < 0
  && (not conditions.require_no_comments || not has_comments)
  && (not conditions.require_no_votes || not has_votes)
  && matches conditions.title_pattern post.title
  && matches conditions.author_pattern (Agent_id.to_string post.author)

type deletion_authorization =
  | Operator_deletion
  | Author_deletion of { reader : Board_access.reader; author : Agent_id.t }
  | Cleanup_deletion of { reader : Board_access.reader; conditions : cleanup_conditions }

let pending_detail = "Board deletion recovery is pending. Do not repeat the deletion."

let require_post_sources store =
  let* () = require_posts_source_readable store in
  let* () = require_comments_source_readable store in
  let* () = Board_votes_source.require_readable store in
  Board_reactions_source.require_readable store

let require_sources store = function
  | Delete_post _ -> require_post_sources store
  | Delete_sub_board _ ->
    let* () = require_posts_source_readable store in
    Board_sub_boards_source.require_readable store

(* Every file an operation can take rows from. *)
let files_of = function
  | Delete_post _ -> Rewrites.(of_list [ Posts; Comments; Votes; Reactions ])
  | Delete_sub_board _ -> Rewrites.(of_list [ Posts; Sub_boards ])

let policy_observation store = match store.sub_boards_source with
  | Policy_readable observation -> Ok observation
  | Policy_unobserved | Policy_publishing _ | Policy_refused _ | Policy_unsettled _ ->
    Error (Io_error "Board data is unavailable.")

let filter_policy_snapshot (snapshot : Fs_compat.private_jsonl_snapshot) ~keep =
  let rec rows reversed = function
    | [] -> Ok (String.concat "\n" (List.rev reversed))
    | text :: remaining ->
      if String.equal (String.trim text) "" then rows (text :: reversed) remaining
      else match Yojson.Safe.from_string text with
        | json ->
          (match Board_sub_board_json.sub_board_of_yojson json with
           | None -> Error (Io_error "Board data is unavailable.")
           | Some board -> rows (if keep board.id then text :: reversed else reversed) remaining)
        | exception Yojson.Json_error _ -> Error (Io_error "Board data is unavailable.") in
  rows [] (Board_posts_rows.content_lines snapshot.content)

let policy_jsonl store =
  let* observation = policy_observation store in
  (* Policy changes publish synchronously; the owned deletion is the only
     unpersisted removal. Keep all other physical rows in their original order,
     including shadowed IDs and aliases, so fresh and current indexes agree. *)
  filter_policy_snapshot observation.policy_snapshot ~keep:(fun id ->
    Hashtbl.mem store.sub_boards (Sub_board_id.to_string id))

let rewrite_policy store =
  let* bytes = with_lock store (fun () -> policy_jsonl store) in
  let outcome = Board_sub_boards_source.rewrite store bytes in
  let result = match outcome with
    | Board_sub_boards_source.Written { publication; _ } ->
      Board_sub_boards_source.acknowledge_publication store publication
    | Not_written _ | Unknown _ -> Error (Io_error "Board data is unavailable.") in
  Board_sub_boards_source.finish_write outcome result

let rewrite_file store (file : Rewrites.file) = settle_rewrite store file (fun () -> match file with
  | Posts -> rewrite_posts store
  | Comments -> rewrite_comments store
  | Votes ->
    let* () = Board_votes_source.require_readable store in
    Board_voting.save_vote_log_jsonl store
      (with_lock store (fun () -> Board_voting.vote_log_jsonl store))
  | Reactions ->
    let* () = Board_reactions_source.require_readable store in
    save_reactions_jsonl_result store (with_lock store (fun () -> reactions_jsonl_unlocked store))
  | Sub_boards -> rewrite_policy store)

let authorize ~authorization (post : post) = match authorization with
  | Operator_deletion -> Ok ()
  | Author_deletion { reader; author } ->
    if not (Board_access.can_read ~reader post) then Error (Post_not_found (Post_id.to_string post.id))
    else if String.equal (Agent_id.to_string author) (Agent_id.to_string post.author) then Ok ()
    else Error (Unauthorized "Only the current author can delete this post.")
  | Cleanup_deletion { reader; conditions = _ } ->
    if Board_access.can_read ~reader post then Ok ()
    else Error (Post_not_found (Post_id.to_string post.id))

let policy_in_snapshot (snapshot : Fs_compat.private_jsonl_snapshot) =
  let rec rows by_id by_slug = function
    | [] -> Ok (by_id, by_slug)
    | text :: remaining ->
      if String.equal (String.trim text) "" then rows by_id by_slug remaining
      else match Yojson.Safe.from_string text with
        | json ->
          (match Board_sub_board_json.sub_board_of_yojson json with
           | None -> Error (Io_error "Board data is unavailable.")
           | Some board ->
             let id = Sub_board_id.to_string board.id in
             rows (String_map.add id board by_id) (String_map.add board.slug id by_slug) remaining)
        | exception Yojson.Json_error _ -> Error (Io_error "Board data is unavailable.") in
  rows String_map.empty String_map.empty (Board_posts_rows.content_lines snapshot.content)

let has_post_votes ~post_id (snapshot : Fs_compat.private_jsonl_snapshot) =
  let rec rows found = function
    | [] -> Ok found
    | text :: remaining when String.equal (String.trim text) "" -> rows found remaining
    | text :: remaining ->
      match Yojson.Safe.from_string text with
      | json ->
        (match Board_vote_row.of_yojson json with
         | None -> Error (Io_error "Board data is unavailable.")
         | Some (key, _, _) ->
           let matching = match Board_vote_key.target key with
             | Reaction_post_target pid -> String.equal post_id (Post_id.to_string pid)
             | Reaction_comment_target _ -> false in
           (* Up and Down both retain a vote. Repeated rows of the same typed
              key keep that same target, so existence agrees with last-row load.
              Still decode the entire source, including rows after a match. *)
           rows (found || matching) remaining)
      | exception Yojson.Json_error _ -> Error (Io_error "Board data is unavailable.") in
  rows false (Board_posts_rows.content_lines snapshot.content)

let cleanup_admission store ~authorization ~(post : post) ~children = match authorization with
  | Operator_deletion | Author_deletion _ -> Ok None
  | Cleanup_deletion { reader = _; conditions } ->
    let* votes, has_votes =
      if not conditions.require_no_votes then Ok (None, false)
      else match store.votes_source with
        | Votes_readable observation when String.equal observation.vote_path
            (Board_paths.store_file_path store Board_paths.Votes) ->
          let* has_votes = has_post_votes ~post_id:(Post_id.to_string post.id) observation.vote_snapshot in
          Ok (Some observation, has_votes)
        | Votes_readable _ | Votes_unobserved | Votes_publishing _
        | Votes_refused _ | Votes_unsettled _ -> Error (Io_error "Board data is unavailable.") in
    if cleanup_candidate ~conditions ~has_comments:(children <> []) ~has_votes post then Ok votes
    else Error (Validation_error "Post no longer meets the cleanup conditions.")

let stage store ~authorization pid =
  let post_id = Post_id.to_string pid in
  match Hashtbl.find_opt store.posts post_id with
  | None -> Error (Post_not_found post_id)
  | Some post ->
    let* () = authorize ~authorization post in
    let* observation, posts = match store.posts_source with
      | Posts_readable { observation; rows; _ } -> Ok (observation, rows)
      | Posts_unobserved | Posts_refused _ | Posts_unsettled _ ->
        Error (Io_error "Board data is unavailable.") in
    let* source_parent =
      Option.to_result ~none:(Post_not_found post_id) (Board_row_index.find post_id posts) in
    let* () = authorize ~authorization source_parent in
    let* comments, comment_rows = match store.comments_source with
      | Comments_readable { observation; rows; _ } -> Ok (observation, rows)
      | Comments_unobserved | Comments_publishing _ | Comments_recovered _
      | Comments_refused _ | Comments_unsettled _ -> Error (Io_error "Board data is unavailable.") in
    let deleted_comments =
      Board_row_index.fold (fun _ (comment : comment) children ->
        if String.equal (Post_id.to_string comment.post_id) post_id then comment.id :: children
        else children) comment_rows []
      |> List.rev in
    let* votes = cleanup_admission store ~authorization ~post:source_parent ~children:deleted_comments in
    Ok ({ decision_id = Deletion_id.generate ();
      operation = Delete_post { deleted_post = pid; deleted_comments } }, observation, comments, votes)

let stage_sub_board store ~authorization ~sub_board_id =
  let unavailable () = Error (Io_error "Board model and source must be reloaded before deleting a sub-board.") in
  let* posts, source_posts = match store.posts_source with
    | Posts_readable { observation; rows; _ } -> Ok (observation, rows)
    | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable () in
  let* policy = match store.sub_boards_source with
    | Policy_readable observation -> Ok observation
    | Policy_unobserved | Policy_publishing _ | Policy_refused _ | Policy_unsettled _ -> unavailable () in
  let* boards, slugs = policy_in_snapshot policy.policy_snapshot in
  let* board = match String_map.find_opt sub_board_id boards with
    | Some board -> Ok board
    | None ->
      match Option.bind (String_map.find_opt sub_board_id slugs) (fun id -> String_map.find_opt id boards) with
      | Some board -> Ok board
      | None -> Error (Invalid_id (Printf.sprintf "Sub-board not found: %s" sub_board_id)) in
  let* () = match authorization with
    | Operator_sub_board_deletion -> Ok ()
    | Owner_sub_board_deletion owner ->
      if String.equal (Agent_id.to_string owner) (Agent_id.to_string board.owner) then Ok ()
      else Error (Unauthorized "Only the current owner can delete this sub-board.") in
  (* Only the vote and reply counts and the activity time they carry can be
     ahead of a post's row. A source-only settlement cannot lend a fresh cursor
     to an older model. *)
  let coherent_posts = Board_row_index.cardinal source_posts = Hashtbl.length store.posts
    && Board_row_index.for_all (fun id (canonical : post) ->
      match Hashtbl.find_opt store.posts id with
      | None -> false
      | Some cached ->
        { cached with votes_up = canonical.votes_up; votes_down = canonical.votes_down;
          reply_count = canonical.reply_count; updated_at = canonical.updated_at } = canonical) source_posts in
  let coherent_policy = String_map.cardinal boards = Hashtbl.length store.sub_boards
    && String_map.for_all (fun id (canonical : sub_board) ->
      match Hashtbl.find_opt store.sub_boards id with
      | None -> false
      | Some cached -> { cached with post_count = canonical.post_count } = canonical) boards
    && String_map.cardinal slugs = Hashtbl.length store.sub_boards_by_slug
    && String_map.for_all (fun slug id ->
      match Hashtbl.find_opt store.sub_boards_by_slug slug with
      | None -> false | Some cached -> String.equal cached id) slugs in
  if not (coherent_posts && coherent_policy) then unavailable ()
  else
    let owns_slug = Option.equal String.equal (String_map.find_opt board.slug slugs)
      (Some (Sub_board_id.to_string board.id)) in
    let unlinked_posts = if owns_slug then
      Board_row_index.fold (fun _ (post : post) ids ->
        if Option.equal String.equal post.hearth (Some board.slug) then post.id :: ids else ids)
        source_posts [] |> List.rev
      else [] in
    Ok ({ decision_id = Deletion_id.generate (); operation = Delete_sub_board {
      deleted_sub_board = board.id; deleted_slug = board.slug; unlinked_posts } }, posts, policy)

let apply_post store ~deleted_post ~deleted_comments =
  let post_id = Post_id.to_string deleted_post in
  let comments = List.fold_left (fun ids id -> String_set.add (Comment_id.to_string id) ids)
    String_set.empty deleted_comments in
  (* Validate every fixed ID before changing any table. A reused ID must not
     delete another thread, and newly observed children are outside this plan. *)
  let wrong_parent = List.exists (fun id ->
    match Hashtbl.find_opt store.comments (Comment_id.to_string id) with
    | None -> false
    | Some comment -> not (String.equal (Post_id.to_string comment.post_id) post_id)) deleted_comments in
  if wrong_parent then Error (Io_error "Board deletion comment ownership changed.")
  else (
    (match Hashtbl.find_opt store.posts post_id with
     | None -> ()
     | Some post ->
       unindex_post_origin store post;
       unindex_hot_post store post;
       Hashtbl.remove store.posts post_id;
       decr store.post_count;
       mark_rewrite store Rewrites.Posts);
    if String_set.exists (Hashtbl.mem store.comments) comments then
      mark_rewrite store Rewrites.Comments;
    String_set.iter (Hashtbl.remove store.comments) comments;
    (match Hashtbl.find_opt store.comments_by_post post_id with
     | None -> ()
     | Some ids ->
       let remaining = List.filter (fun id -> not (String_set.mem id comments)) ids in
       match remaining with
       | [] -> Hashtbl.remove store.comments_by_post post_id
       | _ :: _ -> Hashtbl.replace store.comments_by_post post_id remaining);
    ignore (remove_dependents store { posts = String_set.singleton post_id; comments } : int * int);
    invalidate_post_caches store;
    invalidate_comment_caches store;
    Ok ())

let apply_sub_board store ~deleted_sub_board ~deleted_slug ~unlinked_posts =
  let id = Sub_board_id.to_string deleted_sub_board in
  let* () = match Hashtbl.find_opt store.sub_boards id with
    | None -> Ok ()
    | Some board when String.equal board.slug deleted_slug -> Ok ()
    | Some _ -> Error (Io_error "Board deletion sub-board identity changed.") in
  let* policy = policy_observation store in
  let* remaining_bytes = filter_policy_snapshot policy.policy_snapshot ~keep:(fun candidate ->
    not (String.equal (Sub_board_id.to_string candidate) id)) in
  let* _, remaining_slugs = policy_in_snapshot
      { policy.policy_snapshot with content = Fs_compat.Private_jsonl_content.of_read remaining_bytes } in
  if Hashtbl.mem store.sub_boards id then mark_rewrite store Rewrites.Sub_boards;
  Hashtbl.remove store.sub_boards id;
  Hashtbl.clear store.sub_boards_by_slug;
  String_map.iter (fun slug owner -> Hashtbl.replace store.sub_boards_by_slug slug owner) remaining_slugs;
  List.iter (fun pid ->
    let key = Post_id.to_string pid in
    match Hashtbl.find_opt store.posts key with
    | Some post when Option.equal String.equal post.hearth (Some deleted_slug) ->
      Hashtbl.replace store.posts key { post with hearth = None };
      mark_rewrite store Rewrites.Posts
    | Some _ | None -> ()) unlinked_posts;
  invalidate_post_caches store;
  Ok ()

let apply store plan = match plan.operation with
  | Delete_post { deleted_post; deleted_comments } -> apply_post store ~deleted_post ~deleted_comments
  | Delete_sub_board { deleted_sub_board; deleted_slug; unlinked_posts } ->
    apply_sub_board store ~deleted_sub_board ~deleted_slug ~unlinked_posts

let source_effect_uncertain store operation =
  let posts = match store.posts_source with
    | Posts_unsettled _ -> true
    | Posts_unobserved | Posts_readable _ | Posts_refused _ -> false in
  match operation with
  | Delete_sub_board _ ->
    posts || (match store.sub_boards_source with
      | Policy_unsettled _ | Policy_publishing _ -> true
      | Policy_unobserved | Policy_readable _ | Policy_refused _ -> false)
  | Delete_post _ ->
    posts || (match store.comments_source with
      | Comments_unsettled _ | Comments_publishing _ | Comments_recovered _ -> true
      | Comments_unobserved | Comments_readable _ | Comments_refused _ -> false)
    || (match store.votes_source with
      | Votes_unsettled _ | Votes_publishing _ -> true
      | Votes_unobserved | Votes_readable _ | Votes_refused _ -> false)
    || (match store.reactions_source with
      | Reactions_unsettled _ | Reactions_publishing _ -> true
      | Reactions_unobserved | Reactions_readable _ | Reactions_refused _ -> false)

let retire store work =
  let outcome = Source.clear store work.decision_receipt in
  let result = match outcome with
    | Source.Cleared _ -> Ok Durable_deletion
    | Source.Recorded _ | Source.Not_written _ | Source.Unknown _ ->
      Ok (Deletion_persistence_pending pending_detail) in
  Source.finish outcome result

(* What the files still hold says how far the deletion got: every file it took
   rows from is marked until it is rewritten. *)
let settle_progress store work =
  let operation = work.decision_receipt.decision.operation in
  let deletion_progress =
    if Rewrites.disjoint (files_of operation) store.rewrites_due then Sources_written
    else if source_effect_uncertain store operation then Sources_uncertain
    else Model_applied in
  let next = { work with deletion_progress } in
  with_lock store (fun () -> store.deletion_state <- Deletion_pending next);
  next

(* In order, and none after a failure. What is left stays marked for the next
   flush. *)
let persist_applied store work =
  let due = Rewrites.inter (files_of work.decision_receipt.decision.operation) store.rewrites_due in
  match
    List.fold_left (fun written file -> Result.bind written (fun () -> rewrite_file store file))
      (Ok ()) (Rewrites.elements due)
  with
  | exception (Board_posts_source.Reserved_settlement _ as carrier) ->
    (* Record every known write before the reserved cause escapes. The decision
       is not retired in that interrupted settlement. *)
    let backtrace = Printexc.get_raw_backtrace () in
    ignore (settle_progress store work : deletion_work);
    Printexc.raise_with_backtrace carrier backtrace
  | Ok () | Error _ ->
    let work = settle_progress store work in
    match work.deletion_progress with
    | Sources_written -> retire store work
    | Decision_recorded | Model_applied | Sources_uncertain ->
      Ok (Deletion_persistence_pending pending_detail)

let project store work action =
  try with_lock store action with exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    store.deletion_state <- Deletion_projection_failed {
      receipt = work.decision_receipt; exception_; backtrace };
    Printexc.raise_with_backtrace exception_ backtrace

let resume store work =
  let decision = work.decision_receipt.decision in
  match work.deletion_progress with
  | Sources_written -> retire store work
  | Sources_uncertain -> Ok (Deletion_persistence_pending pending_detail)
  | Model_applied ->
    (match require_sources store decision.operation with
     | Error _ -> Ok (Deletion_persistence_pending pending_detail)
     | Ok () -> persist_applied store work)
  | Decision_recorded ->
    match require_sources store decision.operation with
    | Error _ -> Ok (Deletion_decision_pending pending_detail)
    | Ok () ->
      let applied = { work with deletion_progress = Model_applied } in
      match project store work (fun () ->
        let* () = apply store decision in
        store.deletion_state <- Deletion_pending applied;
        Ok ()) with
      | Ok () -> persist_applied store applied
      | Error error ->
        with_lock store (fun () ->
          store.deletion_state <- Deletion_pending { work with
            deletion_last_failure = Some (Deletion_projection_rejected error) });
        Ok (Deletion_decision_pending pending_detail)

let delete_post store ~authorization ~post_id =
  let* pid = Post_id.of_string post_id in
  with_persist_lock store (fun () ->
    let* () = require_post_sources store in
    let* () = Source.require_empty store in
    let* plan, parent, comments, votes = with_lock store (fun () -> stage store ~authorization pid) in
    let recorded = Source.record store ~readset:(Source.Post_readset { parent; comments; votes }) plan in
    match recorded with
    | Source.Not_written _ | Source.Cleared _ ->
      Source.finish recorded (Error (Io_error
        "Board deletion was not recorded. Refresh Board data before requesting deletion again."))
    | Source.Unknown _ -> Source.finish recorded (Ok (Deletion_decision_pending pending_detail))
    | Source.Recorded _ ->
      let* () = Source.finish recorded (Ok ()) in
      match store.deletion_state with
      | Deletion_pending work -> resume store work
      | Deletion_unobserved | Deletion_readable _ | Deletion_unsettled _
      | Deletion_refused _ | Deletion_projection_failed _ -> Ok (Deletion_decision_pending pending_detail))

let delete_sub_board store ~authorization ~sub_board_id =
  with_persist_lock store (fun () ->
    let* () = require_posts_source_readable store in
    let* () = Board_sub_boards_source.require_readable store in
    let* () = Source.require_empty store in
    let* plan, posts, policy = with_lock store (fun () -> stage_sub_board store ~authorization ~sub_board_id) in
    let recorded = Source.record store ~readset:(Source.Sub_board_readset { posts; policy }) plan in
    match recorded with
    | Source.Not_written _ | Source.Cleared _ ->
      Source.finish recorded (Error (Io_error "Sub-board deletion was not recorded. Refresh Board data before requesting deletion again."))
    | Source.Unknown _ -> Source.finish recorded (Ok (Deletion_decision_pending pending_detail))
    | Source.Recorded _ ->
      let* () = Source.finish recorded (Ok ()) in
      match store.deletion_state with
      | Deletion_pending work -> resume store work
      | Deletion_unobserved | Deletion_readable _ | Deletion_unsettled _
      | Deletion_refused _ | Deletion_projection_failed _ -> Ok (Deletion_decision_pending pending_detail))

let recover_on_initialize store =
  with_persist_lock store (fun () ->
    let* plan = Source.load store in
    match plan with
    | None -> Ok ()
    | Some plan ->
      let* () = require_sources store plan.operation in
      let recorded = Source.fence_recovery store in
      let* () = Source.finish recorded (match recorded with
        | Source.Recorded _ -> Ok ()
        | Source.Cleared _ | Source.Not_written _ | Source.Unknown _ -> Error (Io_error pending_detail)) in
      match store.deletion_state with
      | Deletion_pending work ->
        let* outcome = resume store work in
        (match outcome with
         | Durable_deletion -> Ok ()
         | Deletion_decision_pending _ | Deletion_persistence_pending _ -> Error (Io_error pending_detail))
      | Deletion_unobserved | Deletion_readable _ | Deletion_unsettled _
      | Deletion_refused _ | Deletion_projection_failed _ -> Error (Io_error pending_detail))

(* Every file that is due, also after one fails. The first error is the answer. *)
let rewrite_due store =
  if Rewrites.is_empty store.rewrites_due then Ok ()
  else
    let* () = Source.require_empty store in
    List.fold_left (fun result file ->
      match result, rewrite_file store file with
      | Ok (), next -> next
      | (Error _ as first), (Ok () | Error _) -> first)
      (Ok ()) (Rewrites.elements store.rewrites_due)

let flush_dirty store =
  with_persist_lock store (fun () ->
    let result = match store.deletion_state with
      | Deletion_pending work ->
        let* outcome = resume store work in
        (match outcome with
         | Durable_deletion -> rewrite_due store
         | Deletion_decision_pending _ | Deletion_persistence_pending _ -> Error (Io_error pending_detail))
      | Deletion_unsettled _ | Deletion_refused _ | Deletion_projection_failed _
      | Deletion_readable { plan = Some _; _ } -> Error (Io_error pending_detail)
      | Deletion_unobserved | Deletion_readable { plan = None; _ } -> rewrite_due store in
    match result with
    | Ok () -> ()
    | Error error -> record_persist_error ~where:"flush-deletion" (show_board_error error))
