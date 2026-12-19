(** The six signals a dashboard device can report, and their values.

    Every value is parsed once at the edge. A value outside its range is
    refused, never pressed into a nearby one. *)

type signal =
  | Place
  | Time_zone
  | Presence
  | Viewing
  | Battery
  | Network

val compare_signal : signal -> signal -> int

module Signal_map : Map.S with type key = signal

(** An IANA name as the browser gives it. The server has no tzdata, so
    whether the zone exists is not checked; a Keeper only reads it. *)
module Time_zone_name : sig
  type t

  val of_string : string -> t option
  (** [None] unless non-empty printable ASCII without spaces. *)

  val to_string : t -> string
end

(** Minutes east of UTC, as [-Date.getTimezoneOffset()]: KST is [+540]. *)
module Utc_offset : sig
  type t

  val of_minutes : int -> t option
  (** [None] outside UTC-12:00 to UTC+14:00, the ends of the zones in use. *)

  val to_minutes : t -> int
end

(** The battery's charge, as [BatteryManager.level]. *)
module Battery_level : sig
  type t

  val of_float : float -> t option
  (** [None] unless finite and from 0 to 1. *)

  val to_float : t -> float
end

type time_zone =
  { name : Time_zone_name.t
  ; utc_offset : Utc_offset.t
  }

(** [IdleDetector]'s two states. *)
type user_state =
  | Active
  | Idle

type screen_state =
  | Locked
  | Unlocked

type presence =
  { user : user_state
  ; screen : screen_state
  }

(** [document.visibilityState]. *)
type viewing =
  | Visible
  | Hidden

type battery =
  { charging : bool
  ; level : Battery_level.t
  }

(** [NetworkInformation.effectiveType]: the four values of the spec. *)
type effective_type =
  | Slow_2g
  | Two_g
  | Three_g
  | Four_g

type network =
  { effective_type : effective_type
  ; save_data : bool
  }

(** The spellings the browser APIs use, which the device file keeps too.
    A spelling the spec does not have is [None]. *)

val user_state_of_string : string -> user_state option
val user_state_to_string : user_state -> string
val screen_state_of_string : string -> screen_state option
val screen_state_to_string : screen_state -> string
val effective_type_of_string : string -> effective_type option
val effective_type_to_string : effective_type -> string

val equal_time_zone : time_zone -> time_zone -> bool
val equal_presence : presence -> presence -> bool
val equal_viewing : viewing -> viewing -> bool
val equal_battery : battery -> battery -> bool
val equal_network : network -> network -> bool

type 'a reading =
  { value : 'a
  ; changed_at : float  (** When the value last changed, as the server received it. *)
  ; reported_at : float  (** When it was last received, the same value or not. *)
  }

type 'a signal_state =
  | Off
  | Waiting  (** On, and no value has come yet. *)
  | Reported of 'a reading

val record : equal:('a -> 'a -> bool) -> 'a signal_state -> 'a -> now:float -> 'a signal_state
(** The state after a value arrives at [now]. [changed_at] moves only when
    [equal] says the value differs from the last one. A value [equal] to the
    last one keeps [changed_at]: at or after the last [reported_at] it
    replaces the stored value and [reported_at], since [equal] can be coarser
    than the value; before it, it is dropped. So [changed_at <= reported_at]
    always holds. An [Off] signal stays [Off]: the caller refuses reports for
    it before this. *)
