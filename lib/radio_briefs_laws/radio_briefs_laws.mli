
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type research =
| Nothing_yet
| Working
| Ready
| Called_off

type version = { vr_for : string; vr_number : int; vr_written : bool;
                 vr_research : research }

val own : string -> version -> bool

val current : string -> version list -> version option

val last_number : version list -> int

type plan =
| Prepared
| Withdrawn
| Missing

val plan_of : string -> version list -> plan

val settled : research -> bool

val closes : string -> version -> bool

val commission : string -> version list -> int option

type edit =
| Withdraws
| Leaves_the_sources
| Calls_off
| Brings of bool option

type refusal =
| Nothing_to_withdraw
| Not_the_editor
| Needs_a_mark

type outcome =
| Saves of version
| Refuses of refusal

val is_asked : string option -> string option -> bool

val research_now : string -> version list -> research

val carried : research -> research

val numbered : string -> int -> bool -> research -> version

val next : string -> version list -> bool -> research -> outcome

val save :
  string option -> string option -> string -> version list -> edit -> outcome

val songs_first : bool -> int option -> int -> int option

val is_a_part : int -> int -> int -> bool

type desk = { dk_start : int; dk_commission : string }

val edition_of : string -> (string * string) list -> string option

val asked_now :
  string -> (string * string) list -> desk option list -> (desk * string)
  option

val asked_before :
  (string * string) list -> desk option list -> (desk * string) list

val occurrence : bool -> bool -> int -> int -> bool

val assignment : string option -> string -> string option -> string option

val editor_line : bool -> bool -> bool

val active_desk : bool -> int -> int -> bool

type access =
| Ended
| Outside_team
| May_edit

val open_to_edit : int -> int -> bool -> string option -> string -> access

val unavailable : (string -> bool) -> string list -> string list

val planning : bool -> bool -> bool

val production_day : bool -> bool -> bool -> bool

val still_ahead : int -> int -> bool -> bool -> bool

val in_day : int -> int -> int -> int -> bool

type consultation =
| Private_plan
| No_plan
| Read_plan

val consult : bool -> bool -> bool -> bool -> bool -> consultation

val remind : bool -> int -> bool

type research_status =
| Unassigned
| Assigned
| In_progress

val progress : bool -> bool -> research -> research_status

val may_read_brief : bool -> bool -> bool -> bool -> bool -> bool

val include_guest : bool -> bool -> bool -> bool
