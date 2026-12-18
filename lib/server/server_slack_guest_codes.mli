(* The one-time guest codes of this server process. *)

(** The store of one-time guest codes that the Slack guest routes issue to
    the people who may change a Keeper's Slack guests and the Slack gateway
    redeems from the direct messages of Keeper apps (user decision
    2026-12-18). Both run in this process, so they share this one store; a
    restart empties it. A test of the routes alone makes its own with
    {!Slack_guest_codes.create}. *)
val store : Slack_guest_codes.store
