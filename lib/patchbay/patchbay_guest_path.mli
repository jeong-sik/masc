(** The path a Keeper's Slack guests take through the patches (RFC
    a-slack-guest-turn-passes-through-patchbay-jacks §3.1).

    The engine routes no event through the guest jacks. For each guest message
    the host reads the patches and follows the one cable that carries it. *)

type cable = {
  patch : Patchbay_toml.patch_doc;  (** The enabled patch that holds it. *)
  cable : Patchbay_signal.cable;
}

val message_cable :
  keeper_name:string -> Patchbay_toml.scan_result -> cable option
(** The cable out of [keeper:<keeper_name>.out.guest_message]. [None] when no
    enabled patch of the scan has one: the Keeper takes no guest message then.

    A scan holds at most one, and it ends in the same Keeper's
    [in.guest_turn]. {!Patchbay_toml.scan_dir} sets aside a patch whose cables
    break either law, and [checked_guest_messages_reach_their_turn_once] of
    [proofs/patch_walk] proves both for the patches it leaves. *)

val message_event :
  keeper_name:string -> operation_id:string -> Patchbay_signal.trigger_envelope
(** What the passage record calls one guest message. Its id and its subject
    are the operation the message is in the Keeper's chat queue. It names
    neither the guest nor what the guest wrote: both stay in the queue. *)
