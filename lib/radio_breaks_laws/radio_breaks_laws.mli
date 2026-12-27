
val negb : bool -> bool



module Nat :
 sig
 end

val signed_off : bool -> bool -> bool -> bool -> bool -> bool

type progress =
| Lost
| Unsent
| Received

val sending : int -> progress

val holds_turn : bool -> bool -> bool -> progress -> bool -> bool -> bool

type decision =
| No_presenter
| Stage_in_use
| In_conversation
| With_editor
| After_stop
| Signed_off
| Guest_missed
| Call_presenter

val decide : bool -> bool -> bool -> bool -> bool -> bool -> bool -> decision

val solo : bool -> bool -> bool -> bool -> bool -> bool -> bool

type song_cue =
| Quiet
| Write_next
| Before_end
| Remind

val while_playing :
  bool -> bool -> int -> int -> int -> int -> int option -> song_cue

val offer_relief :
  bool -> bool -> bool -> bool -> int -> int -> int option -> bool
