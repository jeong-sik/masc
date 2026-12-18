(** Where a Keeper meets Slack now, for the guest card of its owner
    ({!Slack_guest_routes.reach}).

    A Keeper is reached in its own Slack app's workspace, and may name every
    channel that app's bot is in ({!Keeper_slack_channel_names}). The
    server-wide connector name store is the operator's and is not read
    here. *)

val of_keeper : Authz_types.Engine_name.t -> Slack_guest_routes.reach
(** [Not_reached] when the Keeper's own app is missing, still opening or
    closed. [Unreadable] when a workspace or channel id Slack gave does not
    parse; why is logged, not answered. *)
