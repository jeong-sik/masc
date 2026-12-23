(** Slack wire limits shared by generated messages and explicitly authored
    Block Kit. Plain message text uses Unicode code points. Charts and
    tables use UTF-16 units and button values use bytes to stay within
    the platform limits. *)

val session_title_chars : int
(** Shared by initial titles and explicit renames.
    https://docs.slack.dev/reference/methods/agents.sessions.setStatus/
    https://docs.slack.dev/reference/methods/agents.sessions.rename/ *)

val markdown_text_chars : int
(** 12,000: the [markdown_text] of [chat.postMessage]
    (https://docs.slack.dev/reference/methods/chat.postMessage). *)

val section_text_chars : int
(** 3,000: the [text] of a [section] block
    (https://docs.slack.dev/reference/block-kit/blocks/section-block). *)

val button_value_chars : int
(** 2,000: the [value] of a button element
    (https://docs.slack.dev/reference/block-kit/block-elements/button-element). *)

val charts_per_message : int
(** Data visualizations in a message. Home tabs have a different limit.
    https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block/ *)

val max_columns : int
val table_rows : int
val table_chars : int
val data_table_rows : int
val data_table_chars : int
val data_table_page_size : int
(** Rows include the header. Both text budgets apply across a message.
    https://docs.slack.dev/reference/block-kit/blocks/table-block/
    https://docs.slack.dev/reference/block-kit/blocks/data-table-block/ *)

val utf_16_units : string -> int
(** Keep the existing conservative counting policy on generated tables
    and charts when checking explicitly authored ones. *)
