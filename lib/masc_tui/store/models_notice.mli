(** What the Models screen says of its own: the save on its way, why one
    stopped, what the last one did, a file that changed, a read that failed. *)

open Masc_tui_core

val of_store : clock:Models_words.clock -> Models_store.t -> Models_sentence.t list
(** Below the list. What the server refused at the line the person is on is left
    to {!beside}. *)

val beside : Models_store.t -> (Models_rows.t * Say.t) list
(** What the server refused, each at the line it is about. *)

val file_unread : is_running:bool -> Say.t
(** Why nothing can be changed yet: the server has not read the file. [is_running]
    says whether it runs on one it read before. *)

val account_changed : Models_store.t -> Say.t
(** Why nobody signed in to an account: the file has another login there than the one
    that was on the screen. *)

val in_panel : Masc_tui_protocol.Wire_models.t -> Models_store.t -> Models_sentence.t list
(** In what is open over the list: that what was chosen is gone, and why the last key
    changed nothing or why the change was not saved. *)

val joining : Models_store.t -> Models_save.joining -> Models_sentence.t list
(** In the window that waits for an account to be connected. *)
