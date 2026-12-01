(** A published artifact as the shared routes show it (RFC
    accounts-read-a-running-installation 3.3).

    A [t] exists only for an artifact the operator chose and holds the columns
    of its latest revision: earlier revisions, the task and goal links, the
    share state and the preview of the body cannot reach a response. *)

type t

val selected : Share_config.t -> id:string -> bool
(** The one decision about an artifact: [id] is in
    {!Share_config.artifacts}. *)

val of_latest : Share_config.t -> id:string -> Published_artifact.revision -> t option
(** [Some] exactly when {!selected}. [revision] is the latest one of the
    artifact [id]. *)

val id : t -> string
val revision : t -> int
val created_at : t -> string

val to_yojson : t -> Yojson.Safe.t
(** The artifact object of the published-artifact routes: [id], [url] (the
    dashboard path), [revision], [title], [summary], [format], [author],
    [created_at] and [body] with the SHA-256, byte count and MIME type of the content.
    [task_id] and [goal_id] are always [null]: the screens ask for them. *)
