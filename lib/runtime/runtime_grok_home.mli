(** The files MASC writes into the empty [HOME] it gives a Grok Build host.

    Grok Build 1.0.92 runs its read-only tools without asking: [read_file],
    [list_dir], [grep], read-only shell commands such as [cat], [todo_write]
    and [search_tool]. On 2026-11-30 a host started with an empty [HOME] read
    a file outside its working directory and answered with its content, with
    no permission request. The host reads Claude-compatible permission rules
    from [$HOME/.claude/settings.json], and an [ask] rule [*] makes it ask
    before every tool call, including those read-only ones. MASC then decides
    each call with the Keeper's permission policy.

    Grok's web search runs on xAI's side and asks nothing. The host's
    [config.toml] removes it unless the Keeper's posture is [full]: with it
    removed, a turn told to search answered that it had no search tool.

    Answering a permission request with a refusal ends the whole turn
    ([stopReason: "cancelled"]), so a [none] Keeper whose model tried
    [read_file] lost the turn and the MCP call it had planned after it. The
    agent profile therefore lists the tools the host offers the model for what
    it is started for ({!allowed_tools}). Measured on grok 1.0.92 (2026-12-01)
    with the same prompt: without the list the read was refused and the turn
    ended [cancelled]; with the [none] list the model said it had no file or
    shell tool, called the MCP tool through [use_tool] and ended [end_turn].
    With the [read] list it searched with [grep], read the file, said it could
    not list the folder or run a command, and ended [end_turn]. A name the
    host does not know makes it ignore the whole list and keep every tool (its
    log: "tools allowlist had unmappable entries; keeping full grok toolset");
    the [ask] rule [*] still holds then, and a refused call ends the turn as
    before.

    Grok reads a bundled skill file before it draws ([imagine/SKILL.md]), and
    a refused call ends the whole turn ([stopReason: "cancelled"]). The agent
    profile turns skill discovery off, so in an image run, whose profile
    offers [image_gen] alone, the host calls it without that read. With the
    profile a one-word turn took 13,429 input tokens against 16,568 without
    it: the skill list is gone and the default system prompt stays.

    The host's Grok home holds Grok's own configuration: [config.toml] with
    its [[ui] permission_mode], permission rules, hooks, MCP servers and
    per-model keys, and the approvals a person saved. On 2026-11-30, with
    [[ui] permission_mode = "always-approve"] in that [config.toml], the host
    read a file outside its working directory with no permission request,
    though the [ask] rule [*] applied and MASC had set mode [default]. So
    the host's Grok home is {!grok_home_directory} inside this [HOME], not
    the operator's; only the sign-in file is shared
    ({!Runtime_acp_host_command.grok_home_environment}, [GROK_AUTH_PATH]). *)

val grok_home_directory : string
(** [.grok], directly under the host's [HOME]: the host's [GROK_HOME]. *)

val settings_relative_path : string
(** [.claude/settings.json], under the host's [HOME]. *)

val settings : string
(** The permission rules: [{"permissions": {"ask": ["*"]}}]. *)

val agent_profile_file : string
(** [masc-agent.md], directly under the host's [HOME]. *)

val config_relative_path : string
(** [.grok/config.toml], under the host's [HOME]. *)

(** A host tool a restricted posture keeps. *)
type host_tool =
  | Search_tool  (** Searches the session's MCP tools. *)
  | Use_tool  (** Calls an MCP tool as [<server>__<tool>]. *)
  | Todo_write  (** The session's plan list. *)
  | Read_file  (** Reads a file; the host's permission kind is [read]. *)
  | Grep  (** Searches file contents; the host's permission kind is [search]. *)
  | Image_gen  (** Draws a picture and saves it in the host's session folder. *)

val host_tool_name : host_tool -> string
(** The host's own name for the tool, as its tool calls carry it in
    [_meta."x.ai/tool".name]. *)

val host_tool_of_name : string -> host_tool option
(** The inverse of {!host_tool_name}; any other name is [None]. *)

(** What the host is started for; the permission policy its prompts are
    answered with follows from the same use. *)
type host_use =
  | Keeper_turn of Runtime_native_tools.posture option
      (** A Keeper's turns at its native posture (none given: as [none]). *)
  | Image_generation
      (** A Fusion run answered with [Allow_host_image_generation]. *)
  | Answer_only  (** A Fusion run that refuses every tool call. *)

val allowed_tools : host_use -> host_tool list option
(** The profile's [tools] list. A Keeper at [none], or with no posture:
    {!Search_tool}, {!Use_tool} and {!Todo_write}. At [read]: those and
    {!Read_file} and {!Grep}. At [full]: [None], every tool the host has.
    {!Image_generation}: {!Image_gen} alone (grok 1.0.92 logged
    "tools allowlist applied" for it). {!Answer_only}: [None]. *)

val config : host_use -> string
(** The host's [config.toml]: [disable_web_search] is [false] only for a
    Keeper at [full]. *)

val agent_profile : host_use -> string
(** An agent profile with [discoverSkills: false], the {!allowed_tools} list
    when there is one, and no body, so the host keeps its default system
    prompt. *)

val prepare : home:string -> use:host_use -> (string, string) result
(** Make the folder {!grok_home_directory} holding {!config}, write {!settings} at
    {!settings_relative_path} and {!agent_profile} at
    {!agent_profile_file} under [home], and return the profile's path for
    [grok agent --agent-profile]. [home] is an empty folder MASC made for this
    host ([Runtime_acp_host_folders.create_isolated_workspace]); a [home] with
    anything in it is an [Error] with nothing written. Folders are created
    [0700], files [0600], and nothing is replaced. *)
