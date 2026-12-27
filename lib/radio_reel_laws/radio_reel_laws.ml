
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

type kind =
| Bumper
| Promo
| Ad
| Campaign
| Original

type role =
| Notice
| Booked
| Introduced

(** val purpose : kind -> role **)

let purpose = function
| Bumper -> Notice
| Promo -> Notice
| Ad -> Booked
| Campaign -> Booked
| Original -> Introduced

(** val accepts : kind -> bool -> bool -> bool -> bool -> bool **)

let accepts k minute dated listed music =
  match purpose k with
  | Notice -> (&&) (negb minute) (negb music)
  | Booked -> (&&) ((&&) ((&&) minute dated) listed) (negb music)
  | Introduced -> (&&) (negb minute) music

(** val evergreen : kind -> bool -> bool -> bool **)

let evergreen k bounded targeted =
  match purpose k with
  | Notice -> (&&) (negb bounded) (negb targeted)
  | Booked -> false
  | Introduced -> false

(** val permitted : bool -> bool -> bool -> bool **)

let permitted suspended continuing unrestricted =
  (||) (negb suspended) ((&&) continuing unrestricted)

(** val covers : bool -> bool -> bool -> bool -> bool **)

let covers channel begun whole months =
  (&&) ((&&) ((&&) channel begun) whole) months

(** val within : int -> int -> int -> bool **)

let within slot now width =
  (&&) ((<=) slot now) ((<) now ((+) slot width))

(** val due : int -> int -> int -> bool -> bool -> bool **)

let due slot now width opened allowed =
  (&&) ((&&) (within slot now width) opened) allowed

(** val unserved : int option -> int -> bool **)

let unserved served slot =
  match served with
  | Some last -> (<) last slot
  | None -> true

(** val playable : int option -> int -> bool -> bool -> bool **)

let playable served slot rested fits =
  (&&) ((&&) (unserved served slot) rested) fits

(** val in_month : bool -> bool -> bool -> bool -> bool **)

let in_month supplied targeted month overlaps =
  (&&) ((&&) ((&&) supplied targeted) month) overlaps

(** val fits_day : bool -> bool -> bool -> bool -> bool **)

let fits_day continuous music complete allowed =
  (&&) allowed ((||) complete ((&&) continuous (negb music)))

(** val inside_rest : int -> int -> int -> int -> bool **)

let inside_rest early late width rest =
  (<=) ((+) late width) ((+) early rest)

(** val stronger : int -> int -> int -> bool **)

let stronger slots recordings missing =
  (<) ((+) recordings missing) slots

(** val scheduled : bool -> bool -> bool -> bool **)

let scheduled enabled programmes continuous =
  (&&) enabled ((||) programmes continuous)

(** val current : bool -> bool -> bool -> bool **)

let current roster library today =
  (&&) ((&&) roster library) today

(** val page : bool -> bool -> bool -> bool **)

let page continuation named same =
  if named then same else negb continuation

type supply = { has_notice : bool; has_music : bool }

(** val empty_supply : supply **)

let empty_supply =
  { has_notice = false; has_music = false }

(** val include_kind : supply -> kind -> supply **)

let include_kind seen k =
  match purpose k with
  | Notice -> { has_notice = true; has_music = seen.has_music }
  | Booked -> seen
  | Introduced -> { has_notice = seen.has_notice; has_music = true }

(** val ready : supply -> bool **)

let ready seen =
  (&&) seen.has_notice seen.has_music
