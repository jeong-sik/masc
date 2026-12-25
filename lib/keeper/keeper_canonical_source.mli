(** The canonical source a framed official client's vendor session is settled
    against: the Keeper's history and System. The session store keeps it as a
    [Canonical_source_guard], and a later turn resumes the session only when
    its own source is the same
    ({!Keeper_official_client_session_store.reconcile_context}).

    The stored history is in it as the chain the turn's read proved, not as
    its messages, so naming the source costs what comes after the stored
    history and not what the history holds. A turn that read the whole
    history and one that read a tail of it name the same source. *)

type t =
  { message_count : int
      (** The stored messages and the ones after them that the digest covers. *)
  ; sha256 : Agent_core_sha256.t
      (** Of the System, the chain over those messages and [guard_rest]. It is
          part of the stored session's format. *)
  }

(** The source of a turn: the stored history its front names, the messages
    its checkpoint holds after that, then [nudges], the user messages its
    hooks added.

    Of the messages after the stored history, the carried context
    ({!Keeper_official_client_host.is_carried_on_resume}) and the bridged
    official-client turns
    ({!Keeper_turn_bridge.bridged_turn_ref_of_message}) are left out: a
    resumed session holds them or is sent them.

    [initial_messages], the list the turn hands its client, is read only when
    [history_front] names no stored history. Otherwise it is a view of the
    same messages, with images a client does not take left out or an
    interrupted call closed, and another view is not another source.

    Every message after the stored history is encoded, which is the whole
    list when the read proved nothing. A turn that goes on from such a list
    names another source than the next turn, which reads the same history
    with its proof: that next turn opens the vendor session afresh, once. The
    work is one job of the domain pool. *)
val of_turn :
  history_front:Keeper_turn_history.front ->
  system_guard:Keeper_official_client_host.canonical_system_guard ->
  initial_messages:Agent_core.Types.message list ->
  nudges:Agent_core.Types.message list ->
  t
