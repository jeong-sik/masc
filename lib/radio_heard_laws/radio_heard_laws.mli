
module Nat :
 sig
 end

type source =
| Podcast
| Live

type ending =
| Heard
| No_transcript
| Unanswered
| Missed

type episode =
| Fetching
| Nothing_sent
| Handed_over
| Over of ending

val may_start : source -> episode option -> bool

type reply =
| Transcript
| Refusal
| Nothing_left

val answered : reply -> episode

val settled : episode -> episode

type call =
| Wait
| Listen
| Miss
| Past

val live_call : int -> int -> int -> episode option -> call

type 'piece decision =
| Wrote of 'piece
| Passed_over

type ('text, 'piece) kept = { k_until : int; k_text : 'text option;
                              k_passage : 'text option;
                              k_decision : 'piece decision option }

val in_use : int -> bool -> int -> bool

val tidied : int -> bool -> ('a1, 'a2) kept -> ('a1, 'a2) kept

type ('text, 'piece) verdict =
| Writes of 'piece * 'text
| Passes

val decided :
  int -> bool -> ('a1, 'a2) verdict -> ('a1, 'a2) kept -> ('a1, 'a2) kept
  option

val offered : int -> bool -> ('a1, 'a2) kept -> 'a2 option
