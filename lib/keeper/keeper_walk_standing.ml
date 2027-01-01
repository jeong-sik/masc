type 'candidate t =
  { runtime_id_of : 'candidate -> string
  ; quota_scope_of : 'candidate -> Runtime_quota_window.scope option
  ; backpressure_of : 'candidate -> Runtime_candidate_backpressure.candidate option
  ; dispatchable : 'candidate -> bool
  ; member_of : 'candidate -> Keeper_walk_order.resumed_member
  }

type 'candidate waiting =
  { candidate : 'candidate
  ; until : float
  ; path : Runtime_candidate_standing.stated_path
  }

(* The stores are read when the walk decides whom to call next, because a
   failure of this walk may have just dated a scope a later candidate
   shares. *)
let split_by_stated_wait t candidates =
  let now = Unix.gettimeofday () in
  List.partition_map
    (fun candidate ->
       match
         Runtime_candidate_standing.stated_wait
           ~now
           ~runtime_id:(t.runtime_id_of candidate)
           ~quota_scope_of:t.quota_scope_of
           ~candidate_backpressure_of:t.backpressure_of
           candidate
       with
       | None -> Either.Left candidate
       | Some (until, path) -> Either.Right { candidate; until; path })
    candidates
;;

let demoted t candidates =
  let dispatchable, undispatchable = List.partition t.dispatchable candidates in
  Runtime_candidate_standing.order
    ~now:(Unix.gettimeofday ())
    ~policy:(Keeper_walk_order.keeper_walk Keeper_walk_owner.Every_mark_demotes)
    ~quota_scope_of:t.quota_scope_of
    ~candidate_backpressure_of:t.backpressure_of
    dispatchable
  @ undispatchable
;;

type ahead =
  { has_remaining_candidates : bool
  ; has_callable_fallback : bool
  }

let ahead t ~passed rest =
  let callable, _ = split_by_stated_wait t rest in
  let dispatchable = List.filter t.dispatchable callable in
  { has_remaining_candidates =
      List.exists
        (fun candidate ->
           match t.member_of candidate with
           | Keeper_walk_order.Untried -> not (passed candidate)
           | Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last -> false)
        dispatchable
  ; has_callable_fallback = not (List.is_empty dispatchable)
  }
;;

let held t { candidate; until; path = _ } =
  { Keeper_runtime_walk_evidence.runtime_id = t.runtime_id_of candidate; until }
;;

let first_release ~checked_waits ~held =
  let before
        (a : Keeper_runtime_walk_evidence.held)
        (b : Keeper_runtime_walk_evidence.held) =
    Float.compare a.until b.until < 0
  in
  List.fold_left
    (fun first wait -> Runtime_standing_laws.earlier before first (Some wait))
    None
    (checked_waits @ held)
;;
