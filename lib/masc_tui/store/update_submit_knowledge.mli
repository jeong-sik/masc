(** Submits the forms of the Knowledge workspace: Board posts, the shared
    memory's recovery and Wiki pages. *)

module Form = Update_submit_form

val post_to_board : Form.t -> Form.sent
val publish_direct : Form.t -> Form.sent
val propose_goal : Form.t -> Form.sent
val comment : Form.t -> post_id:string -> parent_id:string option -> Form.sent
val author_change :
  Form.t -> post_id:string -> node_id:string -> revision:string ->
  action:Masc_tui_core.Nav.board_author_action -> Form.sent
val delete_post : Form.t -> post_id:string -> node_id:string -> Form.sent
val recover_memory : Form.t -> Form.sent
val save_wiki_page : Form.t -> Form.sent
