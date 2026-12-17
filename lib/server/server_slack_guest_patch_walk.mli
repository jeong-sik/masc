(** The walk a patch names for an operator Keeper's Slack guests, as the guest
    inbox runs it (RFC a-patch-cable-runs-a-named-keeper-walk §3.9).

    A patch names it with two cables:
    [keeper:<k>.out.guest_message -> walk:<w>.in.run] and
    [walk:<w>.out.answered -> keeper:<k>.in.guest_reply]. The walk is given
    what the guest walk would be given of the conversation, as one text
    ({!Keeper_slack_guest_walk_parts.event_text}), and its answer is the one
    its review passed. The inbox keeps the message's row, sends the answer and
    stores the exchange, as it does for the guest walk. *)

val find :
  ground:(unit -> (Patchbay_walk_host.ground, string) result)
  -> config:Workspace.config
  -> engine_name:string
  -> (Server_slack_guest_message.patch_walk option, string) result
(** {!Server_slack_guest_message.deps}'s [patch_walk]. The patches are read at
    each call, so an edit holds from the next message on. [ground] is
    {!Patchbay_walk_host.live_ground} in the server. *)
