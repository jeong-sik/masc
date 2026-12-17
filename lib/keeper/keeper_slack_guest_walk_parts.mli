(** The parts a Slack guest walk needs that are not the walk itself (RFC
    a-keeper-answers-its-slack-guests §3.3, §3.5): the name it runs under,
    its system prompt and first messages, the Keeper it borrows, and where
    its throwaway base path lies. *)

(** The guidance of {!Prompt_names.keeper_slack_guest}. Only
    {!load_guest_prompt} makes one, so it is never blank. *)
type guest_prompt = private string

(** Renders {!Prompt_names.keeper_slack_guest} from the prompt registry, with
    the operator's override if there is one. [Error] when the prompt is
    missing or blank. *)
val load_guest_prompt : unit -> (guest_prompt, string) result

(** [persona] (the host Keeper's
    {!Keeper_unified_prompt.effective_instructions}) between [<persona>] and
    [</persona>], a blank line, and the guest prompt last, which says it wins
    where the two differ. A blank [persona] leaves the guest prompt alone, so
    the result is never blank (#33165). *)
val system_prompt : guest_prompt:guest_prompt -> persona:string -> string

(** Each exchange as a user message with the guest's text, then an assistant
    message with the Keeper's answer, text only, oldest first: the
    conversation a walk starts from. *)
val initial_messages
  :  Keeper_slack_guest_conversation.exchange list
  -> Agent_core.Types.message list

(** What a walk a patch names is given of a guest's message (RFC
    a-patch-cable-runs-a-named-keeper-walk §3.9): the message between
    [<guest_message>] tags, after the [earlier] exchanges of the same
    conversation, oldest first, between [<earlier_messages>] tags, each as a
    [<guest>] text and the [<you>] text that answered it. A conversation with
    no earlier exchange has only the message. Every text is escaped
    ({!String_util.escape_xml}), so no text a guest writes ends a tag. *)
val event_text
  :  earlier:Keeper_slack_guest_conversation.exchange list
  -> Keeper_slack_guest_conversation.turn
  -> string

(** The person's Keeper that answers as [engine_name], by its owner and id
    ({!Runtime_account_access.person_keeper_of_engine_name}), so the engine
    name a walk carries is the one recorded for that owner and Keeper. *)
val person_host
  :  engine_name:string
  -> (Keeper_turn_driver.guest_host, Runtime_account_access.refusal) result

(** The operator's Keeper of the TOML named [keeper_name]. *)
val operator_host : keeper_name:string -> Keeper_turn_driver.guest_host

(** The base path one guest walk runs on,
    [<guests dir of the Keeper>/walks/<walk id>]
    ({!Keeper_slack_guest_conversation.guests_dir}). Only {!guest_walk_base}
    and {!leftover_walk_bases} make one, so {!remove_config_folders} never
    reaches the folders of a Keeper's own base path. *)
type walk_base = Keeper_isolated_walk.walk_base

(** The base of walk [walk_id] of [keeper_name]. Every walk's base lies in
    one folder, so a start-up sweep finds what a walk the server stopped left
    behind. [Error] when [keeper_name] is not a Keeper name or [walk_id] not
    a portable name, so the path stays in that folder. Nothing is created. *)
val guest_walk_base
  :  base_path:string
  -> keeper_name:string
  -> walk_id:string
  -> (walk_base, string) result

(** ["slack-guest-"] and the first 16 hex digits of the SHA-256 of
    [walk_base]: the name a guest walk runs under. It is not the host
    Keeper's name, so the walk takes neither the Keeper's official-client
    session nor its ACP pool slot. A walk makes its base new, so two walks
    that run at once have two bases and two names, even of one conversation
    or of one walk id under two Keepers: the ACP pool evicts by name, and
    one walk's clean-up never closes another walk's host. It passes
    {!Keeper_id.Keeper_name.of_string} and
    {!Safe_identifier.is_portable_name}. *)
val throwaway_keeper_name : walk_base -> string

(** The directories under [<guests dir of keeper_name>/walks], by [lstat],
    sorted: the bases of walks that did not remove theirs. A missing folder
    has none. A symbolic link or file there is no base. [Error] when
    [keeper_name] is not a Keeper name or the folder cannot be read. *)
val leftover_walk_bases
  :  base_path:string
  -> keeper_name:string
  -> (walk_base list, string) result

(** Why {!resolve_walk_base} refused a base or {!remove_config_folders}
    left something. Each names its path. *)
type removal_error = Keeper_isolated_walk.removal_error =
  | Config_dir_refused of string
      (** {!Keeper_native_cwd.base_folder} refused the config directory; the
          reason names it. *)
  | Not_an_owned_directory of string
      (** The walk base, [<config_dir>/official-clients], or the walk's
          folder in it is a symbolic link, a file, or another user's.
          Nothing under it is touched. *)
  | Io_failed of
      { path : string
      ; detail : string
      }
      (** A call on [path] failed: resolving the walk base, reading a
          folder, or removing an entry. *)

val removal_error_to_string : removal_error -> string

(** A walk base and its canonical path, read once. *)
type resolved_walk_base = Keeper_isolated_walk.resolved_walk_base

(** Reads the canonical path of [walk_base], which must be a directory of the
    current user and not a link: a link there could name another base path's
    folders. A missing base is [Io_failed] on its path. A walk resolves its
    base right after making it, before anything runs there, so its clean-up
    removes the folders named by the path its hosts ran on, even if a folder
    above the base is later moved or replaced by a link. *)
val resolve_walk_base : walk_base -> (resolved_walk_base, removal_error) result

val resolved_walk_base : resolved_walk_base -> walk_base

(** The canonical path {!resolve_walk_base} read. A walk runs on it and its
    clean-up removes it, so both name the one directory whose path names the
    config folders, even if a folder above the base becomes a link. *)
val canonical_walk_base : resolved_walk_base -> string

(** Removes [<config_dir>/official-clients/<sha256 of the canonical walk base>]
    ({!Keeper_native_cwd.base_folder}) and everything in it: the
    official-client workspaces and the Codex and Muse homes made for the
    walk. Every walk has its own base, so all of that folder is the walk's,
    whatever name the walk ran under, and a base from {!leftover_walk_bases}
    needs no name. A host tree a sandbox mounts lies under the walk base, not
    here. The canonical path is the one {!resolve_walk_base} read, so the
    walk base itself is not read again.

    Call it after the walk's hosts are evicted and their child processes have
    exited, so nothing writes there any more. It removes by [lstat]: a
    symbolic link is unlinked and never followed, so the operator's sign-in a
    Muse home links to stays. [<config_dir>/official-clients] and the walk's
    folder must each be a directory of the current user, or nothing is
    removed. A writer that swaps a checked directory for a link while this
    runs is outside what it can rule out: OCaml's [Unix] has no [unlinkat].

    It goes on past a failure and returns every failure, oldest first. A
    folder is left only when something in it was, so a failure is told once.
    [None], a config directory inside the walk base, and a missing folder
    remove nothing. *)
val remove_config_folders
  :  config_dir:string option
  -> resolved_walk_base
  -> (unit, removal_error * removal_error list) result
