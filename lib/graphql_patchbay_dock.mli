(** GraphQL shapes of sticky docking over the editor's unsaved patch document:
    one drop ([Query.patchbayDock]) and which targets a drag may latch onto
    ([Query.patchbayDockTargets]).

    This module only reads the requests and writes the replies. The caller's
    [dock] and [check_targets] do the work. Neither field stores anything.

    @stability Evolving *)

(** The editor's unsaved document. *)
type draft =
  { patch_id : string
  ; toml : string
  }

type drop =
  { draft : draft
  ; subject : Patchbay_sticky_dock.drag_subject
  ; target : Patchbay_sticky_dock.snap_target
  ; answers : (string * Patchbay_sticky_dock.intake_answer) list
  }

type 'patch drop_outcome =
  | Docked of
      { patch : 'patch
      ; focus : Patchbay_first_class.module_addr option
      }
  | Needs_answers of
      { questions : Patchbay_sticky_dock.intake_question list
      ; rejected : Patchbay_dock.rejection option
      }
  | Refused of Patchbay_sticky_dock.refusal_reason
  | Invalid_draft of string
      (** [toml] is not a patch, or the drop would make one that is not. *)

type drag =
  { dragged_over : draft
  ; dragged : Patchbay_sticky_dock.drag_subject
  ; targets : Patchbay_sticky_dock.snap_target list
  }

type drag_outcome =
  | Targets_checked of (unit, Patchbay_sticky_dock.refusal_reason) result list
      (** One per target, in the order sent. *)
  | Targets_invalid_draft of string

(** The [Query.patchbayDock] and [Query.patchbayDockTargets] fields.

    A request that sets no field, or more than one, of an input that takes
    exactly one is answered with a GraphQL error, as is a [dock] or
    [check_targets] that returns [Error].

    Must be called once: it registers union members. *)
val make_fields :
  patch_typ:('ctx, 'patch option) Gql_field_error.Schema.typ ->
  invalid_draft_typ:('ctx, string option) Gql_field_error.Schema.typ ->
  dock:('ctx -> drop -> ('patch drop_outcome, Gql_field_error.t) result) ->
  check_targets:('ctx -> drag -> (drag_outcome, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
