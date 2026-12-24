open Masc_tui_core
open Masc_tui_keymap

type t =
  | Released
  | Holding of { quiet_since : Clock.Mono.t }

let released = Released

let equal a b =
  match a, b with
  | Released, Released -> true
  | Holding a, Holding b -> Clock.Mono.equal a.quiet_since b.quiet_since
  | Released, Holding _ | Holding _, Released -> false

(* Same scale as [Armed_actions.quit_arm_window_s]: long enough to bridge a pause in the
   middle of a sentence, short enough that a deliberate hotkey after it works. *)
let quiet_window_s = 2.5

type arrival =
  | Escape_key
  | Command_key
  | Typed
  | Pointer_press
  | Pointer_move
  | Machine

let arrival_of_key (ev : Keymap.Input.key_event) =
  if ev.mods.ctrl || ev.mods.alt then Command_key
  else
    match ev.key with
    | Keymap.Input.Escape -> Escape_key
    | Keymap.Input.Function _ -> Command_key
    | Keymap.Input.Char _
    | Keymap.Input.Enter
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Delete
    | Keymap.Input.Insert
    | Keymap.Input.Up
    | Keymap.Input.Down
    | Keymap.Input.Left
    | Keymap.Input.Right
    | Keymap.Input.Home
    | Keymap.Input.End
    | Keymap.Input.Page_up
    | Keymap.Input.Page_down ->
        Typed

let quiet_since_is_recent ~now ~quiet_since =
  let elapsed = Clock.Mono.seconds_since now ~since:quiet_since in
  elapsed >= 0.0 && elapsed < quiet_window_s

let is_holding ~now = function
  | Released -> false
  | Holding { quiet_since } -> quiet_since_is_recent ~now ~quiet_since

type verdict =
  | Pass
  | Hold

let admit ~now ~typing t arrival =
  match t with
  | Released -> (Pass, Released)
  | Holding { quiet_since } -> (
      if typing || not (quiet_since_is_recent ~now ~quiet_since) then
        (Pass, Released)
      else
        match arrival with
        | Escape_key -> (Hold, Released)
        | Typed -> (Hold, Holding { quiet_since = now })
        | Pointer_press -> (Pass, Released)
        | Command_key | Pointer_move | Machine -> (Pass, t))

let settle ~now ~was_typing ~is_typing t arrival =
  if is_typing then Released
  else
    match arrival with
    | Machine -> if was_typing then Holding { quiet_since = now } else t
    | Escape_key | Command_key | Typed | Pointer_press | Pointer_move -> t
