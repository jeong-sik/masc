(** Slack wire limits shared by generated messages and explicitly authored
    Block Kit. Slack's pages say "characters" and not which unit, and most
    emoji are one code point and two UTF-16 units.

    Text that masc cuts or draws by itself is counted in UTF-16 units
    ({!utf_16_units}, {!cut}), the larger number, so it fits whichever unit
    Slack means. So is every chart and table.

    A check that can only refuse counts other text in code points
    ([String_util.utf8_length]), the smaller number: it also reads posts that
    were approved earlier, questions already in Slack and messages that Slack
    took, and must not turn one of them away for the larger number. Button
    values are counted in bytes. *)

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

val image_url_chars : int
val alt_text_chars : int
(** 3,000 and 2,000: the [image_url] and the [alt_text] of an [image] block
    (https://docs.slack.dev/reference/block-kit/blocks/image-block). *)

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

val character_units : Uchar.t -> int
(** The UTF-16 units of one character: 1 or 2. *)

val utf_16_units : string -> int
(** The UTF-16 units of a whole text. *)

val cut : limit:int -> string -> string
(** The first characters of a text, up to [limit] UTF-16 units. A character is
    never cut in half. *)
