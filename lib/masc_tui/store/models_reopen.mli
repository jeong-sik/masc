(** What is open again after the server refused a change that was made there. *)

open Masc_tui_protocol

type t =
  | As_it_was of Models_panel.t
      (** With what was chosen, and at the place to correct. Why it was refused
          is said beside it. *)
  | Asking of Models_panel.t
      (** The panel says itself what stands in the way, and asks about it. *)

val after : is_of_now:bool -> Wire_models_answer.refusal list -> Models_panel.t -> t
(** [is_of_now] is whether the refusal counts the steps of the settings on the screen.
    Of any others nobody can say whether they go with an account. *)
