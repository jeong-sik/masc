(** One installation's SQLite catalog. A request is first pending. A
    delivery replaces its private prompt with a result fingerprint and
    either one immutable palette or one rejection in the same transaction. *)
type t
val with_open : state:string -> Theme_request.package -> (t -> 'a) -> ('a, string) result

type page = {
  palettes : (float * Theme_palette.t) list;
  more : bool;
}

type state = Idle | Pending | Published | Rejected of Theme_request.rejection

type observation = {
  latest : state;
  at : float;
  pending : int;
  total : int;
  page : page;
}

val observe : t -> now:float -> (observation, string) result
val older : t -> before:string -> (page, string) result
(** Descending settlement order. The cursor belongs to a published palette,
    so later requests or out-of-order replies do not move it. *)

type submission = Submitted of string * observation | Input_conflict

val compose :
  t -> now:float -> action_id:string -> brief:string ->
  Lane_action_wire.transfer * (submission, string) result
(** The original request ID on a replay of the same action. A different
    input under that ID is refused before a write. *)

val requests : t -> after:string option -> (Yojson.Safe.t list, string) result
val deliver : t -> now:float -> request_id:string -> Yojson.Safe.t -> (bool, string) result
(** True for a committed result, including a rejection and an identical
    replay. Unknown IDs and conflicting replays have no effect. *)
