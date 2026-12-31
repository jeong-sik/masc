(** JSON-RPC handlers for the MCP skill methods over the published Skill
    catalog.

    [skills/list] answers from the published snapshot's metadata only —
    name, description, package and source identity, the workspace-relative
    [SKILL.md] address, the exact byte size, and the SHA-256-based content
    revision — and never includes a skill body. A client can list the whole
    catalog without pulling a single body into its context and read one body
    only when it chooses to ([skills/get]).

    [skills/get] re-reads the owned regular file at request time without
    following symlinks, reading at most the published byte size. A changed
    size or Skill content revision makes the snapshot stale. A mismatch
    against the caller's [expectedSha256] or [expectedSize] invalidates the
    caller's approval. The response reports the conflicting pin and the
    observed value. An [expectedSha256] that is no SHA-256 is an invalid
    parameter. When the published size differs, the response reports
    the sizes and omits [observedSha256]. The body is served only after
    every pin agrees with the observed bytes. The
    served body is the snapshot's parsed document body — while the pin holds,
    it is the parsed form of the re-read bytes.

    The surface is read-only: it never installs, overwrites, or writes a
    skill. The builtin receipt·backup·expected-revision CAS·
    no-overwrite-at-boot rules live in the install path, which this surface
    does not touch. *)

type method_ = List | Get

val method_of_string : string -> method_ option
(** Exact names [skills/list] and [skills/get]; any other string is [None]. *)

val handle :
  base_path:string ->
  withheld:string list ->
  id:Yojson.Safe.t ->
  method_ ->
  Yojson.Safe.t option ->
  Yojson.Safe.t
(** The complete JSON-RPC response for one request. Reads the current
    publication from {!Skill_catalog_snapshot_service} — the same registry
    the server's snapshot runtime publishes into — so a refreshed catalog is
    visible to the next request without a restart. [withheld] are the sources
    whose Skills are not for this caller
    ({!Lane_addon_exports.withheld_skill_sources}): the list leaves them out,
    and a read of one ends as it does for an unknown name. *)
