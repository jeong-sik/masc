
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

val add : int -> int -> int

val mul : int -> int -> int

val sub : int -> int -> int

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

type message =
| Strikes of int * int
| Lifts of int
| Lifts_all
| Silences
| Sets of int * int
| Resets
| Takes_bank of int
| Takes_program of int
| Presses of int
| Bends of int * int
| Says_nothing

val drum_line : int

val half : int

val most : int

val lift_kind : int

val strike_kind : int

val control_kind : int

val program_kind : int

val pressure_kind : int

val wheel_kind : int

val bank_control : int

val vibrato_control : int

val data_control : int

val volume_control : int

val pan_control : int

val expression_control : int

val fine_data_control : int

val pedal_control : int

val fine_maker_control : int

val maker_control : int

val fine_parameter_control : int

val parameter_control : int

val silence_control : int

val reset_control : int

val lift_all_control : int

val read_control : int -> int -> message

val read : int -> int -> int -> message

val look : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option

val put :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a2 -> ('a1 * 'a2) list -> ('a1 * 'a2) list

type channel = { bank : int; program : int; controls : (int * int) list;
                 pressure : int; wheel : (int * int); chosen : (int * int);
                 reach : (int * int); fine : (int * int); coarse : int }

val drum_bank : int

val fresh_channel : bool -> channel

val with_controls : channel -> (int * int) list -> channel

val with_sound : channel -> int -> int -> channel

val with_touch : channel -> int -> (int * int) -> channel

val with_chosen : channel -> (int * int) -> channel

val with_tuning : channel -> (int * int) -> (int * int) -> int -> channel

val pedal : channel -> bool

val enter : channel -> bool -> int -> channel

val set_control : channel -> int -> int -> channel

val reset : channel -> channel

val tuned : channel -> int -> int

type line = int * int

val same_line : line -> line -> bool

type life =
| Held
| Kept
| Falling of int

type note = { number : int; home : line; key : int; class0 : int;
              fades : int; now : life }

type recording = { which : int; its_class : int; its_fades : int }

type instruments = { takes : (int -> int -> int -> int -> recording list);
                     cut_fades : int }

type state = { channels : (line * channel) list; notes : note list;
               next_number : int }

val silence : state

val channel_of : state -> line -> channel

type order =
| Moves of line * channel
| Begin of int * line * int * int * int * int
| Let_go of int
| Cut_off of int
| End of int

type turn =
| Stays of life
| Falls of int
| Is_cut of int
| Is_over

val with_life : note -> life -> note

val cut_short : note -> int -> note

val says : note -> turn -> order list

val becomes : note -> turn -> note list

val turn_all : (note -> turn) -> note list -> order list * note list

val lifted : bool -> (note -> bool) -> note -> turn

val freed : line -> note -> turn

val ends_class : int list -> note -> bool

val cut : instruments -> line -> int list -> note -> turn

val silenced : line -> note -> turn

val faded : int -> note -> turn

val begin_all :
  line -> int -> int -> int -> recording list -> int -> order list * note list

val with_notes : state -> note list -> state

val with_channel : state -> line -> channel -> state

val meet : line -> state -> order list * state

val turned : (note -> turn) -> state -> order list * state

val moved : line -> channel -> state -> order list * state

val on_key : line -> int -> note -> bool

val struck : instruments -> line -> int -> int -> state -> order list * state

val answer : instruments -> line -> message -> state -> order list * state

val hear : instruments -> line -> message -> state -> order list * state

val pass : int -> state -> order list * state

val no_sound : instruments

val hear_silently : line -> message -> state -> state

val is_held : note -> bool

val is_kept : note -> bool

val as_in : state -> note -> turn

val take_up : state -> state -> order list * state

val without_notes : state -> state

val stop_all : state -> order list * state
