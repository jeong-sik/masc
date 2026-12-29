(** The Keepers a person made, as typed values: the answer of
    [GET /api/v1/auth/keepers] without its JSON. [Query.personalKeepers] reads
    it. *)

type keeper =
  { keeper_id : string
  ; engine_name : string
  ; runtime_id : string option
        (** The Runtime of the latest assignment; [None] until the first. *)
  ; readers : Authz_keeper_event.readers
        (** Who besides the owner reads its private records. *)
  }

(** The Keepers the person owns, in the order of their ids, from the
    authorization state of the request. *)
val load : Authz_state.t -> Authz_types.User_id.t -> keeper list

(** [load] over a list of owned Keepers that has been read already. *)
val of_owned : (Authz_types.Keeper_id.t * Authz_keeper_state.keeper) list -> keeper list

(** [subscribe_changed changed] calls [changed] when a person's Keeper is
    made, given a Runtime, or given other readers. It also covers a change of
    the owner's standing. Shared records are readable only while the owner
    acts, even when the Keeper's stored reader setting is unchanged.
    The new state is published by then. Returns the removal of the subscription.

    [changed] runs on the writer inside the zone, so it must not block or
    suspend. *)
val subscribe_changed : (unit -> unit) -> unit -> unit

(** A reader of the shared pool must also observe Operator Keeper
    registration and a stopped authorization store. The callback has the
    same non-blocking contract as {!subscribe_changed}. *)
val subscribe_reader_changes : (unit -> unit) -> unit -> unit

val affects_readers : Authz_zone.publication -> bool
(** The same publications as {!subscribe_reader_changes}, for a reader
    already observing its own credentials on the authorization zone. *)
