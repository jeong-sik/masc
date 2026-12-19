(* See the interface. *)

type signal =
  | Place
  | Time_zone
  | Presence
  | Viewing
  | Battery
  | Network

let signal_rank = function
  | Place -> 0
  | Time_zone -> 1
  | Presence -> 2
  | Viewing -> 3
  | Battery -> 4
  | Network -> 5
;;

let compare_signal left right = Int.compare (signal_rank left) (signal_rank right)

module Signal_map = Map.Make (struct
    type t = signal

    let compare = compare_signal
  end)

module Time_zone_name = struct
  type t = string

  (* Printable ASCII without the space: IANA names use letters, digits and
     [/ _ - +]. Anything else is not a name the browser gave. *)
  let printable = function
    | '!' .. '~' -> true
    | (_ : char) -> false
  ;;

  let of_string text =
    if (not (String.equal text "")) && String.for_all printable text then Some text else None
  ;;

  let to_string name = name
end

module Utc_offset = struct
  type t = int

  (* UTC-12:00 (Baker Island) and UTC+14:00 (Line Islands). *)
  let westmost_minutes = -720
  let eastmost_minutes = 840

  let of_minutes minutes =
    if minutes >= westmost_minutes && minutes <= eastmost_minutes then Some minutes else None
  ;;

  let to_minutes minutes = minutes
end

module Battery_level = struct
  type t = float

  let of_float level =
    if Float.is_finite level && level >= 0.0 && level <= 1.0 then Some level else None
  ;;

  let to_float level = level
end

type time_zone =
  { name : Time_zone_name.t
  ; utc_offset : Utc_offset.t
  }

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

type viewing =
  | Visible
  | Hidden

type battery =
  { charging : bool
  ; level : Battery_level.t
  }

type effective_type =
  | Slow_2g
  | Two_g
  | Three_g
  | Four_g

type network =
  { effective_type : effective_type
  ; save_data : bool
  }

let user_state_to_string = function
  | Active -> "active"
  | Idle -> "idle"
;;

let user_state_of_string = function
  | "active" -> Some Active
  | "idle" -> Some Idle
  | (_ : string) -> None
;;

let screen_state_to_string = function
  | Locked -> "locked"
  | Unlocked -> "unlocked"
;;

let screen_state_of_string = function
  | "locked" -> Some Locked
  | "unlocked" -> Some Unlocked
  | (_ : string) -> None
;;

let effective_type_to_string = function
  | Slow_2g -> "slow-2g"
  | Two_g -> "2g"
  | Three_g -> "3g"
  | Four_g -> "4g"
;;

let effective_type_of_string = function
  | "slow-2g" -> Some Slow_2g
  | "2g" -> Some Two_g
  | "3g" -> Some Three_g
  | "4g" -> Some Four_g
  | (_ : string) -> None
;;

let equal_time_zone left right =
  String.equal left.name right.name && Int.equal left.utc_offset right.utc_offset
;;

let equal_user left right =
  match left, right with
  | Active, Active | Idle, Idle -> true
  | Active, Idle | Idle, Active -> false
;;

let equal_screen left right =
  match left, right with
  | Locked, Locked | Unlocked, Unlocked -> true
  | Locked, Unlocked | Unlocked, Locked -> false
;;

let equal_presence left right =
  equal_user left.user right.user && equal_screen left.screen right.screen
;;

let equal_viewing left right =
  match left, right with
  | Visible, Visible | Hidden, Hidden -> true
  | Visible, Hidden | Hidden, Visible -> false
;;

let equal_battery left right =
  Bool.equal left.charging right.charging && Float.equal left.level right.level
;;

let equal_effective_type left right =
  match left, right with
  | Slow_2g, Slow_2g | Two_g, Two_g | Three_g, Three_g | Four_g, Four_g -> true
  | Slow_2g, (Two_g | Three_g | Four_g)
  | Two_g, (Slow_2g | Three_g | Four_g)
  | Three_g, (Slow_2g | Two_g | Four_g)
  | Four_g, (Slow_2g | Two_g | Three_g) -> false
;;

let equal_network left right =
  equal_effective_type left.effective_type right.effective_type
  && Bool.equal left.save_data right.save_data
;;

type 'a reading =
  { value : 'a
  ; changed_at : float
  ; reported_at : float
  }

type 'a signal_state =
  | Off
  | Waiting
  | Reported of 'a reading

let record ~equal state value ~now =
  match state with
  | Off -> Off
  | Waiting -> Reported { value; changed_at = now; reported_at = now }
  | Reported last ->
    if not (equal last.value value)
    then Reported { value; changed_at = now; reported_at = now }
    else if now >= last.reported_at
    then
      (* [equal] can be coarser than the value: a position compares its fits,
         so the later report's accuracy replaces the earlier one. *)
      Reported { value; changed_at = last.changed_at; reported_at = now }
    else
      (* Two reports can be applied in the other order from their [now], or the
         clock can step back: the earlier report of an unchanged value is
         dropped, so the later time and its value stay. *)
      Reported last
;;
