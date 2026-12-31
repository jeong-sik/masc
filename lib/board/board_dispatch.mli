
(** Board_dispatch — single-backend board dispatch + signal hooks.

    Wraps the JSONL-backed {!Board} store with: lazy initialisation,
    a fiber-protected flusher actor, sort-order projections, and two
    out-bound hook channels (board signals + board SSE
    events).

    Internal state and helpers ([backend_state] Atomic carrying the
    flusher-started flag inside the [Active] variant since Tier D D-7,
    [start_flusher_actor], [ensure_flusher_actor],
    [board_signal_hook] / [board_sse_hook] Atomics,
    [emit_board_signal], [backend],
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

(** What an edit, a pin, a close, a reopen or a delete did to one post.
    [Post_changed] carries it. *)
type post_change =
  | Post_edited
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
    {!toggle_reaction}, {!set_reaction}, {!vote}, and {!vote_comment}. *)

val set_board_sse_hook : (board_sse_event -> unit) -> unit
(** Replace the in-process SSE hook invoked from every mutating
    operation. {!update_post}, {!set_pinned}, {!set_closed}, {!reopen} and
    {!delete_post} raise [Post_changed] once the store took the write,
    including an applied deletion whose files are not all rewritten yet. A
    write the store refuses or a deletion whose decision has not established
    model removal raises nothing. An exception from the hook does not change
    the operation's result or stop its Keeper signal; it is logged as an
    error. *)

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

val started : unit -> board_backend option
(** {!backend}, for a read that must not start the Board: [None] while nothing
    has started it. *)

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

val preview_direct_recipients :
  title:string -> body:string -> (Board.Agent_id.t list, Board.board_error) result
(** Resolve every name in the proposed title and body without publishing.
    The result is a preview. A subsequent write resolves the names again. *)

val create_post_with_unresolved :
  ?confirmed_direct_targets:Board.Agent_id.t list ->
  ?submission:Board.Direct_submission.t ->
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
(** A supplied [confirmed_direct_targets] requires a Direct post addressed
    to exactly those recipients. A mismatch is refused before publication.
    The canonical creation receipt includes the resolved audience and names
    that look like addresses but no Keeper declares. A failure retains the
    store's publication evidence, including a committed receipt if subsequent
    notification work fails. The new failure boundaries propagate cancellation,
    caller timeout and fatal exceptions; the installed signal/SSE hooks retain
    their existing exception isolation. *)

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
  ?check_current:(Board.post -> (unit, Board.board_error) Result.t) ->
  ?title:string ->
  ?body:string ->
  ?new_author:string ->
  unit ->
  (Board.post * string list, Board.board_error) Result.t
(** {!update_post} that also returns the undeclared names, as
    {!create_post_with_unresolved} does. A caller editing a particular
    revision may supply [check_current]. It must be pure and nonblocking.
    It runs after ownership is checked, under the persistence lock, before
    reusing a plan or deciding to plan again. *)

val read_post : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_read_error) Result.t
(** A visible post from the in-memory store. A missing post and a Direct
    post the reader cannot read both answer [Read_post_not_found]. *)

val read_post_for_evidence : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_read_error) Result.t
(** Refuse an incomplete or unadmitted posts source before returning a post
    or establishing that it is absent. *)

val get_post : reader:Board_access.reader -> post_id:string -> (Board.post, Board.board_error) Result.t
(** {!read_post} as a [board_error] result, for callers that also write. *)

val get_comment : reader:Board_access.reader -> comment_id:string -> (Board.comment, Board.board_error) Result.t
(** A comment on a post the reader can read. A missing comment, a comment
    whose post is gone and a comment on a post hidden from the reader all
    answer [Comment_not_found]. While the comments or the posts were not all
    read, every id answers [Io_error]. *)

(** Where one post stands in one order: the key that order sorts by. A
    Trending position also says when its posts were ranked, because the rank
    falls with a post's age. *)
type post_position =
  | Hot_position of Board.hot_post_key
  | Trending_position of { as_of : float; key : Board_sort.trending_key }
  | Recent_position of Board.recent_post_key
  | Updated_position of { updated_at : float; post_id : string }
  | Discussed_position of Board_sort.discussed_key

type page_start =
  | First_page of sort_order
  | Next_page of post_position
      (** The posts after this position in its order. The post that stood there
          may be gone or may have moved since. *)

(** A file that the rows of a page are read from. *)
type page_source =
  | Posts
  | Comments
  | Votes
  | Reactions

type posts_page = {
  rows : (Board.post * post_position) list;
  unreadable : page_source list;
      (** The files that could not all be read. With [Posts] here, posts can
          be missing. With [Comments], [Votes] or [Reactions], what the rows
          say of them can be wrong, and so can an order that sorts by it. *)
}

val list_posts_page : reader:Board_access.reader ->
  start:page_start ->
  limit:int ->
  ?visibility_filter:Board.visibility option ->
  ?hearth:string ->
  ?author_filter:string ->
  ?exclude_author_filter:string ->
  ?post_kind_filter:Board.post_kind ->
  ?text_query:string ->
  ?exclude_system:bool ->
  ?exclude_automation:bool ->
  ?exclude_superseded:bool ->
  ?listed_only:bool ->
  unit ->
  posts_page
(** At most [limit] posts of one page, each with its position. The other
    filters are those of {!list_posts}.

    [listed_only] restricts matches to Public and Internal before
    deciding which posts give way to successors and filling the page.
    It never grants a reader access to a post.

    Reading page after page gives every post once in Recent, whose order never
    changes. In the other orders a vote, a comment or a pin moves a post, and
    one that moves between two pages can be on neither or on both.

    [exclude_superseded] leaves a post out when the list also has a post that
    succeeds it, directly or through others. {!predecessors} gives it back
    from there.

    Hot, Recent and Updated start at the position in the store's index.
    Trending and Discussed have no index, so every page of them sorts the
    posts that match. *)

val list_posts : reader:Board_access.reader ->
  ?visibility_filter:Board.visibility option ->
  ?hearth:string ->
  ?author_filter:string ->
  ?exclude_author_filter:string ->
  ?post_kind_filter:Board.post_kind ->
  ?text_query:string ->
  ?sort_by:sort_order ->
  ?exclude_system:bool ->
  ?exclude_automation:bool ->
  ?limit:int ->
  unit ->
  Board.post list
(** The first page of [sort_by] (Hot when omitted), without the positions.

    [text_query] is what somebody types above a list. It keeps the posts whose
    title, body, author id and hearth together hold every word of it, in any
    order and ignoring ASCII case. A word may be the start of a longer one,
    also where {!search} asks for a whole word. It is trimmed first, and a
    blank one filters nothing. A text query reads every post rather than the
    Hot window, and it filters only posts the reader may read, before [limit]
    cuts the list. *)

val predecessors : reader:Board_access.reader -> unit ->
  post_id:string -> Board.post list
(** The posts the reader may read that this one succeeds: those closed in its
    favour, directly or through each other, newest first. A line that runs
    through a post the reader may not read is followed all the same.

    The Board is read when [()] is given, and not again for each [post_id]. *)

val list_recent_posts_matching_author_unchecked :
  author_matches:(Board.Agent_id.t -> bool) ->
  limit:int ->
  unit ->
  Board.post list
(** Full-history author query with predicate-before-limit semantics. Results
    are newest-first by [created_at]. The typed predicate lets the caller keep
    canonical identity ownership without routing through the public
    substring-based author search. It is asked once for each author, not for
    each post. *)

val list_posts_after_cursor_unchecked : float * string option -> Board.post list
(** Internal observer range in [updated_at ASC, post_id ASC] order, exclusive
    of the exact cursor. Includes every visibility. *)

val current_post_cursor : unit -> float * string option
(** Atomic high-water mark for initializing a Board observation cursor: the
    current Board cursor head, read without sorting or materializing the full
    post history. *)

val delete_post :
  authorization:Board.deletion_authorization ->
  post_id:string -> (Board.deletion_outcome, Board.board_error) Result.t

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
    at the storage boundary. *)

val reopen :
  authorize:(Board.post -> (unit, Board.board_error) Result.t) ->
  post_id:string ->
  (unit, Board.board_error) Result.t
(** Clears a post's [closed] state after checking permission on the current
    row under the mutation lock. Idempotent. *)

type comment_hit =
  { post : Board.post
  ; comment : Board.comment
  ; offset : int
    (** The comment's place in the thread of [post], oldest first from 0: the
        [comment_offset] that [masc_board_post_get] reads it with. *)
  }

type search_scope = Posts_then_comments | Posts_only | Comments_only

type search_result =
  | In_posts of { posts : Board.post list; more : bool }
  | In_comments of { comments : comment_hit list; more : bool }
  | Nowhere  (** No match within the requested scope. *)

val search :
  reader:Board_access.reader ->
  scope:search_scope ->
  query:string ->
  limit:int ->
  (search_result, Board.board_error) Result.t
(** The posts whose title, body, author id and hearth together hold every
    whitespace-separated word of [query], in any order and ignoring ASCII case
    ({!String_util.contains_query_term_ci} for each word). [Posts_then_comments]
    searches comment text only if no post answers. [Comments_only] searches
    comments on readable posts even when the posts also match. Hits that hold
    the whole query in one piece come first, and each group is newest first.
    There are at most [limit] hits (1 when [limit] is less), and [more] says
    whether others were left out. Every search requires readable posts.
    Searching comment text additionally requires readable comments so the
    offsets identify the original replies. *)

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

(** {1 Votes} *)

val vote :
  reader:Board_access.reader -> voter:string ->
  post_id:string ->
  direction:Board.vote_direction ->
  (int, Board.board_error) Result.t

val current_votes : reader:Board_access.reader ->
  voter:string ->
  targets:(Board.reaction_target_type * string) list ->
  (Board.vote_direction option, Board.board_error) Result.t list
(** One answer for each target, in the order given, from one reading of the
    Board. *)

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

val set_reaction : reader:Board_access.reader ->
  target_type:Board.reaction_target_type ->
  target_id:string ->
  user_id:string ->
  emoji:string ->
  active:bool ->
  (reaction_write, Board.board_error) Result.t
(** Idempotent desired-state reaction write. Emits Keeper and SSE reaction
    signals only when the stored reaction state changes. *)

val list_reactions_batch : reader:Board_access.reader ->
  targets:(Board.reaction_target_type * string) list ->
  ?user_id:string ->
  unit ->
  (((Board.reaction_target_type * string) * Board.reaction_summary list) list, Board.board_error) Result.t

(** {1 Karma} *)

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

val read_karma :
  reader:Board_access.reader -> unit -> (string * int) list * page_source list
(** Credits visible to this reader and sources that could not be read in
    full, both from the same observation. Only an empty source list means
    the credits are complete. *)

(** {1 Aggregates} *)

val list_hearths : reader:Board_access.reader -> unit -> (string * int) list
(** How many of the posts the reader can read each hearth holds, most posts
    first, then by name. It schedules the periodic sweep and flush, as
    [list_posts] does. *)

val stats : reader:Board_access.reader -> unit -> Yojson.Safe.t
(** Board snapshot ([post_count] / [comment_count] / per-author /
    per-hearth aggregates) projected to JSON. *)

(** {1 Persistence} *)

val flush : unit -> unit
(** Rewrite now the files that hold a row that has to go. A new post, comment
    or vote is in its file already. *)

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

val read_comments_unchecked :
  post_id:string ->
  (Board.comment list, Board.board_read_error) Result.t

val get_post_and_comments_unchecked :
  post_id:string ->
  (Board.post * Board.comment list, Board.board_error) Result.t

val require_readable_reply_target : reader:Board_access.reader -> post_id:string ->
  parent_id:string option -> promotes_attachments:bool -> (Board.visibility, Board.board_error) result
(** Check the reply's parent and return the visibility of that same post
    before the caller can promote attachments.
    An unseen post or comment may already be durable in this workspace. *)

val require_readable_target : reader:Board_access.reader -> target_type:Board.reaction_target_type -> target_id:string -> (unit, Board.board_error) result
