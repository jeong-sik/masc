(** One press answers one request.

    One key answers what waits in front of the operator: [Y] and [N] decide the
    request in the approval strip, [a] approves the selected verification, and
    Enter answers the question in an open window. The answer brings the next one
    under the same finger. A key held a moment too long then answered every
    request behind the first, and nobody had read them. A request can also come to
    the front by itself, just before a press meant for another.

    The terminal does not say which press is a repeat. It sends a held letter as
    the same bytes again, and the kitty keyboard protocol marks the repeats of a
    text key only in a mode that turns all typed text into escape codes. Time is
    what is left to tell them apart. So:

    - A press that did something is spent. While its key may still be down, the key
      answers nothing else.
    - A request that came up by itself is not answered until the operator has had
      time to see it. *)

open Masc_tui_core
open Masc_tui_keymap

type ask_owner = Keeper of string | Installation of string

val compare_ask_owner : ask_owner -> ask_owner -> int

(** Server identifiers are local to the Keeper or installation. *)
type request =
  | Tool_approval of { keeper : string; tool_call_id : string; approval_id : string }
  | Gate of string
  | Question of { owner : ask_owner; ask_id : string }
  | Verification of string
  | Goal of string

val equal_request : request -> request -> bool

type answer = {
  request : request;
  question : int option;
      (** A choice taken for this question of an open window. [None] is the answer
          that goes to the server. *)
  opened : bool;
      (** The operator opened this request itself: its window, form or detail. *)
}

(** What [Y] and [N] answer. *)
type fast_target =
  | Row of request option  (** The row selected in the waiting list, if any. *)
  | Strip of request option
      (** What the approval strip picked by itself, away from that list. *)

(** Where the next answer can go. *)
type in_front = {
  fast : fast_target;
  verification : request option;
      (** What [a] approves: the verification selected on its card. *)
}

type hand =
  | Key of Keymap.Input.key_event
  | Click
  | Other  (** A reply, a timer, a resize, a paste, or the wheel, which runs on. *)

type t

val start : t
val equal : t -> t -> bool

val first_pause_s : float
(** Seconds until a press can be told from a repeat, and until a request that came
    up by itself takes an answer. It is longer than the wait before a held key
    starts to repeat: 0.5 s on the Mac where this was measured, and about 1 s at
    the longest in the Windows settings. A keyboard set to wait longer than this
    still gets one more answer out of a held key. *)

val next_pause_s : float
(** Seconds without a press after one that was refused. It is longer than the gap
    between two repeats, so a held key keeps being refused. When the terminal
    itself stands still for this long, the next repeat looks like a new press. *)

val refuses : now:Clock.Mono.t -> hand -> answer list -> t -> bool
(** Whether a step that gives these answers is to be dropped. *)

val refused : now:Clock.Mono.t -> hand -> answer list -> t -> t
(** The guard after such a step. *)

val taken :
  now:Clock.Mono.t ->
  hand ->
  did_something:bool ->
  answer list ->
  before:in_front ->
  after:in_front ->
  t ->
  t
(** The guard after any other step. *)
