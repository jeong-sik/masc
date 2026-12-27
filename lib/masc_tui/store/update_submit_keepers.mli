(** Submits the forms of the Keepers workspace: a Keeper's lifecycle, its saved
    history, a note to it and its GitHub token. *)

open Masc_tui_core
module Form = Update_submit_form

val create_group : Form.t -> Form.sent
(** Creates an empty Keeper group. The server refuses an existing ID. *)

val change_lifecycle : Form.t -> keeper:string -> Form.sent
(** Starts, pauses, resumes, stops or resets, as the form names it. Stopping
    and resetting also need the Keeper's name typed. *)

val purge : Form.t -> keeper:string -> Form.sent

val control :
  Form.t -> keeper:string -> Nav.keeper_destructive_action -> Form.sent
(** What the operator chose before the form opened, once the name is typed. *)

val clear_conversation : Form.t -> keeper:string -> Form.sent
val write_operator_note : Form.t -> keeper:string -> Form.sent
val save_github_token : Form.t -> keeper:string -> Form.sent
