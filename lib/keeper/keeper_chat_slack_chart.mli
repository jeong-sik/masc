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
    UTF-16 units. A chart that breaks one stays code, with one line under
    it that says which rule. Slack refusing a block would fail the whole
    message, so nothing that breaks a rule is sent. *)

val data_visualization : Keeper_chat_blocks.chart_block -> (Yojson.Safe.t, string) result
(** The block, or the Slack limit the chart is past
    (https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block). *)

(** What to do with a chart fence that has no closing fence. *)
type open_fence =
  | Hold  (** Leave it, and all after it, out: a stream shows a chart only once it is whole. *)
  | Keep  (** Keep it as code, as the server parser reads it. *)

type split =
  { text : string
        (** The text with each chart and table Slack draws taken out, and a note line
            under each chart fence Slack cannot draw. *)
  ; visuals : Yojson.Safe.t list  (** [data_visualization] and [data_table] in source order. *)
  }

val split : ?block_budget:int -> open_fence:open_fence -> string -> split
(** Rectangular tables that meet Slack's data table limits become sortable
    [data_table] blocks. Other tables retain their Markdown. See
    https://docs.slack.dev/reference/block-kit/blocks/data-table-block/.
    One message takes two charts; a third and later stay code with a note.
    A chart fence whose JSON is not a chart stays code without a note, as
    the server parser keeps it. [split] reads only the text. A stream splits
    each prefix it sends, cut where a word ends, with [Hold], which also
    holds a fence whose closing line has no line break yet; the end of the
    turn splits the answer's first piece with [Keep]; the first text is a
    prefix of the second. *)

val fallback_text : string -> string
(** The text Slack shows for a message in notifications and wherever it
    cannot draw blocks. It keeps all table data and omits drawn charts, or their titles,
    one a line, when nothing else is left. A chart's JSON never shows
    there. *)
