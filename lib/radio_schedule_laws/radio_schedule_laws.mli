
module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val seq : int -> int -> int list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type 'a show = { sh_start : int; sh_end : int; sh_reads : bool;
                 sh_host : string option; sh_panel : string list;
                 sh_about : 'a }

val covers : int -> 'a1 show -> bool

val show_at : int -> 'a1 show list -> 'a1 show option

val within_day : 'a1 show -> bool

val apart : 'a1 show -> 'a1 show -> bool

val schedule_ok : 'a1 show list -> bool

type 'a channel = { ch_enabled : bool; ch_default : string option;
                    ch_shows : 'a show list }

val host_during : 'a1 channel -> 'a1 show option -> string option

val host_at : int -> 'a1 channel -> string option

val clash_in : int -> string list -> 'a1 channel list -> string option

val first_clash : int list -> 'a1 channel list -> (int * string) option

val double_booked : 'a1 channel list -> (int * string) option

val panel_during :
  'a1 channel -> string list -> 'a1 show option -> string list

val popped_up : bool -> string option -> 'a1 show option -> 'a1 channel

val hosted : string option -> 'a1 show -> 'a1 show

val retimed : 'a1 show list -> 'a1 channel -> 'a1 channel

val minutes_apart : int -> int -> int -> bool

val minutes_ok : int -> int list -> bool

val without_channel : string -> (string * 'a1) list -> (string * 'a1) list

val replacing :
  string -> 'a1 option -> (string * 'a1) list -> (string * 'a1) list

type change =
| Open_channel
| Set_schedule
| Clear_schedule

val target : change -> bool -> bool -> bool

val editor : string list -> string -> bool
