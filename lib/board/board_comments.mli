(** Comment queries and write-ahead mutations for one Board store.

    Staging validates without publishing state. The persistence lock spans
    append and a fresh state-lock commit. If that commit refuses the appended
    row, cleanup rewrites the current comments within the same persistence lock.
    This owner retains the existing admission and partial-source policies. *)

open Board_types

val compare_comments_oldest_first : comment -> comment -> int
(** Shared ordering for standalone and atomic post/thread reads: creation
    timestamp, then canonical comment ID. Hidden by the public Core interface. *)

val require_reply_parent_unlocked :
  store -> Post_id.t -> Comment_id.t option -> (unit, board_error) result
(** Check membership in this post's comment listing under the state lock.
    Used both before attachment promotion and during the durable comment. *)

val observe_comments_unlocked : store -> Post_id.t -> comments_observation
(** Capture indexed rows and completeness while the caller holds persistence
    then state locks. Does not acquire locks or perform source I/O. *)

val observe_comments :
  store -> post_id:string -> (comments_observation, board_read_error) result
(** Display rows with their completeness, including accepted prefixes of a
    refused source. Does not require the parent post to exist. *)

val comment_intake : store -> post -> comment_intake
(** Whether [post] takes another comment: the closed state of the row the
    caller read, then the comment cap as the write boundary counts it (live
    comments, expired rows excluded). A projection of the write's own checks;
    the write decides again when a comment arrives. Source unreadability is
    not folded in: the write reports that itself. Takes the state lock when
    the post is open. *)

val add_comment :
  store ->
  reader:Board_access.reader ->
  lookup:Recipient_lookup.t ->
  post_id:string ->
  author:string ->
  content:string ->
  ?parent_id:string ->
  ?ttl_hours:int ->
  ?attachment_ids:string list ->
  unit ->
  (comment, board_error) result

val add_comment_with_audience :
  store ->
  reader:Board_access.reader ->
  lookup:Recipient_lookup.t ->
  post_id:string ->
  author:string ->
  content:string ->
  ?parent_id:string ->
  ?ttl_hours:int ->
  ?attachment_ids:string list ->
  unit ->
  (comment_creation, board_error) result

val read_comments :
  store -> post_id:string -> (comment list, board_read_error) result
(** Complete indexed comments for the parsed post ID, without checking parent
    existence. Only a complete source may answer [Ok []]. An incomplete source
    answers [Read_source_unavailable]; retained orphan rows remain readable. *)

val get_comment :
  store -> comment_id:string -> (comment, board_error) result
(** Complete-source point query; display rows remain available through
    {!observe_comments} when the source is incomplete. *)

val list_newest_comments_unlocked :
  store -> ?predicate:(comment -> bool) -> limit:int -> unit -> comment list
(** Collect up to [limit] newest matching comments while the caller holds
    [store.mutex], without sorting the full comment table when [limit] is small. *)

val list_comments : store -> ?limit:int -> unit -> comment list
