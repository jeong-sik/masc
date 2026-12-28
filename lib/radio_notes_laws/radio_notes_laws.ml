
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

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

type pause =
| Retry of int
| Cached of int
| Invalid

(** val due : int -> pause option -> bool **)

let due now = function
| Some p ->
  (match p with
   | Retry at_time -> (<=) at_time now
   | Cached at_time -> (<=) at_time now
   | Invalid -> false)
| None -> true

(** val progress : bool -> int -> pause option -> activity **)

let progress listed now prior =
  if listed
  then if due now prior
       then Waiting
       else (match prior with
             | Some p ->
               (match p with
                | Retry _ -> Waiting
                | Cached _ -> Settled
                | Invalid -> Settled)
             | None -> Settled)
  else Unlisted

(** val settle : int -> int -> int option -> pause **)

let settle finished retry_at = function
| Some deadline ->
  if (<=) deadline finished then Retry retry_at else Cached deadline
| None -> Retry retry_at

type 'a finding =
| Collected
| Deferred of 'a
| Malformed of 'a

(** val together : 'a1 finding -> 'a1 finding -> 'a1 finding **)

let together first next =
  match first with
  | Collected -> next
  | Deferred _ -> first
  | Malformed why -> (match next with
                      | Collected -> first
                      | Deferred _ -> next
                      | Malformed _ -> Malformed why)
