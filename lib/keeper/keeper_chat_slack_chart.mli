(** A Keeper's [```chart] fence, drawn by Slack as a [data_visualization]
    block (RFC a-keeper-uses-slack-to-the-full §3.6 R2).

    The fence is read by the server's chart parser, the one that stores a
    {!Keeper_chat_blocks.Chart}, and drawn the way the dashboard draws that
    block. No [chart_type] is a line chart. A missing point label is [#n].
    A pie is one series' values under [labels] when that series has more
    than one value, and otherwise one slice per series, its values summed;
    a slice that is not above zero is left out. Slack has no field for
    [color] or [y_max]: it picks the colours and scales the axis itself.

    Slack's documented rules are checked before a block is made: a title
    and every name hold a character and fit Slack's length, counted in
    UTF-16 units. A chart that breaks one stays code, with a note about
    the rule when space permits. Slack refusing a block would fail the whole
    message, so nothing that breaks a rule is sent. *)

val data_visualization : Keeper_chat_blocks.chart_block -> (Yojson.Safe.t, string) result
(** The block, or the Slack limit the chart is past
    (https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block). *)

(** What to do with a chart or table that can still change. *)
type open_fence =
  | Hold  (** Leave it, and all after it, out: a stream shows a chart only once it is whole. *)
  | Keep  (** Keep it as code, as the server parser reads it. *)

type split =
  { text : string
        (** The text without the charts and tables in [visuals], and a note line
            under each chart fence Slack cannot draw if the notes fit. *)
  ; visuals : Yojson.Safe.t list  (** [data_visualization] and [data_table] in source order. *)
  ; visual_fallback : string
        (** Chart titles, labels and values, and the original table rows,
            in block order. Guest replies include this with the prose.
            A stream can also send these blocks on their own. *)
  }

val split :
  ?block_budget:int -> ?fits:(string -> bool) -> open_fence:open_fence -> string -> split
(** Blocks come after the whole text. A rectangular table at the end of it
    that meets Slack's data table limits becomes a sortable [data_table]
    block. A table with text after it keeps its place as Markdown so that
    the caller can paginate the reply in order. A table that calls a person
    in a cell stays Markdown, which shows the name. See
    https://docs.slack.dev/reference/block-kit/blocks/data-table-block/.
    One message takes two charts; a third and later stay code. Notes are
    omitted if [fits] rejects the annotated prose after rendering.
    A chart fence whose JSON is not a chart stays code without a note, as
    the server parser keeps it. [split] reads only the text. A stream splits
    each prefix it sends, cut where a word ends, with [Hold], which also
    holds an unfinished table (including a partial first row), a table that
    nothing follows yet, or a fence whose closing line has no line break yet.
    Prose after a completed table streams together with it. The end of the
    turn uses [Keep]. *)

val prose : string -> string
(** Authored text left for mentions after drawing complete visuals, without
    formatting their accessible descriptions. *)

val table_pages :
  fallback_chars:(string -> int) -> fallback_limit:int ->
  source:string -> Keeper_chat_blocks.table_block -> string list option
(** A supported table stays whole when possible. Each further message starts
    with the original header and separator, and contains complete data rows.
    [None] means a column, cell or single row cannot be represented. *)

val fallback_text : ?fits:(string -> bool) -> string -> string
(** The text Slack shows for a message in notifications and wherever it
    cannot draw blocks. It keeps prose and table rows in source order
    and replaces each drawn chart with its labels and values. [fits] checks
    the notification text with any explanatory notes, as in [split]. *)
