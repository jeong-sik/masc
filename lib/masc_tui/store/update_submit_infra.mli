(** Submits the forms of the Infra workspace: a repository to add, and what to
    open or look for in the code. *)

module Form = Update_submit_form

val add_repository : Form.t -> Form.sent

val open_file : Form.t -> Form.sent
(** Opens the best match, or the text as a path when nothing matches. *)

val search_code : Form.t -> Form.sent
