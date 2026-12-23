(** Edits the active field of the open form and starts a Board attachment upload from it. *)

val start_board_upload : now:Masc_tui_core.Clock.Mono.t -> notice:Masc_tui_core.Say.t -> upload:(Cmd.attachment_upload_target -> 'a) -> Model.inline_modal_state -> Model.t -> Model.t * 'a list

val edit_modal_field : Model.t -> Model.inline_modal_state -> string * int -> Model.t * 'a list
