(** Where a signed-in person can answer an individual Gate question.
    Ordinary Gate actions keep the existing administrator check. A Keeper
    owner can answer a Patchbay question for a person on that Keeper only. *)

type route = Dashboard_gate | Keeper_review

val route_name : route -> string
(** Shared GraphQL and HTTP vocabulary for the route on a pending item. *)

val may_read_original : route option -> bool
(** A Keeper review retains the same masked input as its chat question. *)

type t

val from_session :
  route -> (unit -> (Authz_state.t * Auth_gate.authenticated) option) -> t
(** Read the current authenticated session when the queue has claimed
    an entry. The caller cannot supply an independent scope at resolution. *)

val decide :
  t -> Keeper_approval_queue_rules_types.pending_approval -> Authz_types.User_id.t option
(** Check the scope of the claimed entry and, for a Slack review, the
    registered owner. Applies to rejections as well as approvals. *)

val route :
  state:Authz_state.t -> caller:Auth_gate.authenticated ->
  Keeper_approval_queue_rules_types.pending_approval -> route option
(** The same checks for rendering. The write rechecks them on the server. *)

module For_testing : sig
  val dashboard : (keeper:string -> Authz_types.User_id.t option) -> t
end
