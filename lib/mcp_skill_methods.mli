(** JSON-RPC handlers for the MCP skill methods over the published Skill
    catalog.

    [skills/list] answers from the published snapshot's metadata only —
    name, description, package and source identity, the workspace-relative
    [SKILL.md] address, the exact byte size, and the SHA-256 content
    revision — and never includes a skill body. A client can list the whole
    catalog without pulling a single body into its context and read one body
    only when it chooses to ([skills/get]).

    [skills/get] re-reads the file from disk at request time, hashes the
    observed bytes, and refuses to serve anything when the observed digest
    disagrees with the published snapshot's pin ("hash mismatch -> the file
    is not used; the snapshot is stale") or with the caller's own
    [expectedSha256]/[expectedSize] pin ("the file changed -> an approval
    pinned to the old bytes is invalidated; re-list and re-approve"). The
    body is served only after every pin agrees with the observed bytes. The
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
  id:Yojson.Safe.t ->
  method_ ->
  Yojson.Safe.t option ->
  Yojson.Safe.t
(** The complete JSON-RPC response for one request. Reads the current
    publication from {!Skill_catalog_snapshot_service} — the same registry
    the server's snapshot runtime publishes into — so a refreshed catalog is
    visible to the next request without a restart. *)
