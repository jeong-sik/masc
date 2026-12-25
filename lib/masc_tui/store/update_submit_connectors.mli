(** Submits the two connector forms: which Keeper a channel or server talks to,
    and a reply to a Discord message. *)

module Form = Update_submit_form

val bind : Form.t -> Form.sent

val reply_on_discord : Form.t -> Form.sent
(** Sends a new reply, or goes on with the one whose outcome is not known. *)
