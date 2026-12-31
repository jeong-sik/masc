(** Whether the patches let a connector user's message in to a Keeper, and its answer out. *)

(** Why no turn of the Keeper opens on a connector message. *)
type connector_path_shut =
  | Connector_path_not_wired
      (** No patch wires a connector jack of the Keeper. *)
  | Connector_path_unread
      (** The scan could not establish which cables apply. *)
  | Connector_path_off of { patch_id : string }
      (** Only patches that are off wire one, this one first. *)
  | Connector_path_not_vouched of {
      patch_id : string;
      reason : Patchbay_passage.not_delivered;
    }
      (** Ownership, writer selection or the cable's gate withheld this passage. *)

type guest_path = {
  request_patch_id : string;
  request : Patchbay_signal.cable;
  answer : Patchbay_signal.cable;
}

val read_guest_path :
  keeper_name:string -> Patchbay_toml.cable_scan -> (guest_path, connector_path_shut) result
(** Resolve both directions once, rejecting any unreadable cable that may
    affect either. Dynamic gates are evaluated when a message passes. *)

val connector_path_shut :
  keeper_name:string -> Patchbay_toml.patch_doc list -> connector_path_shut option
(** [None] when a connector message opens the Keeper's turn, by the
    [active_patches] of a scan and the accounts as they stand now. *)

val subscribe_connector_paths_changed : (unit -> unit) -> unit -> unit
(** [subscribe_connector_paths_changed changed] calls [changed] after each state of
    the accounts that can move which Keepers have connector users, or what
    {!connector_path_shut} answers for one: a guest let in or out, or a person
    disabled, enabled, deleted, held or no longer held. A change of the patches
    is announced by its save. It returns the removal of the subscription.

    [changed] runs on the writer, under the zone's lock, so it must not block
    or suspend ({!Authz_zone.subscribe}). *)

val followed_cable_withheld :
  config:Workspace.config ->
  keeper_name:string ->
  Patchbay_toml.patch_doc ->
  Patchbay_signal.cable ->
  Patchbay_passage.not_delivered option
(** Why a cable that the host follows itself carries nothing for the Keeper now:
    its patch does not vouch for the Keeper, or the cable's gate is shut or could
    not be read. [None] when it may carry. *)

val follows_connector_message :
  config:Workspace.config -> keeper_name:string ->
  writer:Outside_text_laws.standing -> (bool, connector_path_shut) result
(** [Ok false] alone allows the ordinary route without a checkpoint. *)

val follow_connector_message :
  writer:Outside_text_laws.standing ->
  config:Workspace.config ->
  keeper_name:string ->
  arrived:string list ->
  (unit, connector_path_shut) result
(** Follows the cable out of [keeper:<keeper_name>.out.connector_message] in the
    patches as they stand now ({!Patchbay_connector_path.message_path}).
    The message is already in the Keeper's chat queue and the
    caller opens the turn on it or does not.

    [arrived] is the operations whose messages open this turn. Each adds one
    line to the passage record of the cable, and the line says why when the
    patch does not vouch for the Keeper. A turn that goes on after a wait
    passes none, since its messages went through when it opened. With no cable
    of an enabled patch there is nothing to write a line on. *)

val owner_mention_cable :
  config:Workspace.config -> keeper_name:string -> channel_id:string ->
  (Patchbay_connector_path.owner_mention option, connector_path_shut) result
(** {!Patchbay_connector_path.read_owner_mention} in this workspace's patches.
    The only error is [Connector_path_unread]. *)

val owner_mention_withheld :
  config:Workspace.config -> Patchbay_connector_path.owner_mention ->
  Patchbay_passage.not_delivered option
(** Why the cable's gate stops the post now. [None] when it may pass. *)

val record_owner_mention :
  config:Workspace.config -> keeper_name:string -> channel_id:string ->
  event_id:string -> Patchbay_connector_path.owner_mention ->
  Patchbay_passage.outcome -> unit
(** One line in the cable's passage record. It names the recorded post, and
    neither its writer nor its text. *)

val connector_answer_route :
  config:Workspace.config -> keeper_name:string -> required:bool ->
  writer:Outside_text_laws.standing ->
  (Outside_text_laws.answer_route, connector_path_shut) result
(** Where one answer of the Keeper to [writer] goes, by the patches and the
    accounts as they stand now ({!Patchbay_connector_path.answer_route}).
    [required] says that this writer's answers always need a cable. They pass
    it on any wiring, so nothing is read for them here. Only [Ok Goes_direct]
    lets an answer leave without {!follow_connector_answer}. On [Error _] what
    its cable holds is unknown, and the answer stays. *)

(** Why a channel answer was withheld. *)
type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
      (** No cable carries it, so no passage line was written. *)
  | Connector_answer_stays of {
      patch_id : string;
      why : (Patchbay_passage.not_delivered, float) Patch_walk_laws.held_answer;
    }  (** The cable of this patch did not release it. *)

val follow_connector_answer :
  writer:Outside_text_laws.standing ->
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  operation_id:string ->
  event:string ->
  draft:string ->
  access:(unit -> Patch_walk_laws.writer_access) ->
  (unit, connector_answer_held) result
(** Follows the cable out of [keeper:<keeper_name>.out.connector_answer] for one
    answer of the turn [operation_id], in the patches as they stand when the
    answer comes (§3.5). [Ok ()] is the only leave to send it, and nothing is
    sent here.

    This reads and records; {!Patch_walk_laws.release} decides. When the cable
    names a walk, {!Patchbay_walk_host.connector_answer} asks it about [draft],
    the answer to [event], in the caller's fiber, and the patches are read
    again after it. [access] says whether whoever wrote may hear the Keeper. It
    is asked before a review, which would be for nothing otherwise, and last,
    because it can change meanwhile.

    The passage record of the cable gets one line once that is settled, with
    the reason and nothing of the answer. An absent or disabled path has no active cable to record. A review that is
    cancelled leaves no line: the turn was stopped, and its answer is no
    longer to go. *)
