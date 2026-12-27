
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

type refusal =
| Is_over
| Was_let_go
| Is_held of string
| Is_confirmed
| Is_under_way
| Is_on_duty
| Is_elsewhere of string
| Is_planned_for of string
| Is_of of string
| Has_no_programme
| Has_changed
| Is_settled of status

type reply =
| Not_booked of refusal
| Has_it of shift
| Booked_as of status * bool

val running : int -> int -> int -> bool

val is_who : string option -> string -> bool

val needs_a_yes : string option -> string -> bool

val confirmed_as : int -> int -> int -> status

val booked_status : string option -> string -> slot -> int -> status

val finds : string -> string -> shift -> reply

val late : string -> string -> slot -> int -> string option -> reply option

val was_let_go : string -> shift option -> shift list -> bool

val stopped :
  string -> string -> slot -> int -> shift option -> shift list -> string
  option -> reply option

val objection :
  string option -> string -> slot -> int -> shift option -> shift list ->
  string option -> reply option

val planned_for : string option -> string option -> string option

val goes_on : status -> string -> microphone -> bool

val if_free :
  string option -> string -> status -> microphone -> string option -> reply

val made :
  string option -> string -> status -> microphone -> string option -> reply

val to_book :
  string option -> string -> slot -> int -> microphone -> shift list ->
  string option -> string option -> reply

type verdict =
| Cannot of refusal
| Becomes of status

val without_a_programme : shift -> refusal option

val no_right : string option -> shift -> refusal option

val may_say_yes : string option -> status -> bool

val on_offer : slot option -> shift -> bool

val if_theirs : string option -> status -> verdict

val to_accept :
  string option -> slot option -> bool -> int -> string option -> shift ->
  verdict

val by_themselves : string option -> bool

val to_decline : string option -> shift -> verdict

val on_the_air : int -> shift -> bool

val to_release : string option -> int -> shift -> verdict

val listed : int -> int -> microphone -> string option

type position = { at_name : string; at_mic : microphone; at_enabled : 
                  bool; at_scheduled : bool; at_open : bool;
                  at_regular : bool; at_standby : bool; at_guest : bool;
                  at_elsewhere : bool; at_cover : bool }

type permission =
| Can_present
| Disabled
| Already_presenting
| Not_registered
| Unassigned
| Other_presenter of string

val owns_mic : position -> bool

val may_relieve : bool -> bool -> bool -> bool

val participant : bool -> bool -> bool -> bool -> bool

val busy : position -> bool

val eligible : position -> bool

val assigned : position -> permission

val authority : position option -> permission

val closing : int -> int -> int -> bool

val to_cue : bool -> bool -> slot -> string option -> shift -> bool

val preparing : bool -> bool -> bool -> slot -> int -> int -> bool

val still_ahead : shift option -> bool

val incoming : slot -> slot -> string option -> microphone -> string option

val private_line : bool -> bool -> string option -> string -> bool

val after_reading : (bool * int) option -> int option

type commitment =
| From_plan of string option
| From_record of string option

val at_handover : bool -> bool -> microphone -> commitment

val always_busy : string list list -> string -> bool

val available_for_relief :
  string list -> string list list -> string list -> string list

val choose_relief : bool -> string list -> string list -> string option
