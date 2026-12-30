(** Edits the active field of the open form and starts a Board attachment upload from it. *)

val show : Model.inline_modal_state -> Model.t -> Model.t
(** This form in place of the open one, with the cursor after the text of its
    active field. *)

val start_board_upload : now:Masc_tui_core.Clock.Mono.t -> notice:Masc_tui_core.Say.t -> upload:(Cmd.attachment_upload_target -> Cmd.t) -> Model.inline_modal_state -> Model.t -> Model.t * Cmd.t list

val edit_active_field : Model.t -> Model.inline_modal_state -> Masc_tui_term.Text_cursor.edit -> Model.t * 'a list
(** Edits the active field at its cursor. A change drops the preview of a skill
    being written, because it was made from the text before. *)
