(** Slack's own limits on what one message may carry, in Slack's
    characters. Slack refuses or cuts a value past them; masc cuts or
    refuses first. masc counts text in Unicode code points and a button
    value in bytes, which is never fewer. A limit masc writes in one module
    only stays there. *)

val markdown_text_chars : int
(** 12,000: the [markdown_text] of [chat.postMessage]
    (https://docs.slack.dev/reference/methods/chat.postMessage). *)

val section_text_chars : int
(** 3,000: the [text] of a [section] block
    (https://docs.slack.dev/reference/block-kit/blocks/section-block). *)

val button_value_chars : int
(** 2,000: the [value] of a button element
    (https://docs.slack.dev/reference/block-kit/block-elements/button-element). *)
