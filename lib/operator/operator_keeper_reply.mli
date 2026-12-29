(** Read the newest conversation request and its own terminal row.
    No message content, surface coordinates or error details leave the reader. *)
type scope = Overview | Probe
val read : scope:scope -> base_dir:string -> keeper_name:string -> Keeper_status_runtime.reply_observation
(** An overview follows the direct pair through at most one further history
    page. A probe may read to the beginning. *)
