(** The messages an AG-UI [MESSAGES_SNAPSHOT] declares for a Keeper's
    conversation (RFC-agui-1-0-conformance D3 「행 → 메시지」). *)

val messages_of_rows : Keeper_chat_store.chat_message list -> Ag_ui.snapshot_message list
(** One message per row a reader sees ({!Keeper_chat_store.conversation_rows}),
    in row order, each under its row id.

    - [User], [Assistant], [System] rows keep their text. Attachments, audio
      and blocks are not carried, so a row with no text gives no message.
    - A [System] row of an approval step ([approval_lifecycle]) is left out:
      its text is empty and a 1.0 client does not approve.
    - A [Tool] row is an assistant message with one tool call: the call's id is
      the row id, as no provider id names a message on this wire (D2); its
      name is the row's [tool_call_name] and its arguments the row's text.
    - [Request_failure] rows are left out: a 1.0 message has no place for a
      failure, and the run's own failure is its [RUN_ERROR]. *)
