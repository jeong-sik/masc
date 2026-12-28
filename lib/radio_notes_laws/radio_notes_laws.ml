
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

(** val state_of : bool -> bool -> bool -> bool -> activity -> state **)

let state_of number readable missing material work =
  if negb number
  then No_number
  else if negb readable
       then Unreadable
       else if missing
            then (match work with
                  | Unlisted -> Not_looked_up
                  | Waiting -> Looking_up
                  | Settled -> Unreadable)
            else if material then Ready else No_notes

(** val include_artist : bool -> bool -> bool **)

let include_artist whole song_article =
  (||) whole (negb song_article)

(** val may_quote : bool -> bool -> bool -> bool **)

let may_quote same_artist same_title material =
  (&&) ((&&) same_artist same_title) material
