
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type status =
| Invited
| Committed
| On_air
| Completed
| Declined
| Released
| Superseded

val same_status : status -> status -> bool

val holds : status -> bool

type shift = { sh_id : string; sh_channel : string; sh_start : int;
               sh_end : int; sh_title : string; sh_host : string;
               sh_status : status; sh_note : string; sh_roster : bool }

val meets : shift -> shift -> bool

val clash : shift -> shift -> bool

val elsewhere : shift list -> shift -> shift option

type booking =
| Refused of shift
| Known of shift
| Confirmed of shift * shift
| Assigned of shift

val same_programme : shift -> shift -> bool

val says_the_same : shift -> shift -> bool

val confirmed : shift -> shift -> shift

val placed : shift list -> shift option -> shift -> booking

val booked : shift list -> shift option -> shift -> booking

type moving =
| Not_theirs
| Busy of shift
| Moved of shift

val with_status : status -> string option -> shift -> shift

val moved :
  shift list -> string option -> status -> string option -> shift -> moving

type follow =
| Nothing
| Ends_its_words
| Resumes_its_programme
| Closes_its_channel

val follows : status -> status -> bool -> follow

val on_duty : int -> shift -> bool

val over : int -> shift -> bool

val outstanding : int -> shift -> bool

type noted = { nt_key : string; nt_open : bool }

val observes : int -> string -> noted option -> shift -> bool

type past = { ps_status : status; ps_since : int }

type tenure = { tn_shift : shift; tn_booked : bool; tn_created : int;
                tn_updated : int; tn_before : past list;
                tn_observed : int option }

val invited : past -> bool

val accepted_by : int -> past -> bool

val present : tenure -> past

val held_then : int -> tenure -> bool

val held_at : string -> int -> bool -> tenure -> bool

val decides : string -> shift -> shift -> bool

val released_before : string -> shift -> shift list -> bool

val released : string -> shift -> shift list -> bool

type answer =
| Awaited
| Accepted
| Turned_down
| Expired
| Cancelled

type offer = { of_host : string; of_answer : answer; of_updated : int;
               of_expires : int }

val is_accepted : offer -> bool

val passed_at : offer -> int option

val passed_by : int -> offer -> bool

val passed_after : int -> offer -> bool

val answered : answer -> int -> offer -> offer option

val lapsed : int -> offer -> bool

val asked_already : answer -> bool

type relief =
| Comes
| Nobody_comes
| Unanswered

val relief_from : string list -> int -> int -> offer list -> relief

type slot = { sl_start : int; sl_end : int; sl_title : string;
              sl_host : string option; sl_open : bool; sl_empty : bool;
              sl_reads : bool }

val regular : bool -> string list -> string -> bool

val may_cover : bool -> string list -> string list -> string -> bool

val airing : slot -> bool

val hosted : slot -> bool

val names : slot -> string -> bool

val of_slot : slot -> shift -> bool

type timetable = string -> int -> slot option

val still_planned : timetable -> shift -> bool

val counts : slot -> shift -> bool

val expected : status -> bool

val without_presenter : shift -> shift

val without_programme : shift -> shift

val tidied : timetable -> (string -> bool) -> shift -> shift option

type microphone = { mc_host : string option; mc_shift : shift option }

val nobody : shift option -> microphone

val promised : string -> slot -> string -> shift

val by_timetable :
  timetable -> shift list -> string -> slot -> shift option -> microphone

val let_go : slot -> shift -> shift list -> bool

val by_shift :
  timetable -> shift list -> shift list -> string -> slot -> shift ->
  microphone

val still_here : (string -> bool) -> shift -> shift

val presents :
  timetable -> (string -> bool) -> shift list -> shift list -> string -> slot
  -> shift option -> microphone

type entrance =
| Nobody_enters
| Goes_on
| Enters_anew of string
| Takes_it_up of shift

val entering : microphone -> entrance

val opened : string -> slot -> string -> shift
