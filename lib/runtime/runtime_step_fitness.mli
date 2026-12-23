(** Whether a runtime can do the work of the place a step stands in.

    An order asks for an answer and nothing more. An internal job also asks that
    the answer come in a form it states, the completion review that the model
    judge with the tools MASC hands it, and a media seat that the model read or
    make images. So a step can be wrong in one place and right in another, and a
    runtime that is unfit here is still called there. *)

val unfit :
  Runtime_schema.step_place -> Runtime_instance.t -> Runtime_config_error.unfit option
(** The first thing the place needs and the runtime does not give. *)

val answer_form_unknown : Runtime_instance.t -> Runtime_config_error.unfit option
(** Why the registry of the jobs leaves the runtime out before it reads anything
    else of it: nobody says in what form its model answers. An official client
    is never left out for this. *)

val cannot_judge : Runtime_instance.t -> string option
(** Why a completion review is not asked of it. *)
