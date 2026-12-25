(** Board_sort — the post orders that no store index keeps: Trending changes
    with the clock, and Discussed has no index. Both orders are total. *)

type trending_key =
  { score : float
        (** Net vote / sqrt(age in hours), age floored at 1h. *)
  ; written : Board_types.recent_post_key
  }
(** What Trending sorts a post by at one evaluation time. *)

val trending_key : now:float -> Board_types.post -> trending_key

val compare_trending_key : trending_key -> trending_key -> int
(** Score DESC, then the Recent order (created_at DESC, post_id ASC). *)

type discussed_key =
  { replies : int
  ; written : Board_types.recent_post_key
  }
(** What Discussed sorts a post by. *)

val discussed_key : Board_types.post -> discussed_key

val compare_discussed_key : discussed_key -> discussed_key -> int
(** Reply count DESC, then the Recent order. *)
