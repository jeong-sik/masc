(** Where a Keeper meets Slack now, for the guest card of its owner
    ({!Slack_guest_routes.reach}).

    A Keeper with its own Slack app is reached in that app's workspace, and
    may name every channel that app's bot is in. A Keeper the shared app
    reaches through binding rows is reached in the shared app's workspace,
    and may name only its own channels: those bound to it and those the
    shared app passed it a message from ({!Keeper_slack_channel_names}).
    The server-wide connector name store is the operator's and is not read
    here. *)

val of_keeper : Authz_types.Engine_name.t -> Slack_guest_routes.reach
(** [Not_reached] when no app reaches the Keeper now: its own app is still
    opening or closed, no channel or direct-messages row names it, or the
    shared app has not learned its workspace. [Unreadable] when the binding
    store cannot be read, or when a workspace or channel id Slack gave does
    not parse; why is logged, not answered. *)
