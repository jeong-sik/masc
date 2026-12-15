(** One Slack guest walk (RFC a-keeper-answers-its-slack-guests §3.3, §3.5):
    a Keeper answers one guest message on a base path made for this walk
    alone, under a throwaway name, with no tools, and then everything the walk
    made is removed.

    It reads the conversation's recent exchanges and writes nothing the host
    Keeper keeps: not the inbox, not Slack, not the conversation. The inbox
    runner that calls it does those. *)

(** The walk's answer: the visible text of its final response, never blank. *)
type answer = private string

(** How the runtime refused the walk before it ran. *)
type refusal =
  | Native_tools_cannot_be_disabled of { runtime_id : string }
      (** The runtime cannot run without its own tools ([Native_none]), as
          Codex cannot. *)
  | Guest_sessions_in_server_home
      (** The runtime's client saves its sessions in the masc server's own
          home, where the guest's words would stay after the walk: Kimi Code
          and Mistral Vibe
          ({!Keeper_official_client_session_refusal.Guest_sessions_in_server_home}).
          The turn driver decides it from the runtime's ACP driver, before
          the client starts. *)
  | Account_refused of Keeper_account_refusal.t
      (** Account access refused the walk: among them a person's Keeper on a
          runtime another person lent its owner ([Runtime_lent]). Never
          [Authorization_zone_uncertain] or [Authorization_not_bootstrapped]:
          those are {!Account_undecided}. *)

(** Why the account check could not decide the walk yet. *)
type account_undecided =
  | Zone_uncertain
      (** [Authorization_zone_uncertain]: the authorization zone could not be
          read. *)
  | Log_not_bootstrapped
      (** [Authorization_not_bootstrapped]: the authorization log is not
          bootstrapped yet. *)

(** Why the walk gave no answer. *)
type failure =
  | Walk_base_refused of string
      (** {!Keeper_slack_guest_walk_parts.guest_walk_base} refused the
          Keeper name or the walk id. Nothing was made. *)
  | Walk_base_unmade of
      { path : string
      ; detail : string
      }
      (** The walk base or a folder above it could not be made, or the walk
          base already exists: a walk id is used once. Or the base made could
          not be resolved ({!Walk_base_unresolved}). *)
  | Guest_prompt_unavailable of string
      (** {!Keeper_slack_guest_walk_parts.load_guest_prompt} refused. *)
  | Conversation_unreadable of Keeper_slack_guest_conversation.error
  | Size_refused of Agent_core.Error.t
      (** The provider refused the input as too large
          ({!Keeper_context_overflow.is_size_refusal}). A sessionless input is
          not shrunk, so the same conversation is refused again. *)
  | Runtime_refused of refusal
  | Account_busy of { account_id : string }
      (** Another turn held the account's call slot past the admission wait.
          The message can be tried again. *)
  | Account_undecided of account_undecided
      (** The account check could not decide, so the walk was neither
          allowed nor refused. The next layer writes the message back as
          released, as for {!Account_busy}, and does not answer the guest
          with a refusal. *)
  | Blank_answer
      (** The walk finished, but its final response had no visible text. *)
  | Walk_failed of Agent_core.Error.t
      (** Any other error of {!Keeper_turn_driver.run_named}. *)

(** What the ACP hosts started under the throwaway name may have left
    ({!Keeper_acp_runtime.evict_keeper}): every one of them, whether the
    eviction closed it or the walk's turn did. *)
type eviction_failure = Keeper_isolated_walk.eviction_failure =
  | Close_raised of string  (** Closing the host raised this. *)
  | Child_not_reaped
      (** A host has not ended: its child was not reaped within the ACP
          client's reap grace, and it may still write in its folders. The
          wait also covers removing the host's folders, so a removal slower
          than the time left after the reap is reported here too. A host
          that ends after this and leaves a folder keeps that record under
          the throwaway name until the server stops, as no later eviction
          asks for that name. *)
  | Host_folders_left of Runtime_acp_client.folder_left * Runtime_acp_client.folder_left list
      (** Every host ended, but these folders made for one of them (its
          working folder, [--gemini-dir] or [HOME] in [TMPDIR]) stayed. *)

(** What the clean-up after a walk left. Each step runs only when the one
    before it finished, and whatever it left stays for {!sweep_leftovers}. *)
type cleanup_failure = Keeper_isolated_walk.cleanup_failure =
  | Walk_base_unresolved of Keeper_slack_guest_walk_parts.removal_error
      (** {!Keeper_slack_guest_walk_parts.resolve_walk_base} refused the walk
          base: it is gone, a link, or not a directory of the current user.
          Its path may now name another base's folders, so nothing is
          removed. *)
  | Eviction_failed of eviction_failure
      (** The throwaway name's ACP host's child may still run and write, so
          the config folders and the walk base are left. *)
  | Config_folders_left of
      Keeper_slack_guest_walk_parts.removal_error
      * Keeper_slack_guest_walk_parts.removal_error list
      (** {!Keeper_slack_guest_walk_parts.remove_config_folders} left these.
          The walk base is left too: its path is what names those folders. *)
  | Walk_base_left of
      { path : string
      ; detail : string
      }
      (** The config folders are gone, but the walk base is not. *)

val cleanup_failure_to_string : cleanup_failure -> string
val failure_to_string : failure -> string

type outcome =
  { result : (answer, failure) result
  ; stopped_at : Keeper_slack_guest_conversation.bad_row option
        (** The unreadable row that ended the read of the conversation
            ({!Keeper_slack_guest_conversation.recent}). Rows older than it
            were not given to the walk. [None] when the read did not stop at
            one or did not happen. *)
  ; cleanup : (unit, cleanup_failure) result
        (** [Ok ()] when every ACP host started under the throwaway name has
            ended with its own folders removed, and the walk base's config
            folders in [config_dir] and the walk base are gone. A folder a
            Claude Code child made outside these is not checked. *)
  }

(** Runs one walk of [guest]'s message in the conversation [key] as the host
    Keeper [host].

    - The walk base is {!Keeper_slack_guest_walk_parts.guest_walk_base} of
      [key]'s engine name and [walk_id] under [base_path], made [0o700]. A
      base that already exists is refused rather than shared. Its canonical
      path is read once, right after it is made
      ({!Keeper_slack_guest_walk_parts.resolve_walk_base}), and the clean-up
      uses that path.
    - The walk runs {!Keeper_turn_driver.run_named} on [runtime_id] with walk
      owner [Guest_walk host], input [Sessionless Slack_guest], the walk
      base as its base path,
      {!Keeper_slack_guest_walk_parts.throwaway_keeper_name} of the walk base
      as its name, [Native_none], no tools, the guest prompt after [persona]
      (the host Keeper's instructions) as its system prompt, the recent
      exchanges bounded by [[slack_guests] history_exchanges] and
      [history_bytes] as its first messages, and the guest's text as its
      goal. The walk's switch is its own; it ends before the clean-up.
    - Then, on every path out of the walk, including an exception and
      cancellation: the throwaway name is evicted from the ACP pool, the
      config folders of the walk base in [config_dir] are removed
      ({!Keeper_slack_guest_walk_parts.remove_config_folders}), and the walk
      base is removed. The clean-up is not cancelled. On an exception its
      failure, or an exception it raised, is logged, and the walk's own
      exception is raised again with its backtrace.

    [config_dir] is the one the lanes make official-client folders in
    ({!Env_config_core.masc_config_dir_opt}).

    Eviction closes the throwaway name's ACP host, waits for its child to be
    reaped (only up to the ACP client's reap grace), and reads how every ACP
    host started under the name ended, including one the walk's turn closed
    itself. A host that has not ended is [Eviction_failed Child_not_reaped];
    a folder made for a host that stayed is [Eviction_failed
    Host_folders_left]. Either way the config folders and the walk base
    stay for {!sweep_leftovers}.

    A Claude Code child runs on a switch its lane opens inside
    {!Keeper_turn_driver.run_named}. The lane's own stop may leave before the
    child exits: when cancelled it only sends TERM, and it stops waiting a
    grace after KILL. That switch does not end until the process manager has
    signalled the child's process group and waited for the child, so the
    child is reaped when run_named returns unless that wait itself raised.
    The clean-up does not check for it. *)
val run
  :  base_path:string
  -> config_dir:string option
  -> host:Keeper_turn_driver.guest_host
  -> runtime_id:string
  -> persona:string
  -> key:Keeper_slack_guest_conversation.key
  -> guest:Keeper_slack_guest_conversation.turn
  -> walk_id:string
  -> outcome

(** What {!sweep_leftovers} could not remove. *)
type sweep_error =
  | Walk_bases_unlisted of string
      (** {!Keeper_slack_guest_walk_parts.leftover_walk_bases} refused. *)
  | Leftover_left of
      { walk_base : string
      ; failure : cleanup_failure
      }

val sweep_error_to_string : sweep_error -> string

(** Removes every walk base {!Keeper_slack_guest_walk_parts.leftover_walk_bases}
    finds for [keeper_name] under [base_path], each after its config folders
    in [config_dir], as {!run} does after a walk. A walk that is still
    running would lose its base, so call it before any walk of that Keeper
    starts: at server start, before the inbox is read. Nothing is evicted;
    the hosts of a walk the server stopped are gone with it. It goes on past
    a base it cannot remove and returns every failure, oldest first. *)
val sweep_leftovers
  :  base_path:string
  -> keeper_name:string
  -> config_dir:string option
  -> (unit, sweep_error * sweep_error list) result

module For_testing : sig
  (** The clean-up {!run} does after a walk, with [evict] in place of
      evicting the throwaway name from the ACP pool. *)
  val clean_up
    :  evict:(unit -> Runtime_acp_client.close_outcome)
    -> config_dir:string option
    -> Keeper_slack_guest_walk_parts.resolved_walk_base
    -> (unit, cleanup_failure) result

  (** What {!run} reports for an error of {!Keeper_turn_driver.run_named}. *)
  val failure_of_error : Agent_core.Error.t -> failure
end
