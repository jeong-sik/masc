(** The connected history of one Keeper turn. All joins are against retained
    records. IDs are local to this answer and edges point from cause to effect. *)

type gap = Missing | Unreadable

type event =
  | Turn of { turn_ref : Ids.Turn_ref.t; at : float; request_latency_ms : int option }
  | Passage of { patch_id : string; cable_id : string; at : float }
  | Verification of { verification_id : string; at : float }
  | Gap of { turn_ref : Ids.Turn_ref.t; reason : gap }

type relation =
  | Delegated
  | Returned
  | Delivered
  | Woken
  | Submitted
  | Followed_up

type node = { id : string; depth : int; keeper : string; event : event }
type edge = { parent_id : string; child_id : string; relation : relation }
type t = { root_id : string; nodes : node list; edges : edge list; truncated : bool }

type error = Discovery_unavailable

val read :
  config:Workspace.config ->
  readable:(string -> bool) ->
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  max_depth:int option ->
  max_nodes:int option ->
  (t, error) result
(** The caller authorizes the root before parsing its reference. The same
    judge is applied to every endpoint before it can affect this answer.
    Depth counts edges from the root in either direction. A failed ledger
    walk returns [Discovery_unavailable]. Only an exact, authorized address
    can produce a [Gap]. *)

module For_testing : sig
  val max_replay_keys : int
  (** Compact-key replay cache budget per request before streaming fallback. *)

  val with_store_scan_hook : (unit -> unit) -> (unit -> 'a) -> 'a
  (** Observe each underlying ledger scan in {!read}; restores the previous
      hook on return or exception. *)

  val workspace_request_cache_size : base_path:string -> int
  (** Number of cached verification projections retained for [base_path]. *)
end
