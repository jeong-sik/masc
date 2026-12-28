(** The forms that open over a screen: their fields, values and help. *)

open Masc_tui_core
open Masc_tui_protocol

val inline_modal_for : Nav.inline_action_kind -> Model.inline_modal_state

val personal_activation_key : string
(** A choice field on the personal Keeper creation form. *)

val goal_proof_to_confirm :
  Model.inline_modal_state -> Wire_goal_confirmation.proof option
(** What Enter confirms in a [Nav.Goal_confirm] dialog. [None] while the proof
    is being read or when it could not be read, when nothing proves the Goal,
    and when the Goal no longer waits for a confirmation. *)

val reviewing_board : Model.inline_modal_state -> bool

val takes_enter : Model.inline_modal_state -> bool
(** A Goal without proof and a post awaiting a different key do not take Enter. *)

val modal_field_value : key:string -> Model.inline_modal_state -> string

val connector_form_allows_server : Model.inline_modal_state -> bool

val connector_form_names_scope : Model.inline_modal_state -> Wire_connectors.connector_name_scope option

val modal_active_field_value : Model.inline_modal_state -> string

val modal_field_multiline : Model.modal_form_field -> bool
(** The inline form's body fields accept literal line breaks. *)

val modal_field_help : key:string -> Say.t option
(** Concise contextual help / allowed enum values for the focused inline modal
    field, rendered below the input row so short labels never clip options. *)

val modal_field_raw_value : key:string -> Model.inline_modal_state -> string
(** Untrimmed field value for body editors (skills, prompt overrides). *)

val modal_update_active_field :
  (string -> string) -> Model.inline_modal_state -> Model.inline_modal_state

val modal_cycle_field : delta:int -> Model.inline_modal_state -> Model.inline_modal_state

val is_editable : Model.t -> Model.inline_modal_state -> bool
(** Whether keys and pasted text still go into the fields: the form is not being
    sent, and a [/btw] form is not showing its answer. A [Nav.Goal_confirm]
    dialog has no fields. *)
