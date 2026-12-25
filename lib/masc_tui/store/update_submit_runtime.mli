(** Submits the forms of the Runtime workspace: tools, skills, prompts and
    presets, and what a login's terminal waits for. *)

module Form = Update_submit_form

val answer_login : Form.t -> login_id:string -> Form.sent
(** Types the text into the login's terminal, or presses the key that [key:up]
    and its like name. *)

val call_tool : Form.t -> tool_name:string option -> Form.sent
(** Without a [tool_name] the form has a field for it. *)

val preview_skill : Form.t -> Model.t * Cmd.t list
(** Asks how the server reads the skill as it is written. The form stays open
    for more. *)

val create_skill : Form.t -> Form.sent
val save_skill : Form.t -> reference:string -> Form.sent
val delete_skill : Form.t -> reference:string -> Form.sent
val override_prompt : Form.t -> key:string -> Form.sent
val create_preset : Form.t -> Form.sent
