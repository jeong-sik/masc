(** Submits the forms of lane add-ons and of the browser they drive. *)

module Form = Update_submit_form

val attach : Form.t -> Form.sent
val detach : Form.t -> target:Masc_tui_core.Nav.addon_removal -> Form.sent
val invoke_action : Form.t -> instance_id:string ->
  action_selector:Masc_tui_core.Nav.addon_action_selector option -> Form.sent

val act :
  Form.t -> instance_id:string -> expected_incarnation:string -> Form.sent

val save_declaration :
  Form.t ->
  file_name:string ->
  mode:[ `Create | `Save ] ->
  expected_source_revision:string option ->
  Form.sent
(** A new declaration takes its file name from the form. *)

val interact_with_browser :
  Form.t ->
  client_id:string ->
  tab_id:int ->
  expected_url:string option ->
  Form.sent
