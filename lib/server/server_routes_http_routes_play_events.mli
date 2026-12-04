(** CanPlayMachine-only observation. The bearer stays in the Authorization
    header. Subscribe precedes the initial invalidation; every reconnection
    sends a new initial invalidation, so readers need no durable replay cursor.
    Only public machine/seat/room invalidations leave this route. A supplied
    room client owns an exact presence lease, renewed by transport keepalive,
    never after departure, revocation or expiry. MSX time uses the existing
    server spectator and ends with the connection. Seat authority is refreshed
    at relevant credential expiry boundaries and Keeper lifecycle changes,
    including when no machine frame changes. *)
val path : string

type change = Snapshot | Machine | Seats | Room | Keeper of string
val change_of_payload : machine:Machine_lane.t -> Yojson.Safe.t -> change option
(** Decode typed workspace dataset and Keeper lifecycle notifications relevant to Play.
    Machine observations belong to the selected machine; room changes are
    shared. A Keeper hint carries only the same identity visible in the public
    Play roster, so unrelated fleet activity cannot retire holder authority.
    Unrelated/private event payloads are never forwarded. *)
val frame : change -> string
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  val observe_seat_expiry : unit -> (float option, unit) result
  (** The deadline the stream's worker waits for: {!Play_seat.next_seat_expiry}.
      An authorization log that cannot be read is [Error ()]. *)

  val multi_account_binding_active : binding:Auth_gate.binding -> bool
  (** Live re-validation guard used by `/api/v1/play/events` for all
      multi-account credential bindings ([Session], [Pat],
      [Service_credential], [Player_credential]). *)

  val expires_at_of_multi_account :
    authz_state:Authz_state.t -> Auth_gate.authenticated -> float option
  (** Expiry deadline used by `/api/v1/play/events` for multi-account bindings. *)
end
