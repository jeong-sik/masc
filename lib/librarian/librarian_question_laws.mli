
module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val number : int -> int -> int

val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool

type 'a change =
| Keep
| Start of 'a
| Cancel
| Replace of 'a

val follow : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 change

module Envelope :
 sig
  type ('q, 's) response =
  | Invalid
  | No_answer
  | Answer of 'q * 'q * 's

  val verified :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2)
    response -> bool

  type verdict =
  | Late
  | Reject
  | Deliver

  val route : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> (unit -> bool) -> verdict
 end

module Refusal :
 sig
  val missing : bool -> bool -> int -> int -> bool -> bool

  val room :
    ('a1 -> bool) -> 'a1 -> 'a1 option -> bool -> bool -> bool * 'a1 option
 end
