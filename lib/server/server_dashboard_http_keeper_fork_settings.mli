(** Read and change one Keeper's entry in [keeper-forks.toml] for operator
    administrators. The server fills [keeper_id] with the Keeper's current
    identity, so a save also re-binds an entry left by a replaced Keeper. *)

val route : string -> string option
(** [/api/v1/keepers/<name>/forks/settings] *)

val handle_get : Mcp_server.server_state -> keeper:string -> Http_reqd.t -> unit
(** The entry, the file's [sha256], the [workspace] it was read in, and
    [rooms]: where people spoke to the Keeper, as candidates for its Slack
    and Discord tables. *)

val handle_post :
  Mcp_server.server_state -> actor:string -> keeper:string -> Http_reqd.t -> string -> unit
(** Body: [{"expected_workspace": <workspace from the read>,
    "expected_sha256": <sha256 from the read>, "settings": null |
    {"slots", "slack", "discord", "panels"}}]. [null] removes the entry.
    A save in another workspace than the read is refused with 409. *)
