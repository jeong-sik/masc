(** Keeper-scoped secret redaction for chat and connector surfaces.

    This module is MASC-owned. It reads only the Keeper secret projection
    roots and produces redacted copies of text/JSON values before they
    cross storage or external channel boundaries. *)

type t

val empty : t

val copy_for_current_domain : t -> t
(** Obtain a domain-local redaction snapshot for the captured exact values.
    No secret files are reread and no mutable compiled pattern is shared with
    the source snapshot or across domains; repeated calls on the same domain
    with identical exact values reuse that domain's cached compiled patterns
    and warmed DFAs. *)

val same_policy : t -> t -> bool
(** Whether the snapshots redact the same exact values. Compiled patterns are
    domain-local, so object identity does not establish a policy change.
    This compares only immutable values and is safe across domains. *)

val ssh_remote_token_file : base_path:string -> keeper_name:string -> string
(** Host-side 0600 registration file for a remote keeper's GitHub token.
    The SSH bootstrap owns writes; snapshots read it only for exact-value
    redaction and never project it into a local or Docker execution env. *)

val snapshot : base_path:string -> keeper_name:string -> t
(** Snapshot exact secret values from the keeper's projected secret root. *)

val snapshot_with_additional_secret_files :
  redact_identity_scalars:bool ->
  additional_secret_files:string list ->
  base_path:string ->
  keeper_name:string ->
  t
(** Snapshot exact secret values from the keeper's projected secret root and
    caller-owned structured secret files. An additional file is read as a
    mapping: its whole text and the scalars of its credential keys are
    captured, and its other lines (a host name, a protocol) are not secret
    values. Credential-shaped keys
    (token/secret/password/credential/passphrase) always mine their scalar;
    identity keys (a [user:] login) mine only when
    [~redact_identity_scalars:true] — a GitHub account name is public in
    every repo URL, so an operator may turn that layer off without
    unmasking tokens. Missing or unreadable roots/files are ignored;
    redaction must never fail a chat turn.

    Every call stats the source files; the values are read and compiled
    again only when a file's identity, size or mtime differs from the
    snapshot memoised on the calling domain for the same arguments. *)

val snapshot_with_additional_secret_files_waiting :
  redact_identity_scalars:bool ->
  additional_secret_files:string list ->
  base_path:string ->
  keeper_name:string ->
  t
(** {!snapshot_with_additional_secret_files} for a fiber that may wait: a pool
    job lists and stats the source files, which for a Keeper with 73 of them
    is about half a millisecond of system calls. The answer is the same
    snapshot of the calling domain. The fiber can be cancelled while it waits,
    and must not hold a [Stdlib.Mutex]. *)

val snapshot_waiting : base_path:string -> keeper_name:string -> t
(** {!snapshot} for a fiber that may wait, as
    {!snapshot_with_additional_secret_files_waiting} is. A turn and a request
    on the serving domain take this one; a job already on a worker takes
    {!snapshot}. *)

val redact_text : t -> string -> string
(** Replace exact projected secret values and generic sensitive patterns
    with [\[REDACTED\]], preserving message length semantics except for
    the replacements themselves. An exact value is matched as written, as
    one JSON string spells it and as a cell of a connector's table spells it
    ({!Connector_markdown.spell_cell}), so it is replaced in printed JSON
    (the arguments of a tool call) and in a Slack or Discord table as well
    as in plain text. The stream forms below match the same spellings. A
    spelling longer than the largest secret file a snapshot reads (64 KiB)
    is not matched; the value as written still is. *)

val redact_values : t -> string -> string
(** Replaces the exact values only, in the spellings {!redact_text} knows. It
    comes before {!Approval_text_mask}, which reads a text in parts: a value that
    crosses two of them matches in neither. *)

val redact_approval_text : t -> string -> string
(** {!redact_text} for a text a person reads to approve a call. The exact values
    are replaced alike; the generic patterns are held to the value itself, so what
    runs behind a secret stays in view ({!Approval_text_mask}). *)

val redact_prose : t -> string -> string
(** {!redact_approval_text} for a text that is read and not run, such as a question
    or a file: a token in a sentence and a header inside a word are secrets there
    ({!Prose_text_mask}). *)

val redact_text_mapped : t -> string -> Secret_patterns.source_piece list
(** Same policy as {!redact_text}, with half-open original input byte spans.
    No output-text comparison is used to recover replacement positions. *)

type stream_release_mode =
  | Line_buffered
  | Token_incremental
(** Controls when {!redact_stream_chunk_mapped} / {!redact_stream_chunk}
    releases already-safe bytes:
    - [Line_buffered] (default): holds bytes until [\n], [\r], or the bounded
      flush threshold, matching shell/execute log-row callers.
    - [Token_incremental]: releases every prefix that cannot start or extend
      any exact secret, structural secret pattern, or incomplete UTF-8
      codepoint immediately on every chunk, while preserving word-boundary
      lookbehind and atomic multi-line PEM / multi-line exact-secret masking. *)

type stream_state

val create_stream_state : ?mode:stream_release_mode -> t -> stream_state

type stream_release =
  { pieces : Secret_patterns.source_piece list
  ; consumed : int
  }
(** [consumed] is the absolute, exclusive safe-consumed source byte watermark
    since this stream state was created, not the rendered output length.
    [pieces] cover exactly the newly consumed range, in those same absolute
    coordinates. An empty release leaves the watermark unchanged. A replacement
    crossing input chunks is one [Masked] span; consumers place it only at its
    first source-byte owner. [Copied] spans may cross input chunk boundaries,
    including a boundary inside a UTF-8 code point. Do not split their output
    into invalid UTF-8 when assigning it back to source chunks. *)

val redact_stream_chunk_mapped : stream_state -> string -> stream_release
val redact_stream_finish_mapped : stream_state -> stream_release
(** Mapped forms of the string APIs below. A bounded release uses the actual
    consumed cursor, which can extend past the nominal cut to cover an entire
    exact secret. Repeated finish calls return no pieces and the same cursor. *)

val redact_stream_chunk : stream_state -> string -> string
val redact_stream_finish : stream_state -> string
(** Boundary-safe streaming redaction. Newline and carriage-return records are
    emitted immediately. Long unterminated records are emitted in bounded
    chunks, each ending on a UTF-8 character boundary when the record is
    UTF-8, while retaining a suffix large enough for every snapshotted exact
    secret (and a bounded structural-pattern overlap), so process progress does
    not require buffering an unbounded line. Call [finish] once to redact and
    emit the remaining suffix. *)

val redact_json : t -> Yojson.Safe.t -> Yojson.Safe.t
(** Redact a JSON value's object keys as well as its string leaves, preserving
    shape. A secret can be the key -- a header name, or a parameter a tool used
    as a dict key -- so a leaves-only traversal emits it (#22941). *)

val redact_approval_json : t -> Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_approval_text} for the arguments of a call that a person decides on,
    keys included. A value goes when its key names a secret
    ({!Secret_key_name.mask_json}) and when a command is given it
    ({!Command_secret_mask.redact_json}). A number that is a secret of the Keeper
    becomes the text [[REDACTED]]. *)

module For_testing : sig
  val shares_compiled_patterns : t -> t -> bool
  (** Physical equality of the two snapshots' compiled pattern lists: true
      when the second call served the first call's memoised snapshot. *)
end

val ssh_dirname : string
(** The SSH state directory below [<base>/.masc]. *)
