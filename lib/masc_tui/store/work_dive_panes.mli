(** The panes of one Goal, Task or verification open on the whole Work screen.

    Its raw JSON has a card beside it, or on a narrow screen in place of it. *)

open Masc_tui_core
open Masc_tui_protocol

type subject =
  | Goal of Wire_goals.goal
  | Task of Wire_tasks.task
  | Verification of Wire_verification.verification_request

val subject : Model.t -> subject option
(** What is open. [None] too for a verification that the read does not hold. *)

val raw_json : subject -> Yojson.Safe.t

type pane =
  | Goal_tasks of Wire_goals.goal
  | Goal_verifications of Wire_goals.goal
  | Task_description of Wire_tasks.task
      (** Also of a Task with neither a text nor a verification. *)
  | Task_verification of Wire_tasks.task * Wire_verification.verification_request
  | Verification_card of Wire_verification.verification_request
  | Raw_json of subject

val panes : width:int -> Model.t -> pane list
(** What the keys and the mouse move between, by pane index, on a screen this
    wide. Empty when nothing is open. *)

val cards :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t * Rect.t
(** The card of what is open, and the card of its raw JSON. *)

val in_focus_order :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> Rect.t list
(** Where {!panes} are. Two of one card part it between them. *)
