
val negb : bool -> bool



module Nat :
 sig
 end

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type supply =
| Blocked
| Fresh
| Resting

val supply_of : int -> int -> bool -> bool -> bool -> supply

val room_for_words : int -> int -> int -> bool

type source =
| Listed of string
| Draw
| Revisit

val choose : string list -> (string -> bool) -> bool -> source

type hearing = { upload : string; heard : int }

val since : int -> hearing option -> int

val oldest : int -> hearing list -> hearing option

val still_free : supply -> int option -> int option -> bool

val promised : bool -> bool -> int -> int option -> bool

val consult : bool -> bool -> bool -> bool -> bool -> bool -> bool

val opening : bool -> bool -> bool -> bool -> bool -> bool

type page =
| No_page
| Ask_curator
| Tell_presenter

val page_for : bool -> bool -> bool -> bool -> bool -> page

type hand_in =
| Save_offer
| Already_saved
| Conflicting_offer

val submit : bool -> bool -> hand_in

type link =
| Unrelated
| Recording_changed
| Credit_curator

val attribute : bool -> bool -> bool -> bool -> bool -> link

type reader =
| Director
| Curator
| Presenter
| Other

type access =
| Hidden
| Assignment
| With_receipt

val visibility : reader -> bool -> bool -> bool -> bool -> access
