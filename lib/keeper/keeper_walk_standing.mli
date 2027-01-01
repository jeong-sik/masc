(** What a walk reads about its candidates before it chooses whom to call. *)

type 'candidate t =
  { runtime_id_of : 'candidate -> string
  ; quota_scope_of : 'candidate -> Runtime_quota_window.scope option
  ; backpressure_of : 'candidate -> Runtime_candidate_backpressure.candidate option
  ; dispatchable : 'candidate -> bool
    (** Judged on the candidate itself. A runtime resolved before a
        [runtime.toml] reload still dispatches after it, so a read of the
        current table would sink it behind a sibling known to be exhausted
        (PR #28219 review, frozen-candidates thread). *)
  ; member_of : 'candidate -> Keeper_walk_order.resumed_member
  }

(** A candidate inside the time its provider stated. The walk does not call it
    before then (RFC-provider-path-rest 6.1, K1). *)
type 'candidate waiting =
  { candidate : 'candidate
  ; until : float
  ; path : Runtime_candidate_standing.stated_path
  }

(** The candidates that can be called now, then those that wait. Both keep the
    order they came in. A rest MASC chose states no time and only orders
    (K4). *)
val split_by_stated_wait : 'candidate t -> 'candidate list -> 'candidate list * 'candidate waiting list

(** The candidates in the order the rest of a walk calls them: the resting and
    exhausted ones behind their siblings, then those that cannot dispatch. An
    exhausted candidate that can dispatch never goes behind one that cannot,
    or the walk would fail on the dead head before it tried the others
    (PR #28219 review). *)
val demoted : 'candidate t -> 'candidate list -> 'candidate list

(** What stands behind the candidate an attempt calls. *)
type ahead =
  { has_remaining_candidates : bool
    (** An untried candidate the walk can go on to. One inside a stated wait
        is not one (K2): counted, it would make the attempt give up a busy
        account at once for a sibling the walk then does not call. *)
  ; has_callable_fallback : bool  (** Any candidate the walk can go on to. *)
  }

val ahead : 'candidate t -> passed:('candidate -> bool) -> 'candidate list -> ahead
(** An account passed while full may still serve the request, but cannot
    make the last untried candidate pass its own queue in turn. *)

val held : 'candidate t -> 'candidate waiting -> Keeper_runtime_walk_evidence.held

(** The wait that ends first. On equal dates the checked ones come before the
    uncalled ones, and each list keeps its order. *)
val first_release
  :  checked_waits:Keeper_runtime_walk_evidence.held list
  -> held:Keeper_runtime_walk_evidence.held list
  -> Keeper_runtime_walk_evidence.held option
