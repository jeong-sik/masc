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
    patches as they stand now ({!Patchbay_connector_path.message_path}; RFC
    connector-requests-and-human-approval §3.3). The engine routes
    nothing here: the message is in the Keeper's chat queue already, and the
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

(** Why an answer did not pass its cable. *)
type connector_answer_refusal =
  | Review_blocked of Patch_walk_laws.block_reason
      (** The walk the cable names read the answer and blocked it. *)
  | Review_failed of Patch_walk_laws.failure
      (** That walk gave no verdict on it, or could not run. *)
  | Connector_review_changed
  | Connector_not_receiving
      (** Whoever wrote is no longer let in to the Keeper. *)
  | Connector_standing_unread
      (** Whether they are still let in could not be read. *)

(** Why a channel answer was withheld. *)
type connector_answer_held =
  | Connector_answer_path_shut of connector_path_shut
  | Connector_answer_refused of connector_answer_refusal

(** Whether whoever wrote may hear the Keeper, as one read of the accounts
    says for the moment it is made. *)
type connector_standing =
  | Connector_let_in
  | Connector_let_out
  | Connector_unread

val guards_connector_answer :
  config:Workspace.config -> keeper_name:string ->
  writer:Outside_text_laws.standing -> (bool, connector_path_shut) result
(** A selected answer with a gate or review holds previews from the start.
    [Error _] holds the answer and denies release. *)

val follow_connector_answer :
  writer:Outside_text_laws.standing ->
  ground:(unit -> (Patchbay_walk_host.ground, string) result) ->
  config:Workspace.config ->
  keeper_name:string ->
  operation_id:string ->
  event:string ->
  draft:string ->
  standing:(unit -> connector_standing) ->
  (unit, connector_answer_held) result
(** Follows the cable out of [keeper:<keeper_name>.out.connector_answer] for the
    answer of the turn that ran [operation_id], in the patches as they stand
    when the answer comes (§3.5). [Ok ()] is the only leave to send it, and
    nothing is sent here.

    When the cable names a walk, {!Patchbay_walk_host.connector_answer} asks it
    about [draft], the answer to [event], in the caller's fiber. [standing] is
    asked last, right before [Ok ()], because the writer's access can change
    meanwhile, and only [Connector_let_in] lets the answer go. The path, gate and
    reviewer are checked again after a review.

    The passage record of the cable gets one line once that is settled, with
    the reason and nothing of the answer. An absent or disabled path has no active cable to record. A review that is
    cancelled leaves no line: the turn was stopped, and its answer is no
    longer to go. *)
