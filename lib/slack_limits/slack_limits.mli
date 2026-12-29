(** Slack wire limits shared by generated messages and explicitly authored
    Block Kit. Slack's pages say "characters" and not which unit, and most
    emoji are one code point and two UTF-16 units.

    Text that masc cuts or draws by itself is counted in UTF-16 units
    ({!utf_16_units}, {!cut}), the larger number, so it fits whichever unit
    Slack means. So is every chart and table.

    A check that can only refuse counts other text in code points
    ([String_util.utf8_length]), the smaller number: it also reads posts that
    were approved earlier, questions already in Slack and messages that Slack
    took, and must not turn one of them away for the larger number. *)

val message_blocks : int
val block_id_chars : int
val heading_chars : int
val section_fields : int
val section_field_chars : int
val context_elements : int
val image_title_chars : int
val card_body_chars : int
val card_actions : int
val carousel_cards : int
val plan_tasks : int
val actions : int
val context_actions : int
(** Message and text object limits.
    https://docs.slack.dev/reference/block-kit/blocks/
    https://docs.slack.dev/reference/block-kit/blocks/section-block/
    https://docs.slack.dev/reference/block-kit/blocks/header-block/
    https://docs.slack.dev/reference/block-kit/blocks/context-block/
    https://docs.slack.dev/reference/block-kit/blocks/card-block/
    https://docs.slack.dev/reference/block-kit/blocks/carousel-block/
    https://docs.slack.dev/reference/block-kit/blocks/plan-block/
    https://docs.slack.dev/reference/block-kit/blocks/actions-block/
    https://docs.slack.dev/reference/block-kit/blocks/context-actions-block/ *)

val session_title_chars : int
(** Shared by initial titles and explicit renames.
    https://docs.slack.dev/reference/methods/agents.sessions.setStatus/
    https://docs.slack.dev/reference/methods/agents.sessions.rename/ *)

val markdown_text_chars : int
(** 12,000: the [markdown_text] of [chat.postMessage]
    (https://docs.slack.dev/reference/methods/chat.postMessage). *)

val text_object_chars : int
(** The default text object limit, unless a field specifies a smaller one.
    https://docs.slack.dev/reference/block-kit/composition-objects/text-object/ *)

val static_options : int
val choice_options : int
val overflow_options : int
val option_label_chars : int
val option_value_chars : int
val option_url_chars : int
(** Static menus, groups, radio buttons, checkboxes and overflow menus.
    https://docs.slack.dev/reference/block-kit/composition-objects/option-object/
    https://docs.slack.dev/reference/block-kit/composition-objects/option-group-object/
    https://docs.slack.dev/reference/block-kit/block-elements/select-menu-element/
    https://docs.slack.dev/reference/block-kit/block-elements/radio-button-group-element/
    https://docs.slack.dev/reference/block-kit/block-elements/checkboxes-element/
    https://docs.slack.dev/reference/block-kit/block-elements/overflow-menu-element/ *)

val input_label_chars : int
(** Labels and hints. https://docs.slack.dev/reference/block-kit/blocks/input-block/ *)

val section_text_chars : int
(** 3,000: the [text] of a [section] block
    (https://docs.slack.dev/reference/block-kit/blocks/section-block). *)

val video_credit_chars : int
val video_text_chars : int
(** Video credits use fewer than 50 characters, titles and descriptions
    fewer than 200. https://docs.slack.dev/reference/block-kit/blocks/video-block/ *)

val button_label_chars : int
val button_url_chars : int
val button_prompt_chars : int
val button_disabled_reason_chars : int
val button_value_chars : int
(** 2,000: the [value] of a button element
    (https://docs.slack.dev/reference/block-kit/block-elements/button-element). *)

val image_url_chars : int
val alt_text_chars : int
(** 3,000 and 2,000: the [image_url] and the [alt_text] of an [image] block
    (https://docs.slack.dev/reference/block-kit/blocks/image-block). *)

val charts_per_message : int
val chart_title_chars : int
val chart_axis_label_chars : int
val chart_name_chars : int
val chart_series : int
val chart_points : int
val chart_slices : int
(** Data visualizations in a message. Home tabs have a different limit.
    https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block/ *)

val max_columns : int
val table_rows : int
val table_chars : int
val data_table_min_rows : int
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
