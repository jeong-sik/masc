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

    Grok reads a bundled skill file before it draws ([imagine/SKILL.md]), and
    a refused call ends the whole turn ([stopReason: "cancelled"]). The agent
    profile turns skill discovery off, so the host calls [image_gen] without
    that read. With the profile a one-word turn took 13,429 input tokens
    against 16,568 without it: the skill list is gone and the default system
    prompt stays.

    The host's Grok home holds Grok's own configuration: [config.toml] with
    its [[ui] permission_mode], permission rules, hooks, MCP servers and
    per-model keys, and the approvals a person saved. On 2026-11-30, with
    [[ui] permission_mode = "always-approve"] in that [config.toml], the host
    read a file outside its working directory with no permission request,
    though the [ask] rule [*] applied and MASC had set mode [default]. So
    the host's Grok home is {!grok_home_directory} inside this [HOME], not
    the operator's; only the sign-in file is shared
    ([Runtime_acp_client], [GROK_AUTH_PATH]). *)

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

type web_search =
  | Web_search_kept  (** The Keeper may use native tools ([full]). *)
  | Web_search_removed  (** Any other posture, or none given. *)

val config : web_search:web_search -> string
(** The host's [config.toml]: [disable_web_search] set by [web_search]. *)

val agent_profile : string
(** An agent profile with [discoverSkills: false] and no body, so the host
    keeps its default system prompt. *)

val prepare : home:string -> web_search:web_search -> (string, string) result
(** Make the folder {!grok_home_directory} holding {!config}, write {!settings} at
    {!settings_relative_path} and {!agent_profile} at
    {!agent_profile_file} under [home], and return the profile's path for
    [grok agent --agent-profile]. [home] is an empty folder MASC made for this
    host ([Runtime_acp_client.create_isolated_workspace]); a [home] with
    anything in it is an [Error] with nothing written. Folders are created
    [0700], files [0600], and nothing is replaced. *)
