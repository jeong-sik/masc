(** Read the newest conversation request and its own terminal row.
    No message content, surface coordinates or error details leave the reader. *)
val read : base_dir:string -> keeper_name:string -> Keeper_status_runtime.reply_observation
