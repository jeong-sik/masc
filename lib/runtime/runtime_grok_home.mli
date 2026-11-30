(** The files MASC writes into the empty [HOME] it gives a Grok Build host.

    Grok Build 1.0.92 runs its read-only tools without asking: [read_file],
    [list_dir], [grep], read-only shell commands such as [cat], [todo_write]
    and [search_tool]. On 2026-11-30 a host started with an empty [HOME] read
    a file outside its working directory and answered with its content, with
    no permission request. The host reads Claude-compatible permission rules
    from [$HOME/.claude/settings.json], and an [ask] rule [*] makes it ask
    before every tool call, including those read-only ones. MASC then decides
    each call with the Keeper's permission policy. Rules merge as
    [deny] > [ask] > [allow], so an [allow] rule in the operator's
    [GROK_HOME/config.toml] does not skip the question.

    Grok reads a bundled skill file before it draws ([imagine/SKILL.md]), and
    a refused call ends the whole turn ([stopReason: "cancelled"]). The agent
    profile turns skill discovery off, so the host calls [image_gen] without
    that read. With the profile a one-word turn took 13,429 input tokens
    against 16,568 without it: the skill list is gone and the default system
    prompt stays. *)

val settings_relative_path : string
(** [.claude/settings.json], under the host's [HOME]. *)

val settings : string
(** The permission rules: [{"permissions": {"ask": ["*"]}}]. *)

val agent_profile_file : string
(** [masc-agent.md], directly under the host's [HOME]. *)

val agent_profile : string
(** An agent profile with [discoverSkills: false] and no body, so the host
    keeps its default system prompt. *)

val prepare : home:string -> (string, string) result
(** Write {!settings} at {!settings_relative_path} and {!agent_profile} at
    {!agent_profile_file} under [home], and return the profile's path for
    [grok agent --agent-profile]. [home] is an empty folder MASC made for this
    host ([Runtime_acp_client.create_isolated_workspace]); a [home] with
    anything in it is an [Error] with nothing written. Files are created
    [0600] and never replaced. *)
