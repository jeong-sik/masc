(** Tool_output — typed reference for externalized tool payloads (#25096).

    Tool outputs too large for inline transport are persisted in
    {!Tool_blob_store}; the AGENT_CORE [content] field then carries a marker
    rendered by {!encode_for_agent_core}. The marker wire format remains
    backward-compatible
    ([[masc:blob sha256=… bytes=… mime=… preview=…]], consumed by durable
    keeper histories and the dashboard inspector), but the codec is now
    exact:

    - {!artifact_ref} is [private]: construction goes through
      {!make_artifact_ref}, so every reference in flight has a valid sha256,
      a non-negative byte count, and a non-empty media type. An optional
      producer-owned answer fingerprint may accompany a model-facing marker;
      durable artifact references omit it.
    - {!decode_from_agent_core} distinguishes [Not_marker], a valid {!Stored}, and
      [Invalid_marker] — a marker-shaped payload that fails to parse is a
      visible, typed outcome.

    A preview is text. Its valid UTF-8 is written as it stands, so a Korean
    name reaches a model unescaped. A quote, a backslash, a control byte and a
    byte that belongs to no sequence are written escaped. A marker is
    therefore ASCII or valid UTF-8 whatever the preview holds. *)

(** {1 sha256 validation (SSOT, re-exported by {!Tool_blob_store})} *)

type invalid_sha256 =
  | Invalid_sha256_length of { actual : int }
  | Invalid_sha256_character of { index : int; found : char }

val validate_sha256 : string -> (unit, invalid_sha256) result
val invalid_sha256_to_string : invalid_sha256 -> string

(** {1 Typed artifact reference} *)

type artifact_ref = private
  { sha256 : string
  ; bytes : int
  ; preview : string
  ; mime : string
  ; answer_fingerprint : string option
  }

type make_error =
  | Invalid_sha256 of invalid_sha256
  | Negative_bytes of int
  | Empty_mime
  | Unencodable_mime of string
  | Invalid_answer_fingerprint of invalid_sha256
      (** The marker writes mime unquoted between spaces, so a media type with
          a parameter ("text/plain; charset=utf-8") cannot survive the round
          trip. *)

(** No whitespace: the marker encoding writes [mime] unquoted between two
    spaces. {!make_artifact_ref} refuses a [mime] that fails this. *)
val mime_is_encodable : string -> bool

val make_artifact_ref :
  sha256:string ->
  bytes:int ->
  preview:string ->
  mime:string ->
  (artifact_ref, make_error) result

val make_error_to_string : make_error -> string

val with_preview : artifact_ref -> string -> artifact_ref
(** Replace the preview, keeping the validated identity fields. Total — the
    existing reference already passed validation. *)

val with_answer_fingerprint : artifact_ref -> string option -> (artifact_ref, make_error) result
(** Attach the producer's semantic answer fingerprint to a model-facing
    reference. This field is transport evidence only; durable artifact
    identity remains [sha256]. *)

(** The exact structured representation used when a durable consumer stores a
    blob reference as JSON rather than its AGENT_CORE marker. The producer and every
    durable owner must use this codec; a marker-shaped JSON object is never
    guessed into a reference. *)
val normalized_artifact_ref_to_json : artifact_ref -> Yojson.Safe.t

type normalized_artifact_ref_decode =
  | Not_normalized_artifact_ref
  | Invalid_normalized_artifact_ref of { detail : string }
  | Decoded_normalized_artifact_ref of artifact_ref

val normalized_artifact_ref_of_json :
  Yojson.Safe.t -> normalized_artifact_ref_decode
(** Strictly decode the singleton ["_blob"] wrapper emitted by
    {!normalized_artifact_ref_to_json}. A malformed wrapper is reported
    explicitly so retention code fails closed. *)

val normalized_artifact_refs_in_json : Yojson.Safe.t -> artifact_ref list
(** Collect every valid normalized reference nested in typed JSON, deduplicated
    by content address and declared media type in first-occurrence order.
    Malformed wrappers are not references; authoritative decoders remain
    responsible for rejecting them. *)

val normalized_artifact_refs_in_json_strict :
  Yojson.Safe.t -> (artifact_ref list, string) result
(** As {!normalized_artifact_refs_in_json}, but reject the first malformed
    reserved [_blob] wrapper. Durable manifest producers and consumers must
    use this form so they share one closed validity contract. *)

(** {1 Durable result manifests}

    A tool result that itself contains normalized artifact references is
    stored as one typed manifest blob. The durable transcript owns the
    manifest through an exact AGENT_CORE marker, while offline maintenance
    follows only this explicit MIME/schema edge to the referenced child
    artifacts. Arbitrary JSON blobs are never traversed. *)

val artifact_manifest_mime : string

val is_artifact_manifest_ref : artifact_ref -> bool
(** Whether a reference names a durable result manifest blob. *)

val artifact_manifest_to_json :
  content:string -> structured_content:Yojson.Safe.t -> Yojson.Safe.t

type artifact_manifest_decode =
  | Not_artifact_manifest
  | Invalid_artifact_manifest of { detail : string }
  | Decoded_artifact_manifest of
      { content : string
      ; structured_content : Yojson.Safe.t
      ; artifact_refs : artifact_ref list
      }

val artifact_manifest_of_json : Yojson.Safe.t -> artifact_manifest_decode
(** Strictly decode the closed manifest envelope. The decoded child set is
    derived only from [structured_content] using the normalized reference
    codec above. *)

val artifact_result_envelope_to_json :
  artifact_manifest:artifact_ref ->
  structured_content:Yojson.Safe.t ->
  ?content:string ->
  unit ->
  Yojson.Safe.t
(** The inline form of a result that carries artifacts: the producer's
    structured data, the manifest that owns its artifacts, and the message
    when the projection keeps one. A result goes to a model in this form
    instead of as the manifest's bare marker when its producer chose an
    inline {!artifact_projection} and the text fits the lane's ceiling. *)

type artifact_result_envelope_decode =
  | Not_artifact_result_envelope
  | Invalid_artifact_result_envelope of
      { detail : string
      ; artifact_manifest_fields : (string * Yojson.Safe.t) list
      }
  | Decoded_artifact_result_envelope of
      { structured_content : Yojson.Safe.t
      ; artifact_manifest : artifact_ref
      ; content : string option
      }

val artifact_result_envelope_of_json : Yojson.Safe.t -> artifact_result_envelope_decode
(** Decode what {!artifact_result_envelope_to_json} writes: the fields in
    that order, and a manifest reference whose mime is
    {!artifact_manifest_mime}. An object with other fields is
    [Not_artifact_result_envelope]. An object with exactly those fields whose
    [artifact_manifest] holds a [_blob] that is malformed, or that names a
    blob of another mime, is [Invalid_artifact_result_envelope] with the
    fields of that [artifact_manifest] object: a reader that must not lose a
    reference treats it as it treats a malformed [_blob] anywhere else. *)

(** {1 Wire codec} *)

type t = Stored of artifact_ref

(** Model-visible projection is owned by the tool descriptor, rather than
    inferred from the tool name or from a bridge-wide magic threshold. *)
type model_projection =
  | Store_above of { threshold_bytes : int }
  | Inline_up_to of { maximum_bytes : int }

(** Producer-owned presentation of an already durable result manifest.
    This never widens the descriptor's {!model_projection} ceiling. *)
type artifact_projection =
  | Reference_only
  | Inline_with_reference
  | Inline_with_structured_diagnostic
      (** The producer declares that [structured_content] carries its complete
          domain diagnostic. A failed result adds only its canonical failure
          class and next move beside that data and the durable reference.
          The original message remains inside the full manifest. *)

val artifact_projection_to_json : artifact_projection -> Yojson.Safe.t
val artifact_projection_of_json :
  Yojson.Safe.t -> (artifact_projection, string) result
(** Strict metadata codec; unknown presentations fail visibly. *)

val default_model_projection : model_projection
(** Store results larger than the canonical MASC tool-output budget. *)

val bounded_inline_model_projection : model_projection
(** Keep a result inline only while it remains inside that same canonical
    tool-output budget. This is for explicit artifact-page readers. *)

val agent_core_model_projection : model_projection
(** {!default_model_projection} widened to {!Common.max_agent_core_inline_result_bytes}.

    Applies when MASC owns the wire, where no CLI spills an oversized result
    and the lower ceiling only forces a blob the model must read back. The
    lane is resolved where it is known, not here. *)

val inline_ceiling_bytes : model_projection -> int
(** The largest result that stays inline under this projection. Above it a
    [Store_above] result becomes a blob and an [Inline_up_to] result is
    refused. *)

(** What a result meets between the handler that builds it and its reader.
    A handler that cuts its output into pages reads this to know how large
    one page may be. *)
type result_boundary =
  | Projected_for_model of model_projection
      (** A Keeper tool call: the result reaches the model through this
          projection, already resolved for the lane running the call. *)
  | Sent_to_client
      (** A caller outside a Keeper turn: an MCP client, an HTTP route, or
          in-process code. MASC stores nothing and sends the result as it is,
          so the ceiling is the client's own: the one that reads threads is a
          CLI harness, and {!Common.max_tool_result_wire_bytes} is the
          measured line below which such a harness does not spill a result to
          a file. *)

val result_ceiling_bytes : result_boundary -> int
(** How many bytes of one result this boundary carries before the reader
    stops seeing it whole. *)

val marker_prefix : string
(** Exact wire-grammar introducer [[masc:blob sha256=]. Prose placeholders
    such as [[masc:blob ...]] are not artifact references. *)

val is_marker : string -> bool

val encode_for_agent_core : t -> string

val encode_structured_handle : t -> string
(** Encode a typed JSON structured blob handle ([{"_blob": {...}}]) with zero
    text-sentinel parsing ambiguity. *)

(** Exact decode outcome. [Invalid_marker] means the input starts with
    {!marker_prefix} and fails validation — the caller must decide visibly
    (keep the raw text, log, or fail). *)
type decode_result =
  | Not_marker
  | Invalid_marker of { detail : string }
  | Decoded of artifact_ref

val decode_from_agent_core : string -> decode_result
(** Pure deterministic parser for AGENT_CORE blob markers (no [Scanf]). *)

(** What a durable string names when it is JSON: a structured handle
    ({!encode_structured_handle}), or the manifest of an inline result
    envelope ({!artifact_result_envelope_to_json}). The two invalid cases are
    a string of that shape whose [_blob] does not decode. *)
type structured_reference =
  | No_structured_reference
  | Invalid_structured_handle of { detail : string }
  | Structured_handle of artifact_ref
  | Result_envelope_manifest of artifact_ref
  | Invalid_result_envelope_manifest of
      { detail : string
      ; artifact_manifest_fields : (string * Yojson.Safe.t) list
      }

val decode_structured_reference : string -> structured_reference
(** One parse of the string, asked both questions. The readers that keep
    blob references alive ask this of a durable string: a result that went to
    a model as an envelope is stored as that text, and the manifest it names
    owns the result's artifacts. *)
