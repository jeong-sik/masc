(** The Discord embeds that the text of an answer calls for. *)

val of_text : string -> Discord_rest_client.embed list
(** One for each image, link, code block and Mermaid diagram of the text. The
    message already carries its paragraphs, lists, callouts and tables, and
    images, links and voice also have projections of their own
    ({!Keeper_chat_discord_media}). *)
