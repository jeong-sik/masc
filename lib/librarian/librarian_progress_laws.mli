
val negb : bool -> bool



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type alarm =
| E1
| E2
| E3
| E4
| E5
| W1
| W2
| W3

type severity =
| Ok
| Warn
| Error

type phase =
| Idle
| Asking
| Resting
| Bottom
| Stopped

type last_read =
| Fresh
| Committed
| Fault
| Lane
| Refused of bool * bool

type observation = { mode : phase; previous : last_read;
                     room_result : (bool * bool) option; has_lane : bool;
                     pending : bool; gap : bool; read_alone : bool }

type writer =
| Booting
| Retired
| Live of observation

val waiting : phase -> last_read -> bool -> bool

val lit : (bool -> bool -> bool -> bool) -> writer -> alarm -> bool

val order : alarm list

val alarms : (bool -> bool -> bool -> bool) -> writer -> alarm list

val serious : alarm -> bool

val level : alarm list -> severity

module Pulse :
 sig
  val changed : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool
 end

module Completion :
 sig
  type ('a, 'x) outcome =
  | Returned of 'a
  | Threw of 'x

  type ('a, 'x) decision =
  | Send of 'a
  | Interrupt of 'x

  val resolve :
    ('a2 -> bool) -> (unit -> 'a1) -> ('a1, 'a2) outcome -> ('a1, 'a2)
    decision
 end

module Advance :
 sig
  type 'v attempt =
  | Initial
  | Checking of 'v option

  type 'v action =
  | Caught_up
  | Ask of 'v attempt
  | Rest

  val no_new_version :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

  val probe :
    ('a1 -> 'a1 -> bool) -> 'a1 attempt option -> 'a1 option -> bool -> 'a1
    action

  val confirm :
    ('a1 -> 'a1 -> bool) -> 'a1 attempt option -> 'a1 option -> bool -> (unit
    -> 'a1 option) -> 'a1 action

  val take : ('a1 -> bool) -> 'a1 list -> ('a1 * 'a1 list) option
 end

module Molt :
 sig
  type measurement = { current_bytes : int; threshold_bytes : int }

  val current_bytes : measurement -> int

  val threshold_bytes : measurement -> int

  type held = { compaction_epoch : int option; growth : measurement option }

  val compaction_epoch : held -> int option

  val growth : held -> measurement option

  val bottom : held

  val vacant : held -> bool

  val above : measurement -> measurement -> bool

  val larger : measurement -> measurement -> measurement

  val join_option :
    ('a1 -> 'a1 -> 'a1) -> 'a1 option -> 'a1 option -> 'a1 option

  val join : held -> held -> held

  val wake : held -> held -> bool

  val recover : held -> held -> held -> held

  val offer : held -> held -> held * bool
 end

module Schedule :
 sig
  type reason =
  | Epoch of int
  | Growth_request of Molt.measurement

  type 'lane plan =
  | Hold of Molt.held
  | Launch of 'lane * reason

  val primary : Molt.held -> reason option

  val trim : (Molt.measurement -> bool) -> Molt.held -> Molt.held

  val schedule :
    (Molt.measurement -> bool) -> 'a1 option -> Molt.held -> 'a1 plan
 end

module LaneChange :
 sig
  type action =
  | Retry
  | Narrow
  | Pause

  val wide : bool -> bool -> action

  val same_lane : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

  val moved : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool

  val replaced : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool -> bool
 end

module Head :
 sig
  type 'l crossing =
  | Reset
  | Read_or_skip
  | Skipped_large of 'l

  val last : 'a1 -> ('a2 -> 'a1) -> 'a2 crossing -> 'a1 option

  val retain : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool
 end

module Handoff :
 sig
  type slot =
  | Receiving of Molt.held
  | Sealed of Molt.held

  val send : slot -> Molt.held -> (slot * bool) option

  val take : slot -> slot * Molt.held

  val seal : Molt.held -> slot -> slot

  val carry : slot -> Molt.held

  val seed : Molt.held -> slot * bool
 end

module Dispatch :
 sig
  type phase =
  | Before_follow
  | Followed

  val pending : phase -> Molt.held -> Molt.held -> Molt.held -> Molt.held
 end
