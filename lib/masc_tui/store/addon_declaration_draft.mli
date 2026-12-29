(** Prepare an editable declaration from the selected package. The create
    request remains responsible for rejecting a conflicting name. *)
val create :
  Model.t -> Masc_tui_protocol.Wire_lane_addon_packages.addon_package_preview ->
  carried:Masc_tui_protocol.Wire_lane_addon_packages.carried_package option -> Model.t * Cmd.t list

val source_text :
  lang:Masc_tui_core.Say.lang -> fields:Model.modal_form_field list ->
  read:(string -> string) -> string -> (string, string) result
(** Append guided inputs only to their carried package header. Full edits
    keep their original binding and source text. *)
