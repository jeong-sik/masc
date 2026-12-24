(** Observability_redact — redact sensitive data for observability fields.

    All tool input/output previews pass through this before storage.
    Sensitive structures are replaced with [\[REDACTED\]] without hiding
    the existence of any tool call. *)

val redact_json_value : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively redact sensitive fields (tokens, secrets, passwords, etc.)
    from a JSON value, preserving structure. The value of a key on the
    sensitive-key list is masked whole; member order is kept. Known credential
    patterns in other string values are masked too. *)

val redact_input_json : Yojson.Safe.t -> Yojson.Safe.t
(** {!redact_json_value}, and the secrets a command is given
    ({!Command_secret_mask.redact_json}): the arguments of a call as a record of
    it keeps them. *)

val redact_preview : ?max_len:int -> string -> string
(** Truncate to [max_len] (default 200) and strip known sensitive patterns.
    Result is safe for storage in proof/dashboard/metrics.

    Marker-aware: if the input is a [Tool_output] blob marker, decode
    and redact only the user-visible preview body so sha256/bytes/mime
    survive intact for downstream parsers. *)

val redact_text : string -> string
(** Strip known sensitive patterns without truncating or trimming the
    input. Use this for user-visible chat/transport text where the full
    message length must be preserved. *)

val redact_json_strings : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively apply {!redact_text} to string leaves and replace
    sensitive-key fields with [\[REDACTED\]], preserving structure and
    without truncation. *)

val preview_json_strings : ?max_len:int -> Yojson.Safe.t -> Yojson.Safe.t
(** Recursively apply [redact_preview] to every string leaf, preserving
    JSON structure. Use this instead of [Yojson.Safe.to_string |>
    String.sub] when the JSON may contain a [masc:blob ...] marker in
    a string field — blind byte truncation chops through sha256 and
    strands the marker. *)

val approval_preview_of_json : max_len:int -> Yojson.Safe.t -> string
(** The arguments of a call as a preview a person approves: masked with
    {!Approval_text_mask} and {!Command_secret_mask}, so what runs behind a secret
    stays in view, and then cut to [max_len] bytes per string and as a whole. Markers stay whole, as in
    {!preview_json_strings}. *)

val redact_tool_input : tool_name:string -> Yojson.Safe.t -> string option
(** Produce a redacted preview of tool input JSON. The secrets a command in it is
    given are masked too ({!Command_secret_mask.redact_json}). *)

val redact_tool_output : tool_name:string -> string -> string option
(** Produce a redacted preview of tool output text. *)

val redacted_tool_input_json : tool_name:string -> Yojson.Safe.t -> Yojson.Safe.t option
(** Produce a redacted structured copy of tool input JSON, with the same masks as
    {!redact_tool_input}. *)

val redacted_tool_output_json : tool_name:string -> string -> Yojson.Safe.t option
(** Produce a redacted structured copy of tool output when it is JSON,
    otherwise a redacted string. *)

val truncate_json_document : ?max_len:int -> string -> string
(** Truncate a tool-output string to at most [max_len] bytes (default 200)
    without breaking a JSON document. When the input parses as JSON, secrets
    are redacted per string value, key text and sensitive key, never on the
    serialized text, so the result always parses. The result is always the
    redacted document serialized again in compact form, never the input
    text: comments, which the parser accepts and drops, and indentation do
    not survive. A document that does not fit [max_len] is shrunk at member/element boundaries — a member shrunk to fit
    leaves the members after it the bytes they need to stay whole, up to half of what is left — each cut object ends with a
    [_truncated] member, each cut array ends with a [{_truncated: true}]
    element, and a cut string is shortened with no marker, so a reader cannot
    tell a cut string from the value itself — and the serialized result is
    measured and shrunk again until it fits, so the bound holds even when
    escaping would have grown it. A non-JSON input falls back to
    {!redact_preview}, whose result may exceed [max_len] by the length of its
    ["...(truncated)"] suffix. *)
