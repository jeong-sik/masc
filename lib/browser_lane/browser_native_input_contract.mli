(** Input completion contracts of the supported native Ego API. These are
    method semantics, not SDK-version guesses or physical key-state probes. This
    is the one list of what presses a key, a button or a touch: a command and a
    workflow step both name the method they use. *)
type method_ =
  | Click | Double_click | Drag_and_drop | Mouse_click | Press
  | Keyboard_press | Keyboard_paste | Keyboard_type | Keyboard_insert_text
  | Touch
      (** One tap or swipe of raw [Input.dispatchTouchEvent] calls. Its receipt is
          the browser's answer to the event that ends the touch. *)

type t = No_hold | Observed_receipt | Observed_native_window

val contract : method_ -> t
(** [No_hold] creates no key/button-down state. [Observed_receipt] still needs
    the actual SDK receipt and the existing release judge after execution.
    [Observed_native_window] needs local interval validation before following
    effects and independent Host classification before Input settlement. *)

val holds : t -> bool
(** May leave a key, a button or a touch down when its answer is lost or a
    dialog interrupts it. *)
