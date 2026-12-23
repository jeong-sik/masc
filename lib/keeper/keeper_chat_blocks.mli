(** Parses assistant reply text into rich chat blocks.

    Chat history rows carry the blocks to the dashboard and the terminal
    UI, and the chat connectors project them for their channels. The
    dashboard renders a reply from its text and takes the thinking, image,
    attachment and trace blocks from here.

    Supported shapes:
    - Explicit server-provided dashboard blocks round-trip through the
      codec: p, h4, ul, callout, table, code, mermaid, svg, voice, attach,
      image, link, and fusion. Thinking carries assistant
      reasoning content (empty string for a signature-only [RedactedThinking]) so
      reload can restore the dashboard thinking UI; [parse_text_to_blocks]
      never produces one.
    - A rectangular pipe table with a single header and text cells becomes a
      Table. Retain Markdown for links, images and multi-header tables.
    - Matched fenced code blocks become code blocks with escaped HTML and raw source.
      A chart fence keeps its source when a JSON integer in the series or
      axis maximum cannot be represented exactly by the chart's floats.
    - Mermaid fenced code blocks become mermaid blocks with raw source.
    - Markdown images with HTTP(S) destinations, including reference images
      resolved against the whole document, become image blocks.
    - Bare image URLs (png/jpg/gif/webp/svg) on their own line become image blocks.
    - Other standalone URLs become link blocks with a hostname-derived title.
    - Remaining text becomes escaped HTML text blocks. *)

type image_block = {
  src : string;
  cap : string option;
  mime_type : string option;
}

type link_block = {
  url : string;
  title : string;
  meta : string;
}

type text_block = { html : string }

type list_block = { items : string list }

type callout_severity =
  | Severity_info
  | Severity_warn
  | Severity_bad

val callout_severity_to_string : callout_severity -> string
val callout_severity_of_string : string -> callout_severity option
(** Strict inverse of {!callout_severity_to_string}; [None] outside the
    closed set, which decode reads as "no severity" (the pre-existing
    tolerance for model-authored JSON). *)

type callout_block = {
  severity : callout_severity option;
  html : string;
}

type table_cell =
  | Cell_text of string
  | Cell_value of {
      v : string;
      num : bool option;
      muted : bool option;
    }

type table_block = {
  head : table_cell list;
  rows : table_cell list list;
}

type code_block = {
  cap : string option;
  html : string;
  source : string option;
}

type mermaid_block = {
  source : string;
  caption : string option;
}

type svg_block = {
  svg : string;
  cap : string option;
}

type voice_block = {
  secs : float option;
  wave : float list option;
  via : string option;
  size : string option;
  transcript : string option;
  src : string option;
}

type attach_block = {
  name : string;
  dims : string option;
  src : string option;
  svg : string option;
  ph : string option;
  via : string option;
  size : string option;
  data : string option;
  mime_type : string option;
  size_bytes : int option;
  kind : string option;
}

(** A reference from a keeper chat message to a fusion deliberation's board
    post. Carries only ids — the dashboard lazy-fetches the board
    post by [board_post_id] and renders the panel answers + judge synthesis
    from its [meta_json]. Kept out of [content] so the keeper observation
    projection (which reads role/content only) is not polluted. *)
type fusion_block = {
  board_post_id : string;
  run_id : string;
}

type status_kind =
  | Continuation_checkpoint
  | Awaiting_gate_approval

type status_block = { kind : status_kind }

val status_kind_connector_text : status_kind -> string
(** Channel-facing presentation for a typed status. This is delivery UI text,
    not assistant output, and must not be persisted as assistant content. *)

val status_kind_to_label : status_kind -> string
(** Stable persistence label shared by the chat store and the canonical
    event journal. *)

val status_kind_of_label : string -> status_kind option
(** Inverse of {!status_kind_to_label}; [None] on any other label. *)

type connector_projection =
  | Connector_text of string
  | Connector_status of status_block
  | Connector_no_visible_reply

val connector_delivery :
  turn_outcome:Keeper_turn_outcome.t ->
  reply:string option ->
  connector_projection * Connector_laws.media_disposition
(** The reply and its media permission are one decision. Only the text of
    a visible answer can pass through, with its whitespace intact. *)

val connector_projection :
  turn_outcome:Keeper_turn_outcome.t ->
  reply:string option ->
  connector_projection
(** Project the producer-typed turn outcome onto connector UI. Status remains a
    typed block for transcript persistence; only the connector boundary renders
    it as text. A nonblank visible reply retains its original whitespace. *)

type trace_tool_status =
  | Trace_tool_pending
  | Trace_tool_ok
  | Trace_tool_err

type trace_step =
  | Trace_think of {
      text : string;
      content_withheld : bool;
      ts : string option;
      agent_core_block_index : int option;
    }
      (** [content_withheld = true] states that the step happened and its
          content is not carried on this surface — the public autonomous
          projection, which admits the step's existence and
          timestamp but no reasoning text. [trace_step_to_yojson] and the
          decoder both force [text = ""] in that case, so a caller building
          [Trace_think { text = <real reasoning>; content_withheld = true }]
          cannot transmit the text behind a flag that says it was dropped.

          Distinct from {!thinking_block}'s [redacted], which means the
          provider sent a signature-only [RedactedThinking] block. Both hide
          content; only this one is a read-boundary policy, so consumers that
          explain why must not conflate them. *)
  | Trace_reason of {
      text : string;
      detail : string option;
      ts : string option;
    }
  | Trace_tool of {
      name : string;
      tool_call_id : string option;
      execution_id : Ids.Execution_id.t option;
        (** Canonical execution identity. Never substituted into provider
            [tool_call_id], which may be absent or reused. *)
      status : trace_tool_status option;
      dur : string option;
      args : Yojson.Safe.t option;
      result : Yojson.Safe.t option;
      ts : string option;
      agent_core_block_index : int option;
    }

type trace_block =
  { trace : trace_step list
  ; omitted : int
      (** Steps this surface did not carry, 0 when the trace is whole. A
          truncated [trace] with no count reads as a shorter turn, which is a
          different fact from a turn whose trace was abridged for transport.

          The chat transcript sets it: a trace block is one turn's steps, and
          one runaway turn on the author's host held 16,882 of the 22,296 steps
          in a keeper's whole transcript (1.65 MB of 2.29 MB) while the median
          block held 17. The turn's steps stay available in full from the
          raw-trace surface. *) }

(** A block of keeper/assistant reasoning persisted so the dashboard can
    replay assistant thinking on reload. [content] is the
    thinking/reasoning text (empty string for a signature-only [RedactedThinking]);
    [redacted] marks that case so the dashboard renders a placeholder rather
    than an empty card. Not produced by [parse_text_to_blocks] — text-only
    input — and kept out of [content] so the role/content observation
    projection is not polluted, mirroring [fusion_block].

    [block_to_yojson]/[block_of_yojson] enforce [redacted = true ==> content
    = ""] at both the encode and decode boundary, so a caller building or a
    payload carrying [redacted = true] with non-empty [content] can never
    round-trip the reasoning text through the wire format. *)
type thinking_block = {
  content : string;
  redacted : bool;
}

type chart_kind =
  | Chart_line
  | Chart_bar
  | Chart_area
  | Chart_pie

val chart_kind_to_string : chart_kind -> string
val chart_kind_of_string : string -> chart_kind option

type chart_series = {
  label : string;
  color : string option;
  values : float list;
}

type chart_block = {
  chart_type : chart_kind option;
  title : string;
  series : chart_series list;
  labels : string list option;
  x_label : string option;
  y_label : string option;
  y_max : float option;
}

val chart_categories : chart_block -> string list
(** The horizontal labels, numbered from one if omitted. *)

val pie_slices : chart_block -> (string * float) list
(** One series with several points gives one slice per point. Otherwise
    each series contributes the sum of its positive points. Empty and
    nonpositive slices are omitted. *)

type chat_block =
  | Text of text_block
  | Heading of text_block
  | Unordered_list of list_block
  | Callout of callout_block
  | Table of table_block
  | Code of code_block
  | Mermaid of mermaid_block
  | Chart of chart_block
  | Svg of svg_block
  | Voice of voice_block
  | Attach of attach_block
  | Image of image_block
  | Link of link_block
  | Fusion of fusion_block
  | Status of status_block
  | Trace of trace_block
  | Thinking of thinking_block

type dropped_http_url_reason =
  | Missing_scheme
  | Unsupported_scheme of string
  | Invalid_authority

val dropped_http_url_reason_to_string : dropped_http_url_reason -> string

val redacted_http_url_opt :
  ?on_drop:(dropped_http_url_reason -> unit) -> string -> string option

val parse_text_to_blocks : string -> chat_block list

type document =
  { written : chat_block list
  ; outlined : unit -> chat_block list
  }

val parse_document : string -> document
(** One Markdown parse. [written] matches {!parse_text_to_blocks}, so a
    reader can recognize a stored copy with extra attachments. [outlined ()]
    projects its headings, bullet lists and callouts for a reader that draws
    plain text. Call it only when presenting the document. *)

val escape_html : string -> string
(** The one layer of escaping that text in an [html] field has. *)

val redact_escaped_text : redact:(string -> string) -> string -> string
(** Mask the stored spelling and the text displayed after undoing one layer
    of block escaping. Keep the result escaped. No markup is interpreted. *)

val sent_file : name:string -> mime_type:string -> size_bytes:int -> chat_block
(** A file a post sent, as its conversation row keeps it: the name, type and
    size that went out, with no source, since no copy of the sent bytes is
    kept. The activity timeline lists these beside the post's text. *)

val with_sent_files : ?attachment_ids:string list -> string -> chat_block list -> chat_block list option
(** [attachment_ids] identifies the explicit upload prefix in provider
    order. Only a canonical store id can add a local source. Derived plots
    and transcoded voice files have no such id.
    The blocks of a post's row. [None] when it sent no file, so the row keeps
    its default text projection. Otherwise the text's blocks come first and
    the files after them, as a reply's do: supplying blocks replaces that
    default projection. *)

(** Byte spans in the same Markdown document used for persisted blocks. *)
type visual_span =
  | Closed_chart of { first : int; stop : int; chart : chart_block option }
      (** From the opening fence's first byte to just past the closing
          fence. [chart] is [None] when the JSON is not a chart
          [parse_text_to_blocks] would draw: it stays code there. *)
  | Open_chart of { first : int }
      (** No closing fence yet: the code runs to the text's end. *)
  | Pipe_table of { first : int; stop : int; table : table_block option }
      (** [None] keeps the original source, including unfinished tables
          while a turn is streaming. *)

val visual_spans : string -> visual_span list
(** Top-level charts and pipe tables in source order. *)

val table_cell_text : table_cell -> string


val block_to_yojson : chat_block -> Yojson.Safe.t
val blocks_to_yojson : chat_block list -> Yojson.Safe.t
val blocks_of_yojson : Yojson.Safe.t -> chat_block list option

(** Visibility flags on reasoning records. Absence means exposed according to
    the encoder's omission rule; a supplied flag must be one unique boolean.
    Invalid or duplicate flags must not be interpreted as permission to expose.

    Malformed flags reject the whole record they decorate — a [Trace] whose
    [think] step carries an invalid flag drops that whole trace block, and a
    [thinking] block with one drops that block ([list_all_map] makes the
    decoder all-or-nothing per list). Honest multi-step traces carry their
    tool steps inside the same block, so this is stricter than "the flag's
    step vanishes": it is decode-fail-closed at the record level. *)
type reasoning_visibility_field = Content_withheld | Redacted
type reasoning_visibility_error = Invalid_visibility_flag | Duplicate_visibility_flag
val reasoning_visibility_of_fields :
  reasoning_visibility_field -> (string * Yojson.Safe.t) list ->
  (bool, reasoning_visibility_error) result
