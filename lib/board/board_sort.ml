(** Board_sort — the post orders that no store index keeps.

    Hot, Recent and Updated are read from the indexes in {!Board_types}.
    Trending changes with the clock and Discussed has no index, so these two
    sort the posts by the keys below. Both keys end in the Recent order, so no
    two posts tie and a page of posts can start right after a given one.

    Trending ranks on net peer vote only, decayed by sqrt(age in hours). Reply
    count is a separate engagement signal and is NOT summed into the ranking
    score. The previous formula ((net + reply_count * 2) / sqrt(age)) boosted
    downvote-heavy controversial posts above cleanly upvoted posts — e.g. net
    -98 with 80 replies outranked net +40 with 0 replies at the same age. See
    [docs/spec/11-board.md] §5 and the board-karma-v2 plan.

    @since board-karma-v2 (S2) *)

type trending_key =
  { score : float
  ; written : Board_types.recent_post_key
  }

(* Age is floored at 1.0 hour so that sub-hour posts do not acquire a sub-1
   divisor spike. *)
let trending_key ~now (post : Board_types.post) : trending_key =
  let age_hours =
    Stdlib.Float.max 1.0 ((now -. post.created_at) /. Masc_time_constants.hour)
  in
  { score =
      Stdlib.Float.of_int (post.votes_up - post.votes_down) /. Stdlib.sqrt age_hours
  ; written = Board_types.recent_post_key_of_post post
  }

let compare_trending_key (a : trending_key) (b : trending_key) : int =
  match Stdlib.Float.compare b.score a.score with
  | 0 -> Board_types.compare_recent_post_key a.written b.written
  | order -> order

type discussed_key =
  { replies : int
  ; written : Board_types.recent_post_key
  }

let discussed_key (post : Board_types.post) : discussed_key =
  { replies = post.reply_count; written = Board_types.recent_post_key_of_post post }

let compare_discussed_key (a : discussed_key) (b : discussed_key) : int =
  match Stdlib.Int.compare b.replies a.replies with
  | 0 -> Board_types.compare_recent_post_key a.written b.written
  | order -> order
