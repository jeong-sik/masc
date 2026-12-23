(** The newest runtime.toml commit one live setting was taken from. Commits
    can reach the setting out of order, and an older one must not overwrite
    what a newer one said. *)

type t

val create : unit -> t

val admits : t -> Runtime_config_projection.config_commit_order option -> bool
(** [false] for a commit older than the last one admitted. An admitted commit
    becomes the last one; [None], a change that came from no commit, is
    admitted and leaves it. Ask it under the lock that also covers applying
    the change, or an older commit can still be applied last. *)
