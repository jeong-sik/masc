(** One repository of the list, as the settings file holds it
    (RFC a-servers-settings-move-in-one-file, 3).

    The id is the document's name. What only means something on one server, the
    default branch its checkout names, the state of the last sync and the times,
    is not in the text. *)

val to_text : base_path:string -> Repo_manager_types.repository -> string
(** A checkout below [base_path] is written relative to it, which is how
    {!Repo_store.local_path} reads it back, so it means the same folder on a
    server whose base path is another. *)

val of_text : id:string -> string -> (Repo_manager_types.repository, string) result
(** Every field of {!to_text} and no other. The state is that of a repository
    that was just added. *)
