(** Signal-centric Board routing authority for Keeper lanes. *)

type t =
  | Targets of Keeper_identity.Keeper_id.t list
  | Broadcast
  | Thread_participants
  | Discoverable
(** Closed audience sum from the mixed-workload operation contract. An
    unaddressed comment on a public or internal thread can also enter semantic
    attention judgment for a non-participant. *)

type classification_error =
  | Invalid_board_target of string
  | Audience_not_recorded

type route =
  | Deliver of Keeper_world_observation_board_signal.wake_reason
  | Judge_discoverable
  | Ignore

val of_post : Board.post -> (t, classification_error) result
(** The audience the write boundary recorded with the post. A post that
    records none is [Error Audience_not_recorded]: its title and body are not
    read for an address. *)

val of_comment : Board.comment -> (t, classification_error) result
(** The audience the write boundary recorded with the comment. A comment that
    records none is [Error Audience_not_recorded]: its content is not read for
    an address, and neither is the post it belongs to. *)

val of_board_audience : Board.audience -> (t, classification_error) result
(** Project generic Board identities into canonical Keeper lane identities.
    This is the only MASC-specific step; Board remains Keeper-independent. *)

val reader_for_keeper : Keeper_meta_contract.keeper_meta -> Masc_board_handlers.Board_access.reader
(** Server-bound Keeper name and the same canonical/alias target matching as
    delivery. Callers never construct this reader from model-supplied fields. *)

val route_for_keeper
  :  audience:t
  -> meta:Keeper_meta_contract.keeper_meta
  -> signal:Board_dispatch.board_signal
  -> route Keeper_world_observation_board_signal.board_read
(** Check the current parent post's readership before any delivery or semantic
    judgment. A missing/unreadable parent is unavailable, never discoverable.
    A Keeper that a person owns is [Ignore]: a board post opens no turn on the
    owner's Runtime. While the authorization log cannot be read the owner is not
    known and the post is routed as to any Keeper; its row then waits in the
    queue and opens no turn either ({!Keeper_person_wake}). *)

val label : t -> string
val classification_error_to_string : classification_error -> string

val can_project_queued_stimulus
  : meta:Keeper_meta_contract.keeper_meta -> Keeper_event_queue.stimulus -> bool
(** Model-side queue observers must recheck parent readership. Unresolved
    routing rows and unavailable parents carry no raw payload into a prompt.
    Attention rows also require a discoverable parent. This is read-only and
    never consumes the stored source. *)
