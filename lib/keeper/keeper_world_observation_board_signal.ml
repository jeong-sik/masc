(** See [keeper_world_observation_board_signal.mli] for the contract. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

module Message_scope = Keeper_world_observation_message_scope

type match_result =
  { explicit_mention : bool
  ; matched_targets : string list
  }

type board_observation_kind =
  | Observed_post_created
  | Observed_post_updated of { content_updated_at : float }
  | Observed_comment_added of Board_dispatch.board_comment_identity
  | Observed_reaction_changed of Board_dispatch.board_reaction_change
  | Observed_vote_cast of Board_dispatch.board_vote_change

type board_observation =
  { kind : board_observation_kind
  ; post_id : string
  ; author : string
  ; title : string
  ; content : string
  ; hearth : string option
  ; updated_at : float option
  ; audience : Board.audience
  }

type board_read_operation =
  | Get_post
  | Get_comments
  | Parse_queued_comment_identity
  | Parse_queued_audience
  | Record_attention_candidate

type board_unavailable =
  { operation : board_read_operation
  ; post_id : string
  ; error : Board.board_read_error
  }

type 'a board_read =
  | Available of 'a
  | Unavailable of board_unavailable

type replies_after_own_comment =
  { comment_offset : int
  ; oldest : Board.Comment_id.t
  ; newer : Board.Comment_id.t list
  }

type comment_state =
  [ `Never
  | `No_new_external
  | `New_external of replies_after_own_comment * string * string
  ]

type comment_status = comment_state board_read

let board_read_operation_to_string = function
  | Get_post -> "get_post"
  | Get_comments -> "get_comments"
  | Parse_queued_comment_identity -> "parse_queued_comment_identity"
  | Parse_queued_audience -> "parse_queued_audience"
  | Record_attention_candidate -> "record_attention_candidate"
;;

let unavailable_to_string unavailable =
  Printf.sprintf
    "%s unavailable for post %s: %s"
    (board_read_operation_to_string unavailable.operation)
    unavailable.post_id
    (Board.show_board_read_error unavailable.error)
;;

let board_reaction_target_of_queue = function
  | Keeper_event_queue.Reaction_post -> Board.Reaction_post
  | Keeper_event_queue.Reaction_comment -> Board.Reaction_comment
;;

let board_reaction_change_of_queue
      (reaction : Keeper_event_queue.board_reaction_change)
  : Board_dispatch.board_reaction_change
  =
  { target_type = board_reaction_target_of_queue reaction.target_type
  ; target_id = reaction.target_id
  ; user_id = reaction.user_id
  ; emoji = reaction.emoji
  ; reacted = reaction.reacted
  }
;;

let queue_reaction_target_of_board = function
  | Board.Reaction_post -> Keeper_event_queue.Reaction_post
  | Board.Reaction_comment -> Keeper_event_queue.Reaction_comment
;;

let queue_reaction_change_of_board
      (reaction : Board_dispatch.board_reaction_change)
  : Keeper_event_queue.board_reaction_change
  =
  { target_type = queue_reaction_target_of_board reaction.target_type
  ; target_id = reaction.target_id
  ; user_id = reaction.user_id
  ; emoji = reaction.emoji
  ; reacted = reaction.reacted
  }
;;

let board_vote_target_of_queue = function
  | Keeper_event_queue.Vote_on_post post_id -> Board_dispatch.Vote_on_post post_id
  | Keeper_event_queue.Vote_on_comment comment_id ->
    Board_dispatch.Vote_on_comment comment_id
;;

let board_vote_direction_of_queue = function
  | Keeper_event_queue.Vote_up -> Board.Up
  | Keeper_event_queue.Vote_down -> Board.Down
;;

let board_vote_change_of_queue (vote : Keeper_event_queue.board_vote_change)
  : Board_dispatch.board_vote_change
  =
  { target = board_vote_target_of_queue vote.target
  ; target_author = vote.target_author
  ; voter = vote.voter
  ; direction = board_vote_direction_of_queue vote.direction
  }
;;

let queue_vote_target_of_board = function
  | Board_dispatch.Vote_on_post post_id -> Keeper_event_queue.Vote_on_post post_id
  | Board_dispatch.Vote_on_comment comment_id ->
    Keeper_event_queue.Vote_on_comment comment_id
;;

let queue_vote_direction_of_board = function
  | Board.Up -> Keeper_event_queue.Vote_up
  | Board.Down -> Keeper_event_queue.Vote_down
;;

let queue_vote_change_of_board (vote : Board_dispatch.board_vote_change)
  : Keeper_event_queue.board_vote_change
  =
  { target = queue_vote_target_of_board vote.target
  ; target_author = vote.target_author
  ; voter = vote.voter
  ; direction = queue_vote_direction_of_board vote.direction
  }
;;

let queue_audience_of_board : Board.audience -> Keeper_event_queue.board_audience
  = function
  | Board.Targets targets ->
    Keeper_event_queue.Audience_targets
      (List.map Board.Agent_id.to_string targets)
  | Board.Broadcast -> Keeper_event_queue.Audience_broadcast
  | Board.Thread_participants -> Keeper_event_queue.Audience_thread_participants
  | Board.Discoverable -> Keeper_event_queue.Audience_discoverable
;;

let board_audience_of_queue
      ~(post_id : string)
      (audience : Keeper_event_queue.board_audience)
  : (Board.audience, board_unavailable) result
  =
  match audience with
  | Keeper_event_queue.Audience_broadcast -> Ok Board.Broadcast
  | Keeper_event_queue.Audience_thread_participants -> Ok Board.Thread_participants
  | Keeper_event_queue.Audience_discoverable -> Ok Board.Discoverable
  | Keeper_event_queue.Audience_targets targets ->
    let rec parse acc = function
      | [] ->
        (match List.rev acc with
         | [] ->
           Error
             { operation = Parse_queued_audience
             ; post_id
             ; error = Board.Read_invalid_id "queued audience targets must not be empty"
             }
         | _ :: _ as parsed -> Ok (Board.Targets parsed))
      | target :: rest ->
        (match Board.Agent_id.parse target with
         | Ok id -> parse (id :: acc) rest
         | Error error ->
           Error
             { operation = Parse_queued_audience
             ; post_id
             ; error = Board.Read_invalid_id (Board.show_board_error error)
             })
    in
    parse [] targets
;;

let board_stimulus_of_signal_with_audience
      ~(signal : Board_dispatch.board_signal)
      ~(audience : Board.audience)
  =
  { Keeper_event_queue.kind =
      (match signal.kind with
       | Board_dispatch.Board_post_created -> Keeper_event_queue.Post_created
       | Board_dispatch.Board_post_updated { content_updated_at } ->
         Keeper_event_queue.Post_updated { content_updated_at }
       | Board_dispatch.Board_comment_added comment ->
         Keeper_event_queue.Comment_added
           { comment_id = Board.Comment_id.to_string comment.comment_id
           ; parent_id = Option.map Board.Comment_id.to_string comment.parent_id
           }
       | Board_dispatch.Board_reaction_changed reaction ->
         Keeper_event_queue.Reaction_changed
           (queue_reaction_change_of_board reaction)
       | Board_dispatch.Board_vote_cast vote ->
         Keeper_event_queue.Vote_cast (queue_vote_change_of_board vote))
  ; author = signal.author
  ; title = signal.title
  ; content = signal.content
  ; hearth = signal.hearth
  ; updated_at = signal.updated_at
  ; audience = queue_audience_of_board audience
  }
;;

let board_stimulus_of_board_signal
      (addressed : Board_dispatch.addressed_board_signal)
  =
  board_stimulus_of_signal_with_audience
    ~signal:addressed.signal
    ~audience:addressed.audience
;;

(* The queue keeps the comment identity as its wire string (the queue is a
   leaf and cannot depend on Board). This is the boundary where it becomes
   the typed identity the Board store issued, parsed once; an identity that
   does not parse is a Board read that failed, reported like the others. *)
let board_observation_of_board_stimulus
      ~(post_id : string)
      (bs : Keeper_event_queue.board_stimulus)
  : (board_observation, board_unavailable) result
  =
  let open Result.Syntax in
  let parse_comment_id raw =
    Board.Comment_id.of_string_for_read raw
    |> Result.map_error (fun error ->
      { operation = Parse_queued_comment_identity; post_id; error })
  in
  let* kind =
    match bs.kind with
    | Keeper_event_queue.Post_created -> Ok Observed_post_created
    | Keeper_event_queue.Post_updated { content_updated_at } ->
      Ok (Observed_post_updated { content_updated_at })
    | Keeper_event_queue.Comment_added { comment_id; parent_id } ->
      let* comment_id = parse_comment_id comment_id in
      let* parent_id =
        match parent_id with
        | None -> Ok None
        | Some raw -> Result.map Option.some (parse_comment_id raw)
      in
      Ok (Observed_comment_added { Board_dispatch.comment_id; parent_id })
    | Keeper_event_queue.Reaction_changed reaction ->
      Ok (Observed_reaction_changed (board_reaction_change_of_queue reaction))
    | Keeper_event_queue.Vote_cast vote ->
      Ok (Observed_vote_cast (board_vote_change_of_queue vote))
  in
  let* audience = board_audience_of_queue ~post_id bs.audience in
  Ok
    { kind
    ; post_id
    ; author = bs.author
    ; title = bs.title
    ; content = bs.content
    ; hearth = bs.hearth
    ; updated_at = bs.updated_at
    ; audience
    }
;;

let addressed_signal_of_observation (observation : board_observation)
  : Board_dispatch.addressed_board_signal
  =
  { signal =
      { kind =
          (match observation.kind with
           | Observed_post_created -> Board_dispatch.Board_post_created
           | Observed_post_updated { content_updated_at } ->
             Board_dispatch.Board_post_updated { content_updated_at }
           | Observed_comment_added comment -> Board_dispatch.Board_comment_added comment
           | Observed_reaction_changed reaction -> Board_dispatch.Board_reaction_changed reaction
           | Observed_vote_cast vote -> Board_dispatch.Board_vote_cast vote)
      ; post_id = observation.post_id
      ; author = observation.author
      ; title = observation.title
      ; content = observation.content
      ; hearth = observation.hearth
      ; updated_at = observation.updated_at
      }
  ; audience = observation.audience
  }
;;

let compare_cursor_token (ts_a, post_id_a) (ts_b, post_id_b) =
  let order = Float.compare ts_a ts_b in
  if order <> 0 then order else String.compare post_id_a post_id_b
;;

let cursor_token_of_post = Board.updated_post_key_of_post

let list_posts_after_cursor cursor =
  Board_dispatch.list_posts_after_cursor_unchecked cursor
;;

let text (signal : Board_dispatch.board_signal) =
  String.concat
    "\n"
    (List.filter
       (fun part -> String.trim part <> "")
       [ signal.title
       ; signal.content
       ; (match signal.hearth with
          | Some hearth -> hearth
          | None -> "")
       ])
;;

let address_text (signal : Board_dispatch.board_signal) =
  match signal.kind with
  | Board_dispatch.Board_post_created
  | Board_dispatch.Board_post_updated _ ->
    String.concat
      "\n"
      (List.filter
         (fun part -> not (String.equal (String.trim part) ""))
         [ signal.title; signal.content ])
  | Board_dispatch.Board_comment_added _ -> signal.content
  | Board_dispatch.Board_reaction_changed _ | Board_dispatch.Board_vote_cast _ -> ""
;;

let mention_ids_of_text text =
  Board.direct_targets_of_text text
  |> List.filter_map (fun target ->
    Board.Agent_id.to_string target |> Keeper_identity.Keeper_id.of_string)
  |> List.sort_uniq Keeper_identity.Keeper_id.compare
;;

let mention_ids_of_signal signal = mention_ids_of_text (address_text signal)

let match_targets_of_ids ~(meta : keeper_meta) ~author target_ids =
  let self_ids = Message_scope.self_ids meta in
  if Message_scope.is_self_author ~self_ids author
  then { explicit_mention = false; matched_targets = [] }
  else (
    let matched_targets =
      Keeper_lane_mentions.effective_target_ids
        ~keeper_name:meta.name
        ~mention_targets:meta.mention_targets
      |> List.filter (fun own_id ->
        List.exists (Keeper_identity.Keeper_id.equal own_id) target_ids)
      |> List.map Keeper_identity.Keeper_id.to_string
    in
    if matched_targets <> []
    then { explicit_mention = true; matched_targets }
    else { explicit_mention = false; matched_targets = [] })
;;

let match_authored_text ~(meta : keeper_meta) ~author ~address_text =
  match_targets_of_ids ~meta ~author (mention_ids_of_text address_text)
;;

let match_recorded_targets ~(meta : keeper_meta) ~author recorded_targets =
  let recorded_ids =
    List.filter_map
      (fun target ->
         Keeper_identity.Keeper_id.of_string (Board.Agent_id.to_string target))
      recorded_targets
  in
  match_targets_of_ids ~meta ~author recorded_ids
;;

let match_signal
      ~(meta : keeper_meta)
      ~(signal : Board_dispatch.board_signal)
  : match_result
  =
  match_authored_text ~meta ~author:signal.author ~address_text:(address_text signal)
;;

let match_observation
      ~(post_kind : Board.post_kind)
      ~(audience : Board.audience)
      ~(meta : keeper_meta)
      ~(observation : board_observation)
  =
  match observation.kind, post_kind, audience with
  | (Observed_post_created | Observed_post_updated _), Board.System_post, _ ->
    { explicit_mention = false; matched_targets = [] }
  | ( (Observed_post_created | Observed_post_updated _)
    , (Board.Human_post | Board.Automation_post)
    , Board.Targets targets )
  | ( Observed_comment_added _
    , (Board.System_post | Board.Human_post | Board.Automation_post)
    , Board.Targets targets ) ->
    match_recorded_targets ~meta ~author:observation.author targets
  | ( (Observed_post_created | Observed_post_updated _)
    , (Board.Human_post | Board.Automation_post)
    , (Board.Broadcast | Board.Thread_participants | Board.Discoverable) )
  | ( Observed_comment_added _
    , (Board.System_post | Board.Human_post | Board.Automation_post)
    , (Board.Broadcast | Board.Thread_participants | Board.Discoverable) )
  | ( (Observed_reaction_changed _ | Observed_vote_cast _)
    , (Board.System_post | Board.Human_post | Board.Automation_post)
    , _ ) ->
    { explicit_mention = false; matched_targets = [] }
;;

(** Check whether this keeper has commented on a post, and which comments
    came after the keeper's latest comment.
    Uses actual comment stream as ground truth (no proxy like reply_count
    or updated_at). A prior response is reconsidered only when a new external
    comment arrives.

    "After" is position in the thread as {!Board_dispatch.read_comments}
    returns it, the same order the thread read pages through, so
    [comment_offset] is an offset that read accepts and the replies are
    exactly the comments from there to the end of the thread. *)
let check_self_comment_status ~self_ids ~(post_id : string) : comment_status =
  match Board_dispatch.read_comments_unchecked ~post_id with
  | Error error -> Unavailable { operation = Get_comments; post_id; error }
  | Ok comments ->
    let latest_own_offset =
      List.fold_left
        (fun (offset, latest_own) (c : Board.comment) ->
           let latest_own =
             if Message_scope.is_self_author
                  ~self_ids
                  (Board.Agent_id.to_string c.author)
             then Some offset
             else latest_own
           in
           offset + 1, latest_own)
        (0, None)
        comments
      |> snd
    in
    (match latest_own_offset with
     | None -> Available `Never
     | Some latest_own ->
       (match List.filteri (fun offset _ -> offset > latest_own) comments with
        | [] -> Available `No_new_external
        | oldest :: newer ->
          let newest =
            List.fold_left (fun (_ : Board.comment) (c : Board.comment) -> c) oldest newer
          in
          Available
            (`New_external
               ( { comment_offset = latest_own + 1
                 ; oldest = oldest.id
                 ; newer = List.map (fun (c : Board.comment) -> c.id) newer
                 }
               , Board.Agent_id.to_string newest.author
               , short_preview ~max_len:60 newest.content ))))
;;

(** Why a keeper woke for a board signal. Closed set replacing the prior
    [string option] producer/consumer contract: the matchers in
    {!wake_reason} are the only producers, so a reason no matcher emits — e.g.
    the previously dead ["board_activity"] generic bucket the consumer used to
    match — is now unrepresentable rather than a string the consumer guesses
    at. Semantic relatedness is intentionally not represented here: it requires
    an LLM/Judge attention boundary, not goal-keyword matching in the board
    publish hook. *)
type wake_reason =
  | Explicit_mention
      (** The signal mentions one of the keeper's identity targets. *)
  | Broadcast
      (** The exact [@@all] Keeper Board address selected every non-author
          lane. *)
  | Comment_on_self_post
      (** An external comment arrived on a post the keeper authored. The
          reaction path already woke the author of the post it landed on; the
          comment path checked only whether the keeper had itself commented, so
          an answer to a keeper's own question did not reach it. *)
  | Reply_to_self_comment
      (** An external comment directly replies to a comment the keeper authored. *)
  | Reaction_after_self_activity
      (** An external reaction landed on a post the keeper authored or a thread
          the keeper had commented on. *)
  | Vote_on_self_post
      (** Someone else voted on a post the keeper authored. *)
  | Vote_on_self_comment
      (** Someone else voted on a comment the keeper authored. *)

let wake_reason_label = function
  | Explicit_mention -> "explicit_mention"
  | Broadcast -> "broadcast"
  | Comment_on_self_post -> "comment_on_self_post"
  | Reply_to_self_comment -> "reply_to_self_comment"
  | Reaction_after_self_activity -> "reaction_after_self_activity"
  | Vote_on_self_post -> "vote_on_self_post"
  | Vote_on_self_comment -> "vote_on_self_comment"
;;

(* A registry row or stored metadata of this workspace names a Keeper. The
   shape of a name decides nothing. *)
let sender_kind_of_author
      ~(registered : Keeper_registry.registry_entry list)
      ~persisted
      author
  =
  let author = String.lowercase_ascii (String.trim author) in
  let names name = String.equal (String.lowercase_ascii name) author in
  if List.exists
       (fun (entry : Keeper_registry.registry_entry) ->
          names entry.name || names entry.meta.name)
       registered
     || List.exists names persisted
  then Keeper_stimulus_wake_policy.Keeper_sender
  else Keeper_stimulus_wake_policy.Human_sender
;;

let wake_policy ~sender_kind (reason : wake_reason) =
  let input_kind : Keeper_stimulus_wake_policy.input_kind =
    match reason with
    | Broadcast -> Board_broadcast
    | Explicit_mention | Comment_on_self_post | Reply_to_self_comment ->
      Board_mention_or_reply
    | Reaction_after_self_activity | Vote_on_self_post | Vote_on_self_comment ->
      Board_reaction_or_vote
  in
  Keeper_stimulus_wake_policy.stimulus_wake_policy_of ~input_kind ~sender_kind
;;

(* The urgency is part of a queue row's identity. The live hook and the cursor
   read both build the row here from the same two facts, so the row one of
   them queued is the row the other finds already present. *)
let board_signal_stimulus
      ~sender_kind
      ~arrived_at
      ~(reason : wake_reason)
      (addressed : Board_dispatch.addressed_board_signal)
  =
  let payload : Keeper_event_queue.stimulus_payload =
    Keeper_event_queue.Board_signal
      (board_stimulus_of_board_signal addressed)
  in
  { Keeper_event_queue.post_id = addressed.signal.post_id
  ; urgency =
      Keeper_stimulus_wake_policy.urgency_of_stimulus_wake_policy
        (wake_policy ~sender_kind reason)
  ; arrived_at
  ; payload
  }
;;

let routing_pending_stimulus ~urgency ~arrived_at
      (addressed : Board_dispatch.addressed_board_signal)
  =
  { Keeper_event_queue.post_id = addressed.signal.post_id
  ; urgency
  ; arrived_at
  ; payload = Keeper_event_queue.Board_routing_pending (board_stimulus_of_board_signal addressed)
  }
;;

(* A [Discoverable] audience is judged for attention and never delivered, so
   no [Board_signal] row shares this row's identity and who wrote the post
   decides nothing. The audience is set here: the caller cannot hand in a
   signal some lane is addressed by. *)
let board_discoverable_routing_pending_stimulus ~arrived_at
      (signal : Board_dispatch.board_signal)
  =
  routing_pending_stimulus
    ~urgency:Keeper_event_queue.Normal
    ~arrived_at
    { Board_dispatch.signal; audience = Board.Discoverable }
;;

(* The row of an event whose route could not be read. It has the queue
   identity of the [Board_signal] row the event becomes once the route reads,
   so it carries that row's urgency: the cursor read then finds this row
   already present. The route is unread, but the audience recorded at write
   time and the event kind fix the reason a delivery would have. A comment to
   thread participants is one of two reasons, and {!wake_policy} answers both
   from one row of the wake table. *)
let board_routing_pending_stimulus ~sender_kind ~arrived_at
      (addressed : Board_dispatch.addressed_board_signal)
  =
  let delivered (reason : wake_reason) =
    Keeper_stimulus_wake_policy.urgency_of_stimulus_wake_policy
      (wake_policy ~sender_kind reason)
  in
  let urgency =
    match addressed.audience, addressed.signal.kind with
    | Board.Targets _, _ -> delivered Explicit_mention
    | Board.Broadcast, _ -> delivered Broadcast
    | Board.Thread_participants, Board_dispatch.Board_comment_added _ ->
      delivered Comment_on_self_post
    | Board.Thread_participants, Board_dispatch.Board_reaction_changed _ ->
      delivered Reaction_after_self_activity
    | Board.Thread_participants, Board_dispatch.Board_vote_cast vote ->
      delivered
        (match vote.target with
         | Board_dispatch.Vote_on_post _ -> Vote_on_self_post
         | Board_dispatch.Vote_on_comment _ -> Vote_on_self_comment)
    | ( Board.Thread_participants
      , (Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _) )
    | Board.Discoverable, _ ->
      (* No lane is delivered these: a new or edited post addresses no thread
         participant, and a [Discoverable] audience is judged. *)
      Keeper_event_queue.Normal
  in
  routing_pending_stimulus ~urgency ~arrived_at addressed
;;

let self_authored_post ~self_ids ~(post_id : string) =
  match Board_dispatch.read_post_unchecked ~post_id with
  | Error error -> Unavailable { operation = Get_post; post_id; error }
  | Ok post ->
    Available
      (Message_scope.is_self_author ~self_ids (Board.Agent_id.to_string post.author))
;;

(* TEL-OK: pure wake predicate; board persistence and keeper wake execution own
   telemetry at their action boundaries. *)
let reaction_touches_self_activity ~self_ids ~(signal : Board_dispatch.board_signal) =
  match signal.kind with
  | Board_dispatch.Board_reaction_changed _ ->
    if Message_scope.is_self_author ~self_ids signal.author
    then Available false
    else (
      match self_authored_post ~self_ids ~post_id:signal.post_id with
      | Unavailable _ as unavailable -> unavailable
      | Available true -> Available true
      | Available false ->
        (match check_self_comment_status ~self_ids ~post_id:signal.post_id with
         | Unavailable _ as unavailable -> unavailable
         | Available `Never -> Available false
         | Available (`No_new_external | `New_external _) -> Available true))
  | Board_dispatch.Board_post_created
  | Board_dispatch.Board_post_updated _
  | Board_dispatch.Board_comment_added _
  | Board_dispatch.Board_vote_cast _ -> Available false
;;

(* A vote addresses exactly one lane: whoever wrote the voted-on post or
   comment. The producer read that author from the store when the vote landed
   and carries it in the payload, so no Board read happens here and the
   predicate cannot be [Unavailable]. The voter is [signal.author], and
   [route_for_keeper] has already ignored the signal for the voter's own
   lane, so a self-vote reaches no lane. *)
let vote_targets_self_writing ~self_ids (vote : Board_dispatch.board_vote_change) =
  if Message_scope.is_self_author ~self_ids vote.target_author
  then (
    match vote.target with
    | Board_dispatch.Vote_on_post _ -> Some Vote_on_self_post
    | Board_dispatch.Vote_on_comment _ -> Some Vote_on_self_comment)
  else None
;;

type wake_assessment =
  | Wake of wake_reason
  | Unaddressed_comment of Board.visibility
  | Not_addressed

let wake_reason
      ~(meta : keeper_meta)
      ~(signal : Board_dispatch.board_signal)
  : wake_assessment board_read
  =
  (* This is the [Thread_participants] route. Explicit recipients were fixed
     in the audience at write time and are handled by [Targets]; re-reading
     text here could turn a formerly unresolved name into a new recipient. *)
  let self_ids = Message_scope.self_ids meta in
  match signal.kind with
    | Board_dispatch.Board_reaction_changed _ ->
      (match reaction_touches_self_activity ~self_ids ~signal with
       | Unavailable _ as unavailable -> unavailable
       | Available true -> Available (Wake Reaction_after_self_activity)
       | Available false -> Available Not_addressed)
    | Board_dispatch.Board_vote_cast vote ->
      (match vote_targets_self_writing ~self_ids vote with
       | Some reason -> Available (Wake reason)
       | None -> Available Not_addressed)
    | Board_dispatch.Board_comment_added identity ->
      (match Board_dispatch.read_post_unchecked ~post_id:signal.post_id with
       | Error error -> Unavailable { operation = Get_post; post_id = signal.post_id; error }
       | Ok post ->
         if Message_scope.is_self_author ~self_ids (Board.Agent_id.to_string post.author)
         then Available (Wake Comment_on_self_post)
         else
         match identity.parent_id with
         | None -> Available (Unaddressed_comment post.visibility)
         | Some parent_id ->
           match Board_dispatch.read_comments_unchecked ~post_id:signal.post_id with
           | Error error -> Unavailable { operation = Get_comments; post_id = signal.post_id; error }
           | Ok comments ->
             match List.find_opt
               (fun (comment : Board.comment) ->
                 String.equal (Board.Comment_id.to_string comment.id)
                   (Board.Comment_id.to_string parent_id)) comments with
             | None ->
               Unavailable { operation = Get_comments; post_id = signal.post_id;
                 error = Board.Read_comment_not_found (Board.Comment_id.to_string parent_id) }
             | Some parent ->
               Available
                 (if Message_scope.is_self_author ~self_ids
                       (Board.Agent_id.to_string parent.author)
                  then Wake Reply_to_self_comment
                  else Unaddressed_comment post.visibility))
    | Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _ ->
      Available Not_addressed
;;
