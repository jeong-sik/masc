
(** Board_dispatch — single-backend board dispatch + signal hooks.

    Wraps the JSONL-backed {!Board} store with: lazy initialisation,
    a fiber-protected flusher actor, sort-order projections, and two
    out-bound hook channels (board signals + board SSE
    events).

    Internal state and helpers ([backend_state] Atomic carrying the
    flusher-started flag inside the [Active] variant since Tier D D-7,
    [start_flusher_actor], [ensure_flusher_actor],
    [board_signal_hook] / [board_sse_hook] Atomics,
    [emit_board_signal], [backend], [sort_posts_in_memory],
    [normalize_author_filter], [agent_matches_author_filter],
    [matching_post_ids_for_comment_author_filter], the
    [all_sort_orders] convenience list)
    are hidden — callers consume the typed
    sort-order helpers, lifecycle entry points, post / comment /
    vote operations, and the JSON projection / hook setters
    only. *)

(** {1 Sort orders} *)

type sort_order = Hot | Trending | Recent | Updated | Discussed

val sort_order_to_string : sort_order -> string

val sort_order_of_string_opt : string -> sort_order option

val valid_sort_order_strings : string list
(** Every {!sort_order} stringified, in the canonical order used by
    the dashboard pickers. *)

(** {1 Hook events} *)

type board_comment_identity =
  { comment_id : Board.Comment_id.t
  ; parent_id : Board.Comment_id.t option
  }
(** Exact identity accepted by the Board store for one new comment. *)

type board_signal_kind =
  | Board_post_created
  | Board_post_updated of { content_updated_at : float }
  | Board_comment_added of board_comment_identity
  | Board_reaction_changed of board_reaction_change
  | Board_vote_cast of board_vote_change
      (** A vote landed on a post or comment. Emitted by {!vote} and
          {!vote_comment} after the store accepted the vote; a duplicate
          same-direction vote ([Already_voted]) emits nothing. *)

and board_reaction_change = {
  target_type : Board.reaction_target_type;
  target_id : string;
  user_id : string;
  emoji : string;
  reacted : bool;
}

and board_vote_target =
  | Vote_on_post of string
  | Vote_on_comment of string

and board_vote_change = {
  target : board_vote_target;
  target_author : string;
      (** Author of the voted-on post or comment, read from the store when the
          vote landed, so a router can address that lane without re-reading. *)
  voter : string;
  direction : Board.vote_direction;
}

type board_signal = {
  kind : board_signal_kind;
  post_id : string;
  author : string;
  title : string;
  content : string;
  hearth : string option;
  updated_at : float option;
}

type addressed_board_signal = {
  signal : board_signal;
  audience : Board.audience;
}
(** Signal payload paired with the audience fixed before the originating Board
    mutation. The hook must consume this authority, not parse mutable text. *)

(** What an edit, a thread change, a pin, a close, a reopen or a delete did to
    one post. [Post_changed] carries it. *)
type post_change =
  | Post_edited
  | Post_thread_set
  | Post_pinned
  | Post_unpinned
  | Post_closed
  | Post_reopened
  | Post_deleted

val post_change_to_string : post_change -> string
(** The [change] field of a [post_changed] board notification. *)

type board_sse_event =
  | Board_changed
  | Post_created of {
      post_id : string;
      author : string;
      title : string;
      content : string;
      post_kind : Board.post_kind;
      hearth : string option;
    }
  | Comment_added of {
      post_id : string;
      comment_id : string;
      author : string;
    }
  | Post_voted of {
      post_id : string;
      voter : string;
      direction : Board.vote_direction;
    }
  | Comment_voted of {
      comment_id : string;
      voter : string;
      direction : Board.vote_direction;
    }
  | Reaction_changed of {
      target_type : Board.reaction_target_type;
      target_id : string;
      user_id : string;
      emoji : string;
      reacted : bool;
    }
  | Post_changed of {
      post_id : string;
      change : post_change;
    }

val set_board_signal_hook : (addressed_board_signal -> unit) -> unit
(** Replace the in-process hook invoked from {!create_post}, {!add_comment},
    {!toggle_reaction}, {!vote}, and {!vote_comment}. *)

val set_board_sse_hook : (board_sse_event -> unit) -> unit
(** Replace the in-process SSE hook invoked from every mutating
    operation. {!update_post}, {!set_thread_id}, {!set_pinned},
    {!set_closed}, {!reopen} and {!delete_post} raise [Post_changed] once the
    store took the write, including an applied deletion whose snapshot
    persistence remains pending. A write the store refuses or a deletion whose
    decision has not established model removal raises nothing. An exception
    from the hook does not change the operation's result or stop its Keeper
    signal; it is logged as an error. *)

val emit_board_sse_event : visibility:Board.visibility option -> board_sse_event -> unit
(** Publish a public event, or a payload-free [Board_changed] invalidation for
    every other visibility. [None] means the parent could not be read and also
    publishes only an invalidation. Private identity and content never enter
    the shared hook, SSE bus or activity graph through this boundary. *)

(** {1 Backend lifecycle} *)

type board_backend = Board.store
(** The active JSONL [Board.store]. *)

val backend : unit -> board_backend
(** Returns the currently-active [Board.store], lazy-initialising it on
    first call. A refused source that is due is read again first
    ({!Board_store_load.reobserve}), so the caller's operation is not refused
    until a restart: one refused for a cause the directory does not hold
    (another writer moved its file or held its lock during a read, #55449; a
    read that failed for a reason that ends by itself, #55546), one that a
    write or a guard refused, and one whose file, lock file or directory is
    no longer what the refusing read found (#55465). A source that waits for
    one of them to change costs one [lstat] of each of the three, run on a
    system thread, so this call can suspend the calling fiber. The caller
    must hold no Board lock. Exposed so the dispatch test suite can reach
    into the underlying [Board.store] directly. *)

type initialization_error =
  | Workspace_mismatch of
      { active_workspace_masc_dir : string
      ; requested_workspace_masc_dir : string
      }
  | Workspace_binding_refused of Board_workspace_binding.rejection

val check_store_workspace :
  base_path:string -> Board.store -> (unit, initialization_error) result
(** Check the explicit physical BasePath and its no-follow state boundary
    against an existing store. Installs no lookup or flusher. Reserved causes
    propagate outside Board locks. *)

val init_jsonl :
  base_path:string ->
  recipient_lookup:Recipient_lookup.t ->
  unit ->
  (unit, initialization_error) result
(** Initialise the JSONL backend and hand it the lookup that decides which
    names written after [@] are recipients (idempotent).  The lookup is
    required: the Board libraries cannot read Keeper settings, so whoever
    starts the backend supplies the answer.

    A read can start the backend before this runs.  That backend has no lookup
    and its writes refuse every address; this call then installs [recipient_lookup]
    into it. A backend that already has a lookup keeps it. The requested root
    is captured as an explicit BasePath (empty input raises [Invalid_argument]).
    When no store is claimed yet, the store opens on that BasePath, not on the
    process environment's. A store claimed earlier for another root is refused
    with [Workspace_mismatch] before any of its files are locked or read, and
    the retained backend is not switched. *)

val reset_for_test : unit -> unit
(** Drop the in-memory backend. Test-only. *)

val flusher_started_for_test : unit -> bool
(** [true] iff the active backend has marked its flusher daemon as started.
    Read-only; test-only. *)

val backend_name : unit -> string
(** ["jsonl"] when initialised, ["uninitialized"] otherwise. *)

(** {1 Posts} *)

val create_post :
  author:string ->
  content:string ->
  ?title:string ->
  ?body:string ->
  post_kind:Board.post_kind ->
  ?meta_json:Yojson.Safe.t ->
  ?visibility:Board.visibility ->
  ?ttl_hours:int ->
  ?hearth:string ->
  ?thread_id:string ->
  ?origin:Board.post_origin ->
  ?attachment_ids:string list ->
  unit ->
  (Board.post, Board.Post_publication_failure.t) Result.t

val create_post_with_unresolved :
  author:string ->
  content:string ->
  ?title:string ->
  ?body:string ->
  post_kind:Board.post_kind ->
  ?meta_json:Yojson.Safe.t ->
  ?visibility:Board.visibility ->
  ?ttl_hours:int ->
  ?hearth:string ->
  ?thread_id:string ->
  ?origin:Board.post_origin ->
  ?attachment_ids:string list ->
  unit ->
  (Board.post_creation, Board.Post_publication_failure.t) Result.t
(** The canonical creation receipt includes the resolved audience and names
    that look like addresses but no Keeper declares. A failure retains the
    store's publication evidence, including a committed receipt if subsequent
    notification work fails. The new failure boundaries propagate cancellation,
    caller timeout and fatal exceptions; the installed signal/SSE hooks retain
    their existing exception isolation. *)

val create_post_once_by_fusion_run_id :
  fusion_run_id:string ->
  author:string ->
  content:string ->
  post_kind:Board.post_kind ->
  ?meta_json:Yojson.Safe.t ->
  visibility:Board.visibility ->
  ttl_hours:int ->
  origin:Board.post_origin ->
  unit ->
  (Board.create_post_once_result, Board.Post_publication_failure.t) Result.t
(** Emit post-created hooks only for the first committed creation. Exact replays
    return the existing typed-origin post without a duplicate Board signal;
    conflicting replays carry [Already_exists] in the publication failure.
    Uncaught notification failures retain the committed first-creation receipt. *)

(** Owner-gated in-place edit of an existing post's title/body.  Returns
    [Unauthorized] when [editor] does not own the post, [Post_not_found] for a
    missing id, and [Validation_error] for empty/oversized content or invalid
    [new_author].  When provided by the current owner, [new_author] transfers
    persisted ownership.

    Direct edits cannot change the recorded audience or transfer authorship.
    Unchanged normalized title and body keep an existing recorded audience.
    If the post has no recorded audience, the edit calculates one even for
    unchanged text; resolving address candidates may fail the edit. When only
    the audience changes, the content timestamp is unchanged and the dispatcher
    does not emit a [Board_post_updated] signal. *)
val update_post :
  post_id:string ->
  editor:string ->
  content:string ->
  ?title:string ->
  ?body:string ->
  ?new_author:string ->
  unit ->
  (Board.post, Board.board_error) Result.t

val update_post_with_unresolved :
  post_id:string ->
  editor:string ->
  content:string ->
  ?title:string ->
  ?body:string ->
  ?new_author:string ->
  unit ->
  (Board.post * string list, Board.board_error) Result.t
(** {!update_post} that also returns the undeclared names, as
    {!create_post_with_unresolved} does. *)

val read_post : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_read_error) Result.t
(** A visible post from the in-memory store. A missing post and a Direct
    post the reader cannot read both answer [Read_post_not_found]. *)

val read_post_for_evidence : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_read_error) Result.t
(** Refuse an incomplete or unadmitted posts source before returning a post
    or establishing that it is absent. *)

val get_post : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_error) Result.t
(** {!read_post} as a [board_error] result, for callers that also write. *)

val list_posts_by_run_origin : reader:Board_access.reader -> unit -> Board.post list
(** Exact run-origin index snapshot, newest publication first. *)

val find_post_by_run_id : reader:Board_access.reader -> run_id:string -> Board.post option
(** Exact O(1) lookup through the Board typed-origin [fusion_run_id] index.
    Returns [None] on a miss; does not scan post text or [meta_json]. *)

val list_posts : reader:Board_access.reader ->
  ?visibility_filter:Board.visibility option ->
  ?hearth:string ->
  ?author_filter:string ->
  ?exclude_author_filter:string ->
  ?post_kind_filter:Board.post_kind ->
  ?text_query:string ->
  ?choose:(Board.post -> bool) ->
  ?sort_by:sort_order ->
  ?exclude_system:bool ->
  ?exclude_automation:bool ->
  ?limit:int ->
  unit ->
  Board.post list
(** [text_query] keeps the posts whose title, body, author id or hearth
    contains it, ignoring ASCII case, the same match as {!search}. It is
    trimmed first, and a blank one filters nothing. A text query reads every
    post rather than the Hot window, and it filters only posts the reader may
    read, before [limit] cuts the list.

    [choose] is asked right after the reader's access check and before every
    other filter, so a post it refuses costs no text match and does not use up
    [limit]. It runs under the Board lock, so it must not call the Board, and
    an exception from it disables that lock for every later Board call. *)

val list_recent_posts_matching_author_unchecked :
  author_matches:(Board.Agent_id.t -> bool) ->
  limit:int ->
  unit ->
  Board.post list
(** Full-history author query with predicate-before-limit semantics. Results
    are newest-first by [created_at]. The typed predicate lets the caller keep
    canonical identity ownership without routing through the public
    substring-based author search. *)

val list_posts_after_cursor_unchecked : float * string option -> Board.post list
(** Internal observer range in [updated_at ASC, post_id ASC] order, exclusive
    of the exact cursor. Like [list_posts_unchecked], includes every visibility. *)

val current_post_cursor : unit -> float * string option
(** Atomic high-water mark for initializing a Board observation cursor: the
    current Board cursor head, read without sorting or materializing the full
    post history. *)

val delete_post :
  authorization:Board.deletion_authorization ->
  post_id:string -> (Board.deletion_outcome, Board.board_error) Result.t

val set_thread_id :
  post_id:string ->
  thread_id:string ->
  (unit, Board.board_error) Result.t

val set_pinned :
  post_id:string ->
  pinned:bool ->
  (unit, Board.board_error) Result.t
(** Sets the [pinned] flag on a post (operator pin). Owner-gated at the
    HTTP boundary; persists across restart. *)

val set_closed :
  ?authorize:(Board.post -> (unit, Board.board_error) Result.t) ->
  post_id:string ->
  closed_by:string ->
  successor:Board.close_successor ->
  summary:string ->
  unit ->
  (unit, Board.board_error) Result.t
(** Records a typed close on a post (task-1758/#39356). A caller may
    supply a pure permission check against the current row. [summary] must
    be non-empty and [successor] must name a decision. Both are enforced
    at the storage boundary shared with the dashboard route. *)

val reopen : post_id:string -> (unit, Board.board_error) Result.t
(** Clears a post's [closed] state. Idempotent. The caller provides operator authority. *)

val reopen_authorized :
  authorize:(Board.post -> (unit, Board.board_error) Result.t) ->
  post_id:string ->
  (unit, Board.board_error) Result.t
(** Reopens after checking permission on the current row under the mutation lock. *)

val search : reader:Board_access.reader ->
  query:string ->
  limit:int ->
  Board.post list

val post_to_yojson_with_karma :
  Board.post -> author_karma:int -> Yojson.Safe.t

(** {1 Comments} *)

val add_comment :
  reader:Board_access.reader ->
  post_id:string ->
  author:string ->
  content:string ->
  ?parent_id:string ->
  ?ttl_hours:int ->
  ?attachment_ids:string list ->
  unit ->
  (Board.comment, Board.board_error) Result.t

val add_comment_with_unresolved :
  reader:Board_access.reader ->
  post_id:string ->
  author:string ->
  content:string ->
  ?parent_id:string ->
  ?ttl_hours:int ->
  ?attachment_ids:string list ->
  unit ->
  (Board.comment * string list, Board.board_error) Result.t
(** {!add_comment} that also returns the undeclared names, as
    {!create_post_with_unresolved} does. *)

val read_comments : reader:Board_access.reader ->
  post_id:string ->
  (Board.comment list, Board.board_read_error) Result.t
(** Comments on a readable post, oldest first. Missing or hidden parents
    answer [Read_post_not_found]. Incomplete comments answer
    [Read_source_unavailable]; only a complete empty source answers [[]]. *)

val get_comments : reader:Board_access.reader ->
  post_id:string ->
  (Board.comment list, Board.board_error) Result.t
(** {!read_comments} as a [board_error] result. *)

val require_persisted_sources_readable : unit -> (unit, Board.board_error) result
(** Evidence requires complete post/comment source loads. Complete thread and
    comment-list queries also refuse partial sources; display observations can
    retain rows with explicit incompleteness. Errors use the public-safe read
    projection; raw source diagnostics remain with their internal owner. *)

val get_post_and_comments : reader:Board_access.reader ->
  post_id:string ->
  (Board.post * Board.comment list, Board.board_error) Result.t

val observe_post_and_comments : reader:Board_access.reader ->
  choose:(Board.post -> bool) ->
  post_id:string ->
  (Board.post * Board.comments_observation, Board.board_read_error) Result.t
(** A post that [reader] can read and [choose] accepts, and its comments,
    observed together under one persistence lock and one state lock, so the
    comments are those of the post that was read. A missing post, one [reader]
    cannot read and one [choose] refuses all answer [Read_post_not_found], and
    the comments of the last two are not collected. A posts source that did not
    load whole answers [Read_source_unavailable] for every well-formed id, and a
    malformed id answers [Read_invalid_id] before the source is asked. A
    comments source that did not load whole does not fail the read: the
    observation keeps the rows that loaded and says so in its [completeness].
    {!get_post_and_comments} turns that into an error before the caller has
    seen the post, which lets the status tell a post that exists from one that
    does not. [choose] runs under both locks and must not call the Board. *)

val comment_intake : Board.post -> Board.comment_intake
(** {!Board.comment_intake} on the live store, for a post the caller already
    read through a path that applied its reader. *)

val list_comments : reader:Board_access.reader -> ?limit:int -> unit -> Board.comment list

type attachment_listing =
  | On_post of Board.post
  | On_comment of Board.post * Board.comment

val find_attachment_listing :
  reader:Board_access.reader ->
  choose:(Board.post -> bool) ->
  attachment_id:string ->
  (attachment_listing option, Board.board_read_error) Result.t
(** The first post that [reader] can read, that [choose] accepts and that lists
    [attachment_id] in its [attachment_ids], or comment on such a post that
    lists it. Only the posts that [reader] can read and [choose] accepts are
    searched, each by its own attachment ids and those of its comments: the
    attachment ids of any other post, and of the comments on it, are not looked
    at. A listing that is found is returned, also from a source that did not
    load whole. [Ok None]
    only when the posts and comments sources are both complete: with nothing
    found and one of them incomplete the answer is
    [Error (Read_source_unavailable _)], since a row that did not load could
    list it. The persistence lock and then the state lock are taken once each,
    and the search stops at the first listing found; nothing is sorted.
    [choose] runs under both locks and must not call the Board. *)

(** {1 Votes} *)

val current_vote_for_post : reader:Board_access.reader ->
  voter:string ->
  post_id:string ->
  (Board.vote_direction option, Board.board_error) Result.t

val vote :
  reader:Board_access.reader -> voter:string ->
  post_id:string ->
  direction:Board.vote_direction ->
  (int, Board.board_error) Result.t

val current_vote_for_comment : reader:Board_access.reader ->
  voter:string ->
  comment_id:string ->
  (Board.vote_direction option, Board.board_error) Result.t

val vote_comment :
  reader:Board_access.reader -> voter:string ->
  comment_id:string ->
  direction:Board.vote_direction ->
  (int, Board.board_error) Result.t

type reaction_write =
  { post_id : Board.Post_id.t
  ; reaction : Board.reaction_toggle_result
  }
(** The parent already resolved by the write's read-access check, alongside
    the committed reaction. This is write evidence, not a later Board read. *)

val toggle_reaction : reader:Board_access.reader ->
  target_type:Board.reaction_target_type ->
  target_id:string ->
  user_id:string ->
  emoji:string ->
  (reaction_write, Board.board_error) Result.t

val list_reactions : reader:Board_access.reader ->
  target_type:Board.reaction_target_type ->
  target_id:string ->
  ?user_id:string ->
  unit ->
  (Board.reaction_summary list, Board.board_error) Result.t

val list_reactions_batch : reader:Board_access.reader ->
  targets:(Board.reaction_target_type * string) list ->
  ?user_id:string ->
  unit ->
  (((Board.reaction_target_type * string) * Board.reaction_summary list) list, Board.board_error) Result.t

(** {1 Karma} *)

val karma_score_for_direction : Board.vote_direction -> int
(** Scoring contract re-export: [Up] → [+1], [Down] → [0].
    See {!Board.karma_score_for_direction}. *)

val get_karma_ledger : reader:Board_access.reader ->
  ?agent:string ->
  ?limit:int ->
  unit ->
  Board.karma_event list
(** Return attributed karma events from the active backend.

    Events are drawn from the in-memory vote log via
    {!Board.build_karma_ledger} and are sorted ascending by [ts]
    (oldest first).

    @param agent  When provided, filters to events where
                  [karma_event.recipient = agent] (case-sensitive).
    @param limit  Caps the result list (applied after filtering).
                  Default: unlimited.

    Summing [delta] over the same reader's unbounded result equals that
    reader's [get_all_karma] totals for every recipient. *)

val get_all_karma : reader:Board_access.reader -> unit -> (string * int) list

val get_agent_karma : reader:Board_access.reader -> agent_name:string -> int

(** {1 Aggregates} *)

val list_hearths
  :  reader:Board_access.reader
  -> ?choose:(Board.post -> bool)
  -> ?exclude_system:bool
  -> ?exclude_automation:bool
  -> unit
  -> (string * int) list
(** Aggregates hearth counts over the same typed post-kind filter axis used by
    [list_posts]. Omitted filters preserve the complete Board aggregate. Most
    posts first, then by name. It schedules the periodic sweep and flush, as
    [list_posts] does. [choose] counts only the posts it accepts, as in
    [list_posts]: it runs under the Board lock and must neither call the Board
    nor raise. *)

type author_profile_totals =
  { post_count : int
  ; post_score : int
  ; comment_count : int
  ; comment_score : int
  }

val author_profile_totals : reader:Board_access.reader -> author:string -> author_profile_totals
(** Aggregate current stored posts and comments for the exact normalized
    author in one snapshot. Only include posts visible to the reader and
    comments whose parent post is visible. *)

val stats : reader:Board_access.reader -> unit -> Yojson.Safe.t
(** Board snapshot ([post_count] / [comment_count] / per-author /
    per-hearth aggregates) projected to JSON. *)

(** {1 Persistence} *)

val flush : unit -> unit
(** Force-flush dirty posts/comments to disk. *)

(** {1 AI curation} *)

val submit_curation_snapshot :
  submitted_by:string ->
  ?summary:string ->
  ordering:string list ->
  highlights:string list ->
  ?tag_suggestions:Board_curation.curation_tag_suggestion list ->
  ?answer_matches:Board_curation.curation_answer_match list ->
  rationale:string ->
  ?provenance:Yojson.Safe.t ->
  unit ->
  Board_curation.curation_snapshot
(** Create a fresh {!Board_curation.curation_snapshot} and make it the
    current latest snapshot.  Returns the snapshot (including its
    generated ID and timestamp) so callers can log or forward it. *)

type curation_read_error = Curation_operator_required

val latest_curation_snapshot : reader:Board_access.reader ->
  unit -> (Board_curation.curation_snapshot option, curation_read_error) result
(** An operator can read the latest snapshot, with [Ok None] indicating that
    this process has no snapshot. Refuse other readers without inspecting it. *)

(** {1 SubBoard operations} *)

val create_sub_board :
  reader:Board_access.reader ->
  slug:string ->
  name:string ->
  description:string ->
  owner:string ->
  ?members:string list ->
  ?access:Board.sub_board_access ->
  unit ->
  (Board.sub_board, Board.board_error) Result.t

val get_sub_board : reader:Board_access.reader ->
  sub_board_id:string ->
  (Board.sub_board, Board.board_error) Result.t

val list_sub_boards : reader:Board_access.reader -> unit ->
  (Board.sub_board list, Board.board_error) result

val get_sub_board_uncounted :
  sub_board_id:string -> (Board.sub_board, Board.board_error) Result.t
(** {!get_sub_board} without a reader and without the count: [post_count] is 0
    and no post is read. {!get_sub_board} counts the posts a reader can read
    over the whole Board, so a caller that counts a chosen subset of the posts
    itself, as the shared routes do, takes this one and counts once. The row
    is as stored, with its owner, members and access: no reader filters a
    sub-board here, and {!get_sub_board} did not filter one either. *)

val list_sub_boards_uncounted : unit -> (Board.sub_board list, Board.board_error) result
(** {!list_sub_boards} without a reader and without the count, in the same
    order: [post_count] is 0 and no post is read. The rows are as stored, with
    their owners, members and access; no reader filters them, and
    {!list_sub_boards} did not either. *)

val delete_sub_board :
  authorization:Board.sub_board_deletion_authorization ->
  sub_board_id:string ->
  (Board.deletion_outcome, Board.board_error) Result.t

val update_sub_board :
  reader:Board_access.reader ->
  sub_board_id:string ->
  ?name:string ->
  ?description:Board.sub_board_description_edit ->
  ?members:string list ->
  ?access:Board.sub_board_access ->
  unit ->
  (Board.sub_board, Board.board_error) Result.t

(** Trusted internal observations. These bypass Direct readership and must
    not be used to answer a caller read. *)

val read_post_unchecked : post_id:string -> (Board.post, Board.board_read_error) Result.t

val read_post_for_evidence_unchecked : post_id:string -> (Board.post, Board.board_read_error) Result.t

val get_comment_parent_for_evidence_unchecked :
  comment_id:string -> (Board.post, Board.board_error) Result.t
(** Internal projection lookup. Resolves the actual comment parent and applies
    the primary posts-source gate before returning it. *)

val list_posts_by_run_origin_unchecked : unit -> Board.post list

val find_post_by_run_id_unchecked : run_id:string -> Board.post option

val list_posts_unchecked :
  ?visibility_filter:Board.visibility option ->
  ?hearth:string ->
  ?author_filter:string ->
  ?exclude_author_filter:string ->
  ?post_kind_filter:Board.post_kind ->
  ?sort_by:sort_order ->
  ?exclude_system:bool ->
  ?exclude_automation:bool ->
  ?limit:int ->
  unit ->
  Board.post list

val read_comments_unchecked :
  post_id:string ->
  (Board.comment list, Board.board_read_error) Result.t

val get_post_and_comments_unchecked :
  post_id:string ->
  (Board.post * Board.comment list, Board.board_error) Result.t

val require_readable_reply_target : reader:Board_access.reader -> post_id:string ->
  parent_id:string option -> promotes_attachments:bool -> (unit, Board.board_error) result
(** Check the reply's parent before the tool handler can promote attachments.
    An unseen post or comment may already be durable in this workspace. *)

val require_readable_target : reader:Board_access.reader -> target_type:Board.reaction_target_type -> target_id:string -> (unit, Board.board_error) result
