(** Submits the forms of lane add-ons and of the browser they drive. *)

module Form = Update_submit_form

val attach : Form.t -> Form.sent
val detach : Form.t -> target:Masc_tui_core.Nav.addon_removal -> Form.sent
val submit_action :
  ?modal:Model.inline_modal_state -> instance_id:string -> expected_incarnation:string ->
  Yojson.Safe.t -> Model.t -> Form.sent
(** An explicit repeat checks the original worker and input before deciding
    whether to recover the same request or begin a new one. *)

val post_action :
  ?modal:Model.inline_modal_state -> instance_id:string -> expected_incarnation:string ->
  request:[ `New | `Recover of Runtime_state.pending_action ] ->
  Yojson.Safe.t -> Model.t -> Model.t * Cmd.t list
(** Post an already canonical action. Recovery always reuses the first ID. *)

val invoke_action : Form.t -> instance_id:string ->
  action_selector:Masc_tui_core.Nav.addon_action_selector -> Form.sent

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
