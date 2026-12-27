(** Read authority comes from the calling boundary, never tool arguments or
    text in a post. Only Direct readership is enforced here; the other
    visibility modes retain their existing behavior. *)
type reader =
  | Anonymous
  | Named of { name : string; addressed_by : Board_types.Agent_id.t -> bool }
  | Operator
  | Workspace_member of { actor_id : string; owned_keeper_ids : string list }
(** A signed-in workspace member (or service) in multi-account mode.
    [actor_id] is the caller's canonical Board id; [owned_keeper_ids] are the
    Keepers whose deliveries this caller may read. No [Direct] post opens to
    a workspace Admin unless that Admin authored it, was addressed by it, or
    owns a Keeper it was delivered to. *)

val named : string -> reader
(** An authenticated exact-name reader, without Keeper aliases. *)
val name : reader -> string option
val names : reader -> string list
(** Every name the reader goes by: its own, and for a member those of the
    Keepers whose deliveries it reads. [Anonymous] and [Operator] name nobody. *)
val is_operator : reader -> bool
val cache_key : reader -> string
(** For HTTP readers whose [Named] address predicate is exact-name equality. *)
val can_read_fields :
  reader:reader -> author:Board_types.Agent_id.t -> visibility:Board_types.visibility ->
  audience:Board_types.audience option -> bool
val can_read : reader:reader -> Board_types.post -> bool

val authorize_closure :
  reader:reader -> action:[ `Close | `Reopen ] -> actor:Board_types.Agent_id.t ->
  Board_types.post -> (unit, Board_types.board_error) result
(** For the current row under the write lock. Reading on behalf of a Keeper
    or administering the Board does not confer authorship. *)

val can_post_in_sub_board : author_id:Board_types.Agent_id.t -> Board_types.sub_board -> bool
(** Existing Open/member/owner posting policy; reader privilege is separate. *)
