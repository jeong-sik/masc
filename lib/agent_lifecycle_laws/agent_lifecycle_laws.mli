
val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type status =
| Accepted
| Ready
| Running
| Completed
| Failed

type decision =
| Move
| Refresh
| Invalid
| Closed

val decide : status -> status -> decision

val terminal : status -> bool

val successors : status -> status list

module Snapshot :
 sig
  val prefer : 'a1 option -> 'a1 option -> 'a1 option

  val owner : 'a1 -> 'a1 option -> 'a1 option -> 'a1 option
 end

module Recovery :
 sig
  val route :
    ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option -> 'a1
    list option
 end

module Invocation :
 sig
  val current_trace : 'a1 option option -> (unit -> 'a1 option) -> 'a1 option

  val event_id : 'a1 option -> (unit -> 'a1) -> 'a1

  type entry =
  | Full
  | Single

  type 'e outcome =
  | Answer
  | Terminal_tool
  | Yielded
  | Returned_error of 'e
  | Raised of 'e

  type 'e action =
  | Finish
  | Continue
  | Fail of 'e

  val settle : entry -> 'a1 outcome -> 'a1 action * bool option
 end

module Input :
 sig
  val settle :
    ('a1 -> 'a2 * 'a2) -> ('a2 -> 'a2 -> bool) -> 'a3 -> 'a3 -> 'a1 option ->
    'a1 -> ('a1, 'a3) result

  type ('r, 'state, 'e) settlement =
  | Refused of 'r
  | Unwritten of 'e
  | Stored of 'state

  val commit :
    ('a1 -> 'a3) -> ('a3 -> (unit, 'a4) result) -> ('a1, 'a2) result -> ('a2,
    'a3, 'a4) settlement

  type ('state, 'e) acceptance =
  | Applied of 'state
  | Blocked of 'e
  | Superseded

  val accept :
    ('a1 option -> 'a1 -> ('a1, 'a2) result) -> 'a1 option -> 'a1 option ->
    bool -> (unit -> 'a3) -> ('a3 -> (unit, 'a4) result) -> ('a3, 'a4)
    acceptance
 end

module Slot :
 sig
  type 'token command =
  | Enter of 'token
  | Leave of 'token

  val change :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 command -> 'a1 option * bool
 end

module Handoff :
 sig
  type 'name decision =
  | Available
  | Empty
  | Duplicate of 'name
  | Conflict of 'name

  val check :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 -> bool) -> 'a1 list -> 'a1 list ->
    'a1 decision

  val validate :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 -> bool) -> 'a1 list -> 'a1 decision
 end

module Fork :
 sig
  val evidence :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> 'a1 option -> 'a1
    option

  val view : 'a1 option -> (unit -> 'a1) -> 'a1
 end

module Authority :
 sig
  type use =
  | Pipeline
  | Reply
  | Delegate

  val permitted :
    ('a1 -> 'a1 -> bool) -> use -> 'a1 option -> 'a1 option -> bool

  type ('sink, 'journal) target =
  | Memory
  | Caller of 'sink
  | Durable of 'journal

  val destination :
    ('a1 -> 'a1 -> bool) -> use -> 'a1 option -> 'a1 option -> 'a2 option ->
    'a3 option -> ('a2, 'a3) target
 end

module Prompt :
 sig
  type decision =
  | Valid
  | Unbound
  | Missing
  | Changed
  | Different

  val verify :
    ('a1 -> 'a2 option) -> ('a1 -> 'a2 -> 'a3) -> ('a3 -> 'a3 -> bool) ->
    ('a2 -> 'a4 -> bool) -> ('a1 * 'a3) option -> 'a4 option -> decision
 end
