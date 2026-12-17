(* The one-time link codes of this server process. *)

(** The store of one-time link codes that the Slack gateway issues to the
    Slack accounts it turns away and the link routes redeem (RFC
    a-keeper-app-links-its-owners-slack-account). Both run in this process,
    so they share this one store; a restart empties it. A test makes its
    own with {!Slack_account.Link_codes.create}. *)
val store : Slack_account.Link_codes.store
