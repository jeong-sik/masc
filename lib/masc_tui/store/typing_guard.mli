(** The hold on typed keys after the system closed the field they were typed
    into.

    A text field the operator is typing in can close without a key from them:
    a new epoch, a lost workspace identity, a permission change, a Keeper that
    left the list, a viewport that shrank. The characters that follow then
    reach the hotkeys. [W] wakes a Keeper, [Y] approves, [i] opens the composer
    and the next Enter sends what was typed after it.

    {!settle} notices the close at one place, the end of [Update.step]: a
    message that did not come from the operator ended a state where typed keys
    were text. From then on {!admit} holds typed keys and pastes until the
    operator presses Esc, clicks, or stops typing for {!quiet_window_s}. *)

open Masc_tui_core
open Masc_tui_keymap

type t =
  | Released
  | Holding of { quiet_since : Clock.Mono.t }
      (** [quiet_since] is the close, or the last key held after it. *)

val released : t
val equal : t -> t -> bool

val quiet_window_s : float
(** Seconds without a typed key after which a hold ends by itself. A chosen
    value in the range of the other confirmation windows, not a measured one. *)

(** What reaches the guard, by what the operator's hands did. *)
type arrival =
  | Escape_key  (** Plain Esc, which also ends a hold and is consumed. *)
  | Command_key
      (** A key with Ctrl or Alt, or a function key: pressed on purpose, never
          typed as text. *)
  | Typed
      (** Any other key, and a paste: what an operator types into a field. *)
  | Pointer_press  (** A mouse button press. *)
  | Pointer_move  (** Wheel, drag and release. *)
  | Machine
      (** Not the operator: a reply, a timer, a resize, a focus report. *)

val arrival_of_key : Keymap.Input.key_event -> arrival

val is_holding : now:Clock.Mono.t -> t -> bool
(** [true] while a hold is in force and the last typed key, or the close, is
    less than {!quiet_window_s} old. *)

type verdict =
  | Pass  (** Let the message through. *)
  | Hold  (** Drop it: no state or command comes of it. *)

val admit :
  now:Clock.Mono.t -> typing:bool -> t -> arrival -> verdict * t
(** The verdict for one arrival, and the guard to keep. [typing] is whether a
    text field takes typed keys right now. While one does, there is nothing to
    hold. A [Typed] arrival renews the hold; Esc and a click end it. *)

val settle :
  now:Clock.Mono.t ->
  was_typing:bool ->
  is_typing:bool ->
  t ->
  arrival ->
  t
(** The guard after a step. A step that was not the operator's and left no
    text field where there was one starts a hold. Any step that leaves a text
    field open ends it. *)
