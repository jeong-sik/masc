(** Board tab: filtering, succession chains, the thread view, votes, and Board reads. *)

open Masc_tui_core
open Masc_tui_protocol

val toggle_signal_only : Knowledge_state.t -> Knowledge_state.t
val set_board_sort : Wire_board.board_sort -> Knowledge_state.t -> Knowledge_state.t
val cycle_board_sort : Knowledge_state.t -> Knowledge_state.t
val cycle_board_hearth : Knowledge_state.t -> Knowledge_state.t
val toggle_succession_chain : root_id:string -> Knowledge_state.t -> Knowledge_state.t
val is_succession_chain_expanded : root_id:string -> Knowledge_state.t -> bool

val order_comments_threaded :
  Wire_board.board_comment list -> Knowledge_state.threaded_comment list
(** Thread comments by [parent_id] up to depth 4, chronologically per parent,
    promoting orphans and breaking cycles safely. *)

val reset_thread_view : Knowledge_state.t -> Knowledge_state.t
val follow_highlight : Knowledge_state.t -> Knowledge_state.t
(** End a thread that a change to the list selection left behind. *)

val toggle_thread_view : Knowledge_state.t -> Knowledge_state.t
val restore_thread_comment : post_id:string -> previous:Knowledge_state.t -> Knowledge_state.t -> Knowledge_state.t
(** Keep the same comment and scroll position when a thread refresh returns it,
    and a vote that waits for its second press. *)

val step_thread_comment : post_id:string -> delta:int -> Knowledge_state.t -> Knowledge_state.t
(** Open the comment reader and advance within the loaded [post_id] thread. *)

val selected_thread_comment : post_id:string -> Knowledge_state.t -> Knowledge_state.threaded_comment option
(** The comment displayed in the comment reader for the matching post. *)

val selected_thread_comment_at : post_id:string -> Knowledge_state.t -> (int * Knowledge_state.threaded_comment) option
(** The selected comment and its zero-based position in thread order. *)

val press_vote :
  target:Knowledge_state.vote_target ->
  dir:[ `Up | `Down ] ->
  Knowledge_state.t ->
  [ `Armed of Knowledge_state.t | `Confirmed of Knowledge_state.t ]
(** Two-press armed vote state machine: first press arms [(target, dir)],
    matching second press confirms and clears. *)

val clear_armed_vote : Knowledge_state.t -> Knowledge_state.t

val board_filter : Knowledge_state.t -> Wire_board.Feed_filter.t
(** The filter the Board shows now. A feed asked with another one is not its
    answer. *)

val apply_board :
  observed_at:Clock.Mono.t -> Wire_board.board_feed -> Knowledge_state.t -> Knowledge_state.t
val apply_board_hearths :
  observed_at:Clock.Mono.t -> Wire_board.board_hearth_entry list -> Knowledge_state.t -> Knowledge_state.t
val apply_thread :
  observed_at:Clock.Mono.t ->
  Wire_board.board_post * Wire_board.board_comment list ->
  Knowledge_state.t ->
  Knowledge_state.t
val mark_thread_loading :
  ?force:bool -> post_id:string -> read:Observed.read -> Knowledge_state.t -> Knowledge_state.t
(** Mark [active_thread] as [Observed.Loading] for [post_id] and clear stale
    comment selection / armed vote. Unless [force = true], preserves an
    already-loaded [Value], already-[Loading] slot, or settled non-retryable
    [Failed] state for the same [post_id]. *)

val reserve_thread :
  post_id:string -> read:Observed.read -> Knowledge_state.t -> Knowledge_state.t
(** Record that the read of [post_id]'s thread was sent, when [active_thread]
    is the slot of that post or the Board detail shows the post. A shown thread
    stays. A notice that comes while the read is out then makes its answer
    stale, so the thread is read once more. *)

val mark_thread_failed :
  ?target:string ->
  at:Clock.Mono.t ->
  reason:string ->
  retryable:bool ->
  Knowledge_state.t ->
  Knowledge_state.t

type succession_group = {
  chain_root_id : string option;
  lead : Wire_board.board_post;
  members : Wire_board.board_post list;
  chain_count : int;
  unique_keepers : int;
}

val filtered_posts : Knowledge_state.t -> Wire_board.board_post list
(** What the Board screen lists: its search text and its signal filter
    apply. *)

val posts_by : author:string -> Knowledge_state.t -> Wire_board.board_post list
(** What [author] wrote in the list in hand, whatever the Board screen
    searches for. *)

val group_succession_chains :
  Wire_board.board_post list -> succession_group list
(** Canonical SSOT succession-chain grouping for Board posts. *)

val board_row : Knowledge_state.t -> selected_index:int -> int * int
(** The heading row and the row the post at [selected_index] takes in the list. *)

val board_display_posts : Knowledge_state.t -> Wire_board.board_post list
(** Visual display order of selectable Board posts: collapsed/singleton chains
    yield [[grp.lead]], expanded multi-member chains yield [grp.members]. *)

val hottest_signal_threads : Knowledge_state.t -> Wire_board.board_post list
(** Signal posts by votes and comments. A post that gave way to a later one is
    not among them. *)

val selected_pulse_thread : Knowledge_state.t -> Wire_board.board_post option
val move_pulse_thread : delta:int -> Knowledge_state.t -> Knowledge_state.t
val selected_post : Knowledge_state.t -> Wire_board.board_post option

type board_selection = {
  filtered : Wire_board.board_post list;
  groups : succession_group list;
  highlighted : Wire_board.board_post option;
  detail : Wire_board.board_post option;
}

val board_selection : Knowledge_state.t -> board_selection
(** Compute the list, highlight and preview together. A jump outside the feed
    can open a different post. A collapsed row always opens the lead. *)

val board_detail_post_id : Knowledge_state.t -> string option
(** The post the Board detail shows. An explicit [Unlisted_jump] takes priority
    until the list selection moves
    to another row or a feed that lists it arrives ({!apply_board} then selects
    its row), otherwise the list selection. Feed and thread replies, the
    detail scroll bound, comment stepping, votes and Board CRUD all read it. *)

val board_detail_post : Knowledge_state.t -> Wire_board.board_post option
(** The post of {!board_detail_post_id}. For an uncached jump target it is the
    loaded thread's post, and [None] while that thread is not loaded. *)

val current_post : Wire_board.board_post -> Knowledge_state.t -> Wire_board.board_post
(** Use one edition of the post in the preview and its author form. *)

val post_extras :
  Wire_board.board_post -> Knowledge_state.t -> Wire_board.board_post_extras option
(** The metadata of {!current_post}, including the successor when known. *)

val post_lines :
  theme:Theme.t -> lang:Say.lang -> width:int -> Wire_board.board_post ->
  Knowledge_state.t -> Masc_tui_ui.Markdown.rendered_line list

type author_read =
  | Author_post of Wire_board.board_post * Wire_board.author_version
  | Reader_post
  | Needs_thread

val author_read : Knowledge_state.t -> author_read

val comment_refusal : post_id:string -> Knowledge_state.t -> Say.t option
(** A known closure stops a comment. The server still decides whether to
    accept any request, including one sent before a notice arrived. *)

type comment_action = Send_comment | Check_closed_post | Check_post_update | Post_unavailable

val comment_action : post_id:string -> Knowledge_state.t -> comment_action
(** What Enter on a completed draft can do given the most recent post read. *)

(** What [Space] does on the Board list: it folds the selected post's
    succession chain when the post belongs to one, and otherwise flips the
    Signal-only / All filter. The key handler and the card hint both read this,
    so the hint names the action the key runs. *)
type board_space_effect =
  | Board_space_toggle_chain of string
  | Board_space_toggle_signal_only

val selected_post_expandable_chain_root : Knowledge_state.t -> string option
val board_space_effect : Knowledge_state.t -> board_space_effect

val select_post_by_id :
  read:Observed.read -> post_id:string -> Knowledge_state.t -> Knowledge_state.t
(** Select [post_id] on [Knowledge_board], unfolding its succession chain or
    clearing blocking filters if needed, resetting thread view, and marking
    [active_thread] loading. *)

val wrapped_comment_lines_count :
  theme:Theme.t ->
  width:int ->
  ?max_body_lines:int ->
  Knowledge_state.threaded_comment list ->
  int
(** Exact wrapped visual row count (header + wrapped body lines per comment) for
    Board Preview and Thread Dive scroll math. *)

val uncached_thread_target : Knowledge_state.t -> string option
