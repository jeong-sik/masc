(** The path a Keeper's Slack guests take through the patches (RFC
    a-slack-guest-turn-passes-through-patchbay-jacks §3.1).

    The engine routes no event through the guest jacks. For each guest message,
    and for each answer to one, the host reads the patches and follows the one
    cable that carries it. *)

type path =
  | Carried of {
      patch : Patchbay_toml.patch_doc;  (** The enabled patch that holds it. *)
      cable : Patchbay_signal.cable;
    }
  | Turned_off of Patchbay_toml.patch_doc
      (** Only patches that are off wire a guest jack of the Keeper
          ({!Patchbay_toml.guest_path_keepers}). The first of them. *)
  | Not_wired  (** No patch wires one. *)

val message_path : keeper_name:string -> Patchbay_toml.patch_doc list -> path
(** The cable out of [keeper:<keeper_name>.out.guest_message] in the
    [active_patches] of a scan. The Keeper takes no guest message unless an
    enabled one has it.

    The enabled patches of a scan hold at most one, and it ends in the same
    Keeper's [in.guest_turn]. {!Patchbay_toml.scan_dir} sets aside a patch
    whose cables break either law, and
    [checked_guest_messages_reach_their_turn_once] of [proofs/patch_walk]
    proves both for the patches it leaves. *)

val answer_path : keeper_name:string -> Patchbay_toml.patch_doc list -> path
(** The cable out of [keeper:<keeper_name>.out.guest_answer], as
    {!message_path} reads the one before the turn. The enabled patches of a
    scan hold at most one, and it ends in the same Keeper's [in.guest_reply]
    ([checked_guest_answers_reach_their_reply_once]). Without one the Keeper
    answers no guest. *)

val answer_reviewer :
  Patchbay_toml.patch_doc ->
  Patchbay_signal.cable ->
  (Patchbay_walks.reviewer, Patchbay_first_class.slug) result
(** Who reviews the answers a cable of {!answer_path} carries: the walk of the
    same patch its [review] line names, or no one when the line is empty.
    [Error id] when the patch declares no walk [id]. The laws refuse such a
    patch, so a scan leaves none; a caller given one sends nothing. *)

val message_event :
  keeper_name:string -> operation_id:string -> Patchbay_signal.trigger_envelope
(** What the passage record calls one guest message. Its id and its subject
    are the operation the message is in the Keeper's chat queue. It names
    neither the guest nor what the guest wrote: both stay in the queue. *)

val answer_event :
  keeper_name:string -> operation_id:string -> Patchbay_signal.trigger_envelope
(** What the record calls the answer of the turn that ran the operation, named
    as its message is. It holds nothing of the answer. *)
