(** The hold on an answer to a request that has only just come up.

    One key answers what is in front of the operator: [Y] and [N] decide the
    request in the approval strip, [a] to [d] answer the selected question, and
    Enter sends the choice in an open question window. The answer brings the
    next request under the same finger. A key held a moment too long then
    answered every request behind the first, and nobody had read them. A request
    can also come to the front by itself, just before a press meant for another.

    The terminal does not say which press is a repeat. It sends a held letter as
    the same bytes again, and the kitty keyboard protocol marks the repeats of a
    text key only in a mode that turns all typed text into escape codes. Time is
    what is left to tell them apart.

    {!settle} notices at one place, the end of [Update.step], that something else
    is in front. {!refuse} then holds an answer to it back until the operator has
    had {!first_pause_s} to see it. *)

open Masc_tui_core
open Masc_tui_keymap

(** A request that one key can answer, by its server id. *)
type request =
  | Tool_approval of string
  | Gate of string
  | Question of string

(** What the next answer goes to. *)
type front = {
  request : request;
  window_page : int option;
      (** The question shown in an open question window, or [None] for a row of
          the queue. *)
}

(** What the operator's hands did. *)
type hand =
  | Key of Keymap.Input.key_event
  | Other_input  (** The mouse or a paste. It does not repeat by itself. *)
  | Nobody  (** A reply, a timer or a resize. *)

type t =
  | Released
  | Holding of {
      front : front;
      moved_with : Keymap.Input.key_event option;
          (** [Some key]: the operator went to this request with [key], so only a
              repeat of [key] is held, until another key is pressed. [None]: it
              came up by itself or after an answer, so every press is held. *)
      until : Clock.Mono.t;
    }

val released : t
val equal : t -> t -> bool

val first_pause_s : float
(** Seconds from the moment a request comes up until an answer to it counts. It
    is longer than the wait before a held key starts to repeat: 0.5 s on the Mac
    where this was measured, and about 1 s at the longest in the Windows
    settings. A keyboard set to wait longer than this still gets one more answer
    out of a held key. *)

val next_pause_s : float
(** Seconds without a press that a refused press asks for. It is longer than the
    gap between two repeats, so a key that stays down never gets through. *)

val refuse :
  now:Clock.Mono.t ->
  answered:request list ->
  picked:front option ->
  t ->
  hand ->
  t option
(** [Some guard] when the step answered a request that is still held. Its state
    and commands are to be dropped, and [guard] is the guard to keep.

    [picked] is the question in an open window whose answer the step chose
    without sending it. A repeat of the key that brought that question up is
    refused too: it would choose for a question nobody has read, and the answer
    would leave later together with the others. *)

val settle :
  now:Clock.Mono.t ->
  answered:request list ->
  before:front option ->
  after:front option ->
  t ->
  hand ->
  t
(** The guard after a step that was not refused. [before] and [after] are what
    was in front around the step. *)
