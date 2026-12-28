
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type activity =
| Unlisted
| Waiting
| Settled

type state =
| No_number
| Unreadable
| Not_looked_up
| Looking_up
| No_notes
| Ready

type evidence =
| Unnumbered
| Broken
| Partial of activity
| Complete of bool

(** val state_of : evidence -> state **)

let state_of = function
| Unnumbered -> No_number
| Broken -> Unreadable
| Partial work ->
  (match work with
   | Unlisted -> Not_looked_up
   | Waiting -> Looking_up
   | Settled -> Unreadable)
| Complete material -> if material then Ready else No_notes

(** val include_artist : bool -> bool -> bool **)

let include_artist whole song_article =
  (||) whole (negb song_article)

(** val may_quote : bool -> bool -> bool -> bool **)

let may_quote same_artist same_title material =
  (&&) ((&&) same_artist same_title) material
