(** Lossless framing for canonical Keeper messages carried over official-client
    text-only history surfaces. *)

val schema : string

(** What the encoded text is for. [Canonical_source] is text to hash or to
    measure: a message the canonical source adds after the stored chain
    ({!Keeper_canonical_source.of_turn}), a held-context hash, a byte
    measure. It holds nothing that changes with the clock. [Session_start] is
    the text a new vendor session is seeded with at [started_at] (Unix
    seconds); it adds each recorded tool result's age at that moment. *)
type rendering =
  | Canonical_source
  | Session_start of { started_at : float }

val message_to_json : rendering -> Agent_core.Types.message -> Yojson.Safe.t
(** Preserve role, every typed content block, message identity, metadata,
    structured ToolResult content, and typed failure provenance. Two metadata
    entries stay out: the {!Agent_core.Types.Input_speaker} entry, host
    attribution for the Librarian, and the
    {!Agent_core.Types.Tool_results_appended_at} entry. A Tool message carries
    that time as [result_time] instead: [{"state": "recorded", "appended_at":
    <RFC 3339>}] (plus [age_at_session_start] and [age_seconds] in a
    [Session_start] rendering), [{"state": "unrecorded"}] with no stamp, and
    [{"state": "invalid"}] or [{"state": "duplicate"}] for a broken one. *)

val to_json : rendering -> Agent_core.Types.message -> Yojson.Safe.t
(** Wrap one exact message in the current context schema. *)

val encode : rendering -> Agent_core.Types.message -> string
(** Encode every role through the same versioned envelope. Raw user bytes never
    occupy the framing layer. *)

val encoded_length : rendering -> Agent_core.Types.message -> int
(** Byte length of the same versioned envelope as {!encode}, including
    all escaping and the selected rendering's metadata. *)
