(** The path a Keeper's connector users take through the patches.
    See [config/patch-templates/connector-path.toml] for the two cables.

    The engine routes no event through the connector jacks. For each connector message,
    and for each answer to one, the host reads the patches and follows the one
    cable that carries it. *)

type path =
  | Carried of {
      patch : Patchbay_toml.patch_doc;  (** The enabled patch that holds it. *)
      cable : Patchbay_signal.cable;
    }
  | Filtered of Patchbay_toml.patch_doc
      (** No cable took this writer. Name a patch for the operator without
          assigning the request or a passage record to an unrelated cable. *)
  | Turned_off of Patchbay_toml.patch_doc
      (** No enabled cable serves this writer. A matching disabled patch,
          or an unfinished path that is off, explains the absence. *)
  | Not_wired  (** No patch wires one. *)

val message_path :
  keeper_name:string -> writer:Outside_text_laws.standing -> Patchbay_toml.patch_doc list -> path
(** The cable out of [keeper:<keeper_name>.out.connector_message] in the
    [active_patches] of a scan. Each enabled connector path links a request
    and its answer to one Keeper.

    At most one enabled cable selects this writer. [Filtered] distinguishes
    a filtered request on existing wiring from a Keeper with no wiring. *)

val answer_path :
  keeper_name:string -> writer:Outside_text_laws.standing -> Patchbay_toml.patch_doc list -> path
(** The cable out of [keeper:<keeper_name>.out.connector_answer], as
    {!message_path} reads the one before the turn. The enabled patches of a
    scan hold at most one for this writer, and it ends in the same Keeper's
    [in.connector_reply]. {!answer_route} says
    whether an answer waits for it. *)

val read :
  scan:Patchbay_toml.cable_scan -> keeper_name:string -> writer:Outside_text_laws.standing ->
  [ `Message | `Answer ] -> (path, Patchbay_toml.cable_read_error) result
(** [Error _] if the scan cannot rule out a refused cable for this
    Keeper, direction and writer. [Ok Not_wired] is a known absence. *)

val choose :
  required:bool -> writer:Outside_text_laws.standing -> path ->
  Outside_text_laws.connector_choice
(** A filter selects the writers this cable governs. It cannot admit a writer.
    A turn that needs a cable stops if none matches. Other writers keep their
    ordinary routes when a patch does not select them. *)

type owner_mention = {
  patch : Patchbay_toml.patch_doc;  (** The enabled patch that holds it. *)
  cable : Patchbay_signal.cable;
  channels : string Connector_laws.channel_choice;
}

val read_owner_mention :
  config_root:string -> keeper_name:string -> channel_id:string ->
  (owner_mention option, unit) result
(** The first cable out of [keeper:<keeper_name>.out.owner_mention] that takes
    posts of [channel_id] (RFC
    a-cable-brings-the-posts-that-call-the-owner D2). [Ok None] is a known
    absence. [Error ()] if the scan cannot rule out a refused cable for this
    Keeper and channel. *)

val answer_route :
  required:bool -> writer:Outside_text_laws.standing ->
  authorized:(Patchbay_toml.patch_doc -> bool) -> path ->
  Outside_text_laws.answer_route
(** Where one answer to [writer] goes, by the {!answer_path} just read
    ({!Outside_text_laws.answer_route_of}). [required] says that this writer's
    answers always need a cable, and [authorized] whether a patch may speak for
    the Keeper now. *)

val answer_reviewer :
  Patchbay_toml.patch_doc ->
  Patchbay_signal.cable ->
  (Patchbay_walks.reviewer, Patchbay_first_class.slug) result
(** Who reviews the answers a cable of {!answer_path} carries: the walk of the
    same patch its [review] line names, or no one when the line is empty.
    [Error id] when the patch declares no walk [id]. The laws refuse such a
    patch, so a scan leaves none; a caller given one sends nothing. *)

val message_event :
  writer:Outside_text_laws.standing ->
  keeper_name:string -> operation_id:string -> Patchbay_signal.trigger_envelope
(** What the passage record calls one connector message. Its id and its subject
    are the operation the message is in the Keeper's chat queue. It names
    the writer's category. Identity and text stay in the queue. *)

val owner_mention_event :
  keeper_name:string -> channel_id:string -> event_id:string ->
  Patchbay_signal.trigger_envelope
(** What the record calls one post that called the owner. Its id and its
    subject are the recorded post's. It names the channel and neither the
    writer nor the text. *)

val answer_event :
  writer:Outside_text_laws.standing ->
  keeper_name:string -> operation_id:string -> Patchbay_signal.trigger_envelope
(** What the record calls one answer of the turn that ran the operation, named
    as its message is. A turn that no message opened gives its own id. It holds
    nothing of the answer. *)
