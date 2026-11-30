(** Which built-in tools declare that their schema can be left out of a
    request until the model asks for it.

    The declaration lives in each tool's own [config/tools/<name>.toml], next
    to the description and parameters it governs, as [defer_loading = true].
    This module only reads them; it holds no list of its own. That is the
    difference from the per-Keeper tool groups PR #31728 removed: nobody has
    to keep a roster in sync, and a tool that changes its mind changes one
    line in its own file.

    A file without the key means {!Tool_definition_toml.Always_loaded}: the
    tool says nothing and rides in every request, which is what all of them
    did before this module existed. A missing file is not that answer. Every
    built-in tool has its file, so {!required} raises for one without it;
    only a caller that may hold a name with no file at all asks {!declared}.

    A file that does not parse raises on first ask rather than answering
    [Always_loaded]: a misplaced declaration and no declaration are the same
    answer at every call site, so swallowing the error would make a
    [defer_loading] nobody honours and nobody reports.

    What a declaration buys, and where it stops. Both are easy to state
    wrongly in a tool file, so they live here once rather than in each of
    them.

    Three runtimes read it. The Agent Core lane puts a deferred schema behind
    [Keeper_identity_tool_search]'s listing. The claude_code and
    codex_app_server runtimes write it on their own wire
    ([Runtime_official_client_tool.loading]: [anthropic/alwaysLoad] for
    Claude Code, [deferLoading] for Codex), and the client loads the schema
    when the model searches for it. The antigravity and ACP runtimes are
    handed the same plan and write none of it: their tool specs carry the
    name, description and input schema only, so there a deferred schema rides
    from the start.

    On the Agent Core lane the placement policy decides what holds a schema in
    place. With [History_carry] (a provider without deferred tool loading) a
    deferred tool stays placed from the conversation's first call to it, and
    [Keeper_identity_tool_search]'s [already_used] puts the schema back for
    the turns that follow, which is what stops the model asking for the same
    tool every turn. So the bytes a declaration saves are the tools a
    conversation has not used yet, not the tools it does not use much.
    Measured on 2026-09-03 (#32711): of nineteen tools moved behind the
    listing, fifteen left one Keeper's live array and four stayed, all four
    already called in that conversation. With [Tool_references] (a provider
    that supports deferred tool loading) a tool reference in the request
    window decides, not a call.

    There is deliberately no "which tools defer" listing here. Such a list
    reads as a roster the moment something takes it as input rather than as a
    report, and a roster of tools loaded together is the group axis again. *)

(** [declared name] is what [config/tools/<name>.toml] declares, or [None]
    when there is no such file. *)
val declared : string -> Tool_definition_toml.loading option

(** [required name] is what [config/tools/<name>.toml] declares, for a name
    that must have that file: a tool descriptor's internal name, or the Skill
    reader the tool bundle builds.

    @raise Failure naming the file when it is missing. Answering
    [Always_loaded] there would let a descriptor looked up under a name with
    no file drop its [defer_loading] with nothing reporting it. *)
val required : string -> Tool_definition_toml.loading

(** [loading_of_declaration ~path ~name ~contents] is what one tool file
    declares, and what {!declared} reads every file through.

    @raise Failure if [contents] does not parse. A file that cannot be read is
    not a file that declares nothing: the two are the same answer at every call
    site, so the error has to leave here to be seen at all. [path] names the
    file in that message. *)
val loading_of_declaration
  :  path:string
  -> name:string
  -> contents:string
  -> Tool_definition_toml.loading
