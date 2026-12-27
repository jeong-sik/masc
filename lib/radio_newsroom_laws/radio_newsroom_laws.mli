
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val asks : bool -> int -> int -> bool

val rest : int -> int -> int -> int -> int

type 'item call =
| Present of 'item list
| Review of 'item list
| Silent

val presenter_hears : 'a1 list -> 'a1 call list

val desk_reviews : 'a1 list -> 'a1 call list

val desk_hears : bool option -> 'a1 list -> 'a1 list -> bool -> 'a1 call list

val tells : bool option -> 'a1 list -> 'a1 list -> bool -> 'a1 call list

type standing =
| Needs_owner
| Waits
| Goes
| Over
| Passes_on

val for_presenter : bool -> bool -> bool -> bool -> bool -> standing

type matter =
| News of bool
| Silence of bool * bool option

val still_so : matter -> bool

val as_it_is_now : matter -> standing

val for_another : matter -> standing

val for_editor : bool -> bool -> bool -> matter -> standing

type assignment =
| Elsewhere
| Damaged
| Closed_channel
| Microphone of bool * bool * bool * bool * bool
| News_desk of bool * bool * bool * matter

val standing_of : bool -> assignment -> standing

type 'job lookup = { lk_job : 'job; lk_until : int; lk_over : bool }

type 'job look =
| Has of 'job lookup
| Starts
| Busy

val read_again : int -> int -> int -> int

val kept : int -> 'a1 lookup list -> 'a1 lookup list

val running : 'a1 lookup list -> int

val looks : ('a1 -> bool) -> int -> 'a1 lookup list -> 'a1 look

type reader =
| Counts_only
| Booth
| Editorial

val readership : bool -> bool -> bool -> bool -> reader

val may_check : reader -> bool -> bool -> bool -> bool

val display_until : bool -> bool -> int -> int -> int option
