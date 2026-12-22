open Board_core_persist

open Result.Syntax

let vote_direction_to_string = Board_vote_row.direction_to_string

(* Variant witness used to derive the schema enum from the canonical encoder. *)
let all_vote_directions = Board_vote_row.all_vote_directions
let valid_vote_direction_strings =
  List.map vote_direction_to_string all_vote_directions

(* Sound partial parser — case-insensitive, trims whitespace, and
   rejects empty input. Missing direction defaults belong at the tool
   boundary, not in the wire-value parser. *)
let vote_direction_of_string_opt raw =
  Board_vote_row.direction_of_string_opt
    (String.trim (String.lowercase_ascii raw))

let vote_log_path store = Board_paths.store_file_path store Board_paths.Votes

(* Finish a known settlement before logging, preserving the shared carrier
   when the logger itself observes a reserved exception. *)
let finish_vote_write outcome result =
  let result = Board_votes_source.finish_write outcome result in
  try
    (match result with
     | Ok _ -> ()
     | Error error -> record_persist_error ~where:"votes source" (show_board_error error));
    result
  with exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    Board_posts_source.defer_reserved ~result:(Result.map (fun _ -> ()) result)
      exception_ backtrace;
    Printexc.raise_with_backtrace exception_ backtrace

let publish_vote_write store outcome publish =
  let module Source = Board_votes_source in
  let result = match outcome with
    | Source.Written { publication; _ } ->
      let projected =
        try publish () with exception_ ->
          Source.fail_publication store publication exception_ (Printexc.get_raw_backtrace ()) in
      (match projected with
       | Ok value ->
         let* () = Source.acknowledge_publication store publication in
         Ok value
       | Error error ->
         Source.reject_publication store publication error;
         Error error)
    | Source.Not_written _ | Source.Unknown _ ->
      Error (Io_error "Board data is unavailable.") in
  finish_vote_write outcome result

let vote_log_jsonl store =
  let buf = Buffer.create 4096 in
  Hashtbl.iter
    (fun target (direction, ts) ->
      let vote =
        match Board_vote_key.of_string target with
        | Some vote -> vote
        | None -> invalid_arg (Printf.sprintf "invalid in-memory vote key: %S" target)
      in
      let json = Board_vote_row.to_yojson (vote, direction, ts) in
      Buffer.add_string buf (Yojson.Safe.to_string json);
      Buffer.add_char buf '\n')
    store.vote_log;
  Buffer.contents buf

(* The rewrite copied the installed model in this persistence interval.
   Acknowledge only the exact successful file receipt. *)
let save_vote_log_jsonl store content : (unit, board_error) Result.t =
  publish_vote_write store (Board_votes_source.rewrite store content) (fun () -> Ok ())

(* The caller retains persistence through its fresh state publication, so a
   snapshot cannot remove this row between append and memory commit. *)
let append_admitted_vote store ~admission ~vote ~direction ~ts publish =
  let* () = Board_votes_source.require_readable store in
  let* () = require_posts_source_readable store in
  publish_vote_write store (Board_votes_source.append store ~admission (vote, direction, ts)) publish

(* A row supplies only the operations that depend on the content type.
   The vote key supplies the target for both admission and the durable row. *)
type 'a content = {
  key : Agent_id.t -> string -> (Board_vote_key.t, board_error) result;
  table : store -> (string, 'a) Hashtbl.t;
  missing : string -> board_error;
  author : 'a -> Agent_id.t;
  publish : store -> string -> 'a -> Board_vote_transition.t -> ts:float -> int;
  changed : store -> unit;
}

let posts : post content =
  { key = (fun voter id ->
      match Post_id.of_string id with
      | Error _ as e -> e
      | Ok post_id -> Ok (Board_vote_key.post ~post_id ~voter))
  ; table = (fun store -> store.posts)
  ; missing = (fun id -> Post_not_found id)
  ; author = (fun p -> p.author)
  ; publish = (fun store id post transition ~ts ->
      let votes_up, votes_down =
        Board_vote_transition.apply_counts transition
          ~votes_up:post.votes_up ~votes_down:post.votes_down
      in
      (* A concurrent edit may already have advanced the scan cursor. *)
      let updated =
        { post with votes_up; votes_down; updated_at = Float.max post.updated_at ts }
      in
      Hashtbl.replace store.posts id updated;
      reindex_hot_post store ~previous:post ~updated;
      votes_up - votes_down)
  ; changed = invalidate_post_caches
  }

let comments : comment content =
  { key = (fun voter id ->
      match Comment_id.of_string id with
      | Error _ as e -> e
      | Ok comment_id -> Ok (Board_vote_key.comment ~comment_id ~voter))
  ; table = (fun store -> store.comments)
  ; missing = (fun id -> Comment_not_found id)
  ; author = (fun c -> c.author)
  ; publish = (fun store id comment transition ~ts:_ ->
      let votes_up, votes_down =
        Board_vote_transition.apply_counts transition
          ~votes_up:comment.votes_up ~votes_down:comment.votes_down
      in
      Hashtbl.replace store.comments id { comment with votes_up; votes_down };
      votes_up - votes_down)
  ; changed = invalidate_comment_caches
  }

let[@inline] with_vote store content ~voter ~id f =
  match Agent_id.of_string voter with
  | Error _ as error -> error
  | Ok agent ->
    match content.key agent id with
    | Error _ as error -> error
    | Ok vote ->
      with_persist_lock store @@ fun () ->
      match Board_votes_source.require_readable store with
      | Error _ as error -> error
      | Ok () -> f vote (reaction_target_id_to_string (Board_vote_key.target vote))

let previous store vote_key =
  Option.map fst (Hashtbl.find_opt store.vote_log vote_key)

let current_vote store content ~voter ~id =
  with_vote store content ~voter ~id @@ fun vote key ->
  with_lock store @@ fun () ->
  if Hashtbl.mem (content.table store) key then
    Ok (previous store (Board_vote_key.to_string vote))
  else Error (content.missing id)

let current_vote_for_post store ~voter ~post_id =
  current_vote store posts ~voter ~id:post_id

let current_vote_for_comment store ~voter ~comment_id =
  current_vote store comments ~voter ~id:comment_id

type receipt = {
  score : int;
  vote : Board_vote_key.t;
  direction : vote_direction;
  target_author : Agent_id.t;
  parent : post option;
}

let missing target id =
  match target with
  | Reaction_post_target _ -> Post_not_found id
  | Reaction_comment_target _ -> Comment_not_found id

(* Resolve membership only from the pinned store and under its two locks.
   The comment source must authorize the link, even for cached rows. *)
let parent_locked store target ~id =
  let* post_id =
    match target with
    | Reaction_post_target pid -> Ok pid
    | Reaction_comment_target cid ->
      match require_comments_source_readable store with
      | Error error -> Error (board_error_of_read_error (Read_source_unavailable error))
      | Ok () ->
        match Hashtbl.find_opt store.comments (Comment_id.to_string cid) with
        | None -> Error (Comment_not_found id)
        | Some comment -> Ok comment.post_id
  in
  match Hashtbl.find_opt store.posts (Post_id.to_string post_id) with
  | None -> Error (missing target id)
  | Some post -> Ok post

(* Parse without reporting on a potentially hidden target: a bad voter is held
   back until the reader is known to see the target. *)
let vote_lookup ~voter (target_type, id) =
  let* target = reaction_target_of_string target_type id in
  let key =
    let* voter = Agent_id.parse voter in
    let vote = match target with
      | Reaction_post_target post_id -> Board_vote_key.post ~post_id ~voter
      | Reaction_comment_target comment_id -> Board_vote_key.comment ~comment_id ~voter
    in
    Ok (Board_vote_key.to_string vote)
  in
  Ok (target, id, key)

let observe_vote_locked store lookup =
  let* target, id, key = lookup in
  let* post = parent_locked store target ~id in
  let vote =
    let* key = key in
    let* () = Board_votes_source.require_readable store in
    Ok (previous store key)
  in
  Ok (target, id, post, vote)

let admitted_vote ~reader observation =
  let* target, id, post, vote = observation in
  if Board_access.can_read ~reader post then vote else Error (missing target id)

(* A custom audience predicate can yield, raise or re-enter the store. Capture
   the immutable parents and the votes together, then authorize outside both
   locks. *)
let current_for_reader store ~reader ~voter ~target =
  maybe_sweep store;
  let* lookup = Result.map Result.ok (vote_lookup ~voter target) in
  with_persist_lock store (fun () ->
    with_lock store (fun () -> observe_vote_locked store lookup))
  |> admitted_vote ~reader

let current_for_reader_batch store ~reader ~voter ~targets =
  maybe_sweep store;
  match List.map (vote_lookup ~voter) targets with
  | [] -> []
  | lookups ->
    with_persist_lock store (fun () ->
      with_lock store (fun () -> List.map (observe_vote_locked store) lookups))
    |> List.map (admitted_vote ~reader)

let public_after_hooks store receipt =
  match receipt.parent with
  | None | Some { visibility = (Unlisted | Internal | Direct); _ } -> false
  | Some { visibility = Public; id = parent_id; _ } ->
    let target = Board_vote_key.target receipt.vote in
    with_persist_lock store @@ fun () ->
    match require_posts_source_readable store with
    | Error _ -> false
    | Ok () ->
      with_lock store @@ fun () ->
      match parent_locked store target ~id:(reaction_target_id_to_string target) with
      | Ok parent -> parent.id = parent_id && parent.visibility = Public
      | Error _ -> false

type staged_cast = Duplicate_cast of board_error | Cast_at of float

(* Stage and publish under separate state locks within one persistence
   interval. Only the time or a duplicate refusal crosses the append. *)
let cast store content ~reader ~voter ~id ~direction =
  with_vote store content ~voter ~id @@ fun vote key ->
  let target = Board_vote_key.target vote in
  let vote_key = Board_vote_key.to_string vote in
  let voter = Agent_id.to_string (Board_vote_key.voter vote) in
  let duplicate () =
    let label = match target with
      | Reaction_post_target _ -> id
      | Reaction_comment_target _ -> "comment " ^ id
    in
    Already_voted (Printf.sprintf "%s already voted %s on %s" voter
                     (vote_direction_to_string direction) label)
  in
  let inspect () =
    match Hashtbl.find_opt (content.table store) key with
    | None -> Error (content.missing id)
    | Some row when String.equal (Agent_id.to_string (content.author row)) voter ->
      let kind = reaction_target_type_to_string (reaction_target_type_of_target target) in
      Error (Validation_error (Printf.sprintf "%s cannot vote on own %s %s" voter kind id))
    | Some row ->
      let previous = previous store vote_key in
      Ok (row, Board_vote_transition.decide ~previous ~direction)
  in
  let stage () =
    let* admission = Board_target_admission.capture store ~reader ~target in
    match inspect () with
    | Error _ as error -> error
    | Ok (_, Board_vote_transition.Already_cast) -> Ok (admission, Duplicate_cast (duplicate ()))
    | Ok (_, Board_vote_transition.Cast _) ->
      (* The row of the vote it replaces goes. An earlier time than that one's,
         after the clock was set back, would move the post's activity time back
         at the next start. *)
      let replaced = Option.fold ~none:0. ~some:snd (Hashtbl.find_opt store.vote_log vote_key) in
      Ok (admission, Cast_at (Float.max replaced (Time_compat.now ())))
  in
  match with_lock store stage with
  | Error _ as error -> error
  | Ok (admission, Duplicate_cast failure) ->
    Board_votes_source.finish_check
      (Board_votes_source.check_admission store ~admission) (Error failure)
  | Ok (admission, Cast_at ts) ->
    append_admitted_vote store ~admission ~vote ~direction ~ts @@ fun () ->
    with_lock store @@ fun () ->
    match inspect () with
    | Error _ as error -> error
    | Ok (_, Board_vote_transition.Already_cast) -> Error (duplicate ())
    | Ok (row, Board_vote_transition.Cast transition) ->
      let score = content.publish store key row transition ~ts in
      (* The ledger keeps one row for each vote: the one this replaces has to go. *)
      if Hashtbl.mem store.vote_log vote_key then mark_rewrite store Rewrites.Votes;
      Hashtbl.replace store.vote_log vote_key (direction, ts);
      content.changed store;
      let parent = Hashtbl.find_opt store.posts (Post_id.to_string admission.post_id) in
      Ok { score; vote; direction; target_author = content.author row; parent }

let vote store ~reader ~voter ~post_id ~direction =
  cast store posts ~reader ~voter ~id:post_id ~direction

let vote_comment store ~reader ~voter ~comment_id ~direction =
  cast store comments ~reader ~voter ~id:comment_id ~direction
