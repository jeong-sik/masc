(** Sub-board policy and CRUD for one Board store.

    Runtime policy mutations take the store's persistence mutex before its
    state mutex. Policy writes compare the exact loaded file under the existing
    stable file lock before publication. Stale writers refuse. Scoped post
    creation separately guards its canonical Policy snapshot through the Posts
    append. Deletion uses the shared durable decision owner for Policy and Posts. *)

open Board_types

val sub_board_to_yojson : sub_board -> Yojson.Safe.t
val sub_board_of_yojson : Yojson.Safe.t -> sub_board option

val reload_sub_boards_under_persistence : store -> (int, string * exn) result
(** {!reload_sub_boards} for a caller that holds persistence. *)

val reload_sub_boards : store -> (int, string * exn) result
(** Explicit source load/reload. Replace both indexes on complete reads;
    partial rows grant no query or mutation authority. Unknown writes and
    interrupted publication require a fresh store. Count physical rows. *)

val create_sub_board :
  store ->
  slug:string ->
  name:string ->
  description:string ->
  owner:string ->
  ?members:string list ->
  ?access:sub_board_access ->
  unit ->
  (sub_board, board_error) result
(** The final uniqueness check precedes append while the persistence lock is
    held. An occupied slug returns [Already_exists] without appending. *)

val get_sub_board :
  store -> sub_board_id:string -> (sub_board, board_error) result

val read_uncounted_sub_board :
  store -> sub_board_id:string -> (sub_board, board_error) result
(** {!get_sub_board} that does not count posts: [post_count] is 0. The count is
    a pass over every post of the Board, so a caller that needs one counts the
    posts it shows and does not pay for the rest. *)

val list_sub_boards : store -> sub_board list
(** Best-effort display only; cannot establish policy completeness. *)

val read_sub_boards : store -> (sub_board list, board_error) result

val read_uncounted_sub_boards : store -> (sub_board list, board_error) result
(** {!read_sub_boards} that does not count posts: [post_count] is 0, and the
    rows keep the order of {!read_sub_boards}. *)

val update_sub_board :
  store ->
  sub_board_id:string ->
  ?name:string ->
  ?description:sub_board_description_edit ->
  ?members:string list ->
  ?access:sub_board_access ->
  unit ->
  (sub_board, board_error) result
(** An omitted [description] is [Keep_description].
    Capture the candidate policy and its snapshot without changing memory.
    Retain persistence while saving outside the state lock, then publish the
    policy under a fresh state lock only after the save succeeds. *)

val delete_sub_board :
  store -> authorization:sub_board_deletion_authorization -> sub_board_id:string ->
  (deletion_outcome, board_error) result
(** Record the original board ID/slug and canonical affected post IDs before
    model publication. Return durable only after both source writes and marker
    retirement; retained pending/unknown work follows the shared deletion owner. *)
