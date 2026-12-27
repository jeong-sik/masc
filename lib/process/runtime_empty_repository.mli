(** A folder where a client's walk up ends.

    Muse Code and Kimi Code read files in the folders above their cwd, up to
    the nearest git repository: AGENTS.md, and Muse Code also [.mcp.json],
    whose programs it starts. A client whose cwd lies below folders that are
    not masc's gets a repository of masc's own in between. An empty [.git] is
    not enough: Muse Code went past one for [.mcp.json] and stopped at the
    repository {!ensure} makes (muse 1.5.5, kimi 2.10.1, 2026-12-26). *)

val ensure : string -> unit
(** Make this folder, which exists, a git repository with no commit, no
    remote and no settings. What of it is there already stays. Raises
    [Unix.Unix_error] and [Sys_error]. *)
