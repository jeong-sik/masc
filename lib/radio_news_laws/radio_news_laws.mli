
val negb : bool -> bool



module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type kind =
| Bulletin
| Spot
| Pitch
| Schedule_note

type state =
| Pending
| Approved
| Queued
| Aired
| Dismissed
| Expired

val undecided : state -> bool

val is_open : state -> bool

val aired : state -> bool

val airs : state -> bool

val stops : state -> bool

val moves : state -> state -> bool

type credit = { cr_source : string; cr_publisher : string; cr_until : int }

val same_feed : credit -> credit -> bool

val one_of : string list -> credit -> bool

val in_time : int -> credit -> bool

val longer : credit option -> credit -> credit option

val longest : credit option -> credit list -> credit option

val credited : string list option -> credit -> credit list -> credit option

val until_of : credit option -> int option

val deadline : int -> kind -> int option -> int -> int option

val over : int -> int option -> bool

type story = { st_kind : kind; st_state : state; st_created : int;
               st_own : credit option; st_others : credit list }

val lapses : int -> int -> credit option -> story -> bool

val seen : int -> int -> string list option -> story -> state * credit option

type fate =
| Stays
| Credited of credit
| Ends

val retires : int -> int -> string list option -> story -> fate

val follows : int -> string list -> credit -> credit list -> fate

val gives_up : string list -> string list -> bool

type lead = { ld_id : string; ld_state : state; ld_published : int;
              ld_long : bool; ld_own : credit; ld_others : credit list }

val offered : int -> string list option -> lead -> credit option

val without : string -> string list -> string list

val one_each : int -> string list -> lead list -> (lead * credit) list

type pick = { pk_editor : string option; pk_checked : int; pk_from : 
              int; pk_until : int }

val by_editor : string option -> pick -> bool

val recommended : int -> string option -> state -> pick -> bool

type copy = { cp_credit : credit; cp_title : string; cp_published : int }

val current : int -> copy -> bool

val nobody : copy list -> bool

val same_instant : int list -> bool

val headline : copy list -> string option

val agreed : int list -> copy list -> string option

type dispute = { ds_published : int; ds_withdrawn : bool }

type standing = { sd_state : state; sd_held : bool; sd_title : string;
                  sd_until : int; sd_published : int; sd_former : string list }

type known =
| Unknown
| First_disputed of dispute
| Known of standing

type verdict =
| Ignore
| Repeat
| Correct
| Open_dispute
| Keep_dispute
| Hold of bool
| First
| Replace of bool
| Confirm

val reissues : bool -> bool -> standing -> verdict

val rewrites : bool -> bool -> standing -> string -> verdict

val revises : bool -> bool -> standing -> int list -> copy list -> verdict

val usable : int -> standing -> bool

val reconciles :
  int -> bool -> bool -> known -> int list -> copy list -> verdict

val judges : int -> bool -> bool -> known -> copy list -> verdict

val earlier : int -> int -> int

val bounded : credit list -> credit -> credit

val edition : int -> credit -> credit list -> copy list -> credit list

val another : credit -> int -> copy -> bool

val joins : credit -> int -> copy list -> credit list

val station_words : story -> bool -> bool -> string option -> string option

type reading =
| Read_now
| Record_again
| Leave_out

val reading_for : bool -> bool -> bool -> reading

val current_notice : bool -> bool -> bool

val as_aired : string list -> int -> bool -> bool -> bool -> credit -> bool

type publication =
| Retired_copy
| Not_yet_published
| May_read

val for_script : bool -> bool -> state -> publication
