(** Actions that take a second press: quitting, stopping a Keeper, and taking an account off. *)

open Masc_tui_core

val quit_arm_window_s : float
(** Seconds during which a second [Ctrl+Q] confirms and exits the TUI. *)

val quit_is_armed : now:Clock.Mono.t -> Model.t -> bool
(** Whether a [Ctrl+Q] now would quit. *)

val quit_arm_toast_message : Say.t
(** Single-SSOT warning toast shown while [Ctrl+Q] quit-confirmation is armed. *)

val disarm_quit : Model.t -> Model.t
(** Clear [quit_armed_at] and any {!Toast_quit_arm} warning toast without
    disturbing unrelated toasts. *)

val keeper_stop_arm_window_s : float
(** Seconds during which a second [D] confirms and shuts down the armed Keeper. *)

val keeper_stop_is_armed : now:Clock.Mono.t -> Model.t -> bool
(** Whether a [D] on the armed Keeper would stop it now. *)

val keeper_stop_arm_toast_message : name:string -> Say.t
(** Single-SSOT warning toast shown while [D] stop-confirmation is armed. *)

val disarm_keeper_stop : Model.t -> Model.t
(** Clear [keeper_stop_armed] and any {!Toast_keeper_stop_arm} warning toast
    without disturbing unrelated toasts. *)

val unbind_arm_window_s : float
(** Seconds during which a second [U] on the same target sends the request. The
    same window as {!keeper_stop_arm_window_s}. *)

val unbind_is_armed : now:Clock.Mono.t -> Model.unbind_target -> Model.t -> bool
(** Whether [unbind_armed] holds this target and its window is still open. *)
