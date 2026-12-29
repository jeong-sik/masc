(** What was said on a Keeper's Discord and Slack rows of an activity page.
    The text is read from the Keeper's own record when the page is read and is
    never stored with the activity, so a deleted record leaves no text. An
    inbound row reads the Keeper's external-attention item; a reply or a post
    reads the row it wrote to the Keeper's conversation. *)

val enrich_page : base_path:string -> Yojson.Safe.t -> Yojson.Safe.t
(** Adds [message] to each row whose source was kept. The caller must already
    have limited the page to Keepers whose private record the reader may read.

    - [{"status":"shown", "author", "author_id", "text", "truncated"}]: the
      text is masked with the secrets the Keeper had when it arrived and with
      those it has now, like its conversation. HTTP queries and fragments
      are hidden before the preview cut and in the full text. It is
      empty when the message had none, such as a lone attachment. It holds
      the line per file the gateway adds for the Keeper only for a message
      recorded before files were listed, which has no [attachments]. A reply or a
      post has no author. [writer] is ["sender"] on an inbound row, whose
      author names the sender, ["keeper"] on a reply or post the Keeper wrote,
      and ["operator"] on a reply an operator wrote from the dashboard and sent
      on the Keeper's account. A post and an inbound message
      add [attachments], the files sent as [{"name", "media_type", "bytes"}],
      each value [null] where the service gave none; a row without the field
      did not record its files.
      [context] optionally identifies a thread or conversation using a stable
      opaque id. [blocks] contains display-only text, labels, tables, charts,
      code and links. [media] lists canonical attachment references verified
      against the original message, the Keeper and the live store. All three
      are reconstructed on read. No trace, action payload, inline bytes,
      voice playback token or provider download URL is a media reference.
      [bot_thread_replies] on a shown Slack request identifies the message
      that consumed a thread's bot allowance. It lists transport outcomes
      of replies to that exact operation on this authorized page. An empty
      list gives no evidence about delivery. Omitted on full text reads.
    - [{"status":"missing"}]: the record no longer holds the message, or a
      reply's answer is not written yet.
    - [{"status":"withheld"}]: the record names another Keeper, workspace,
      room or service than the row, or two conversation rows share the id.

    A row without a source stays as it was. So does every row of a Keeper whose
    record cannot be read now: the failure is logged and the next read tries
    again. Rows, their order and the cursor never change. *)

val full_message :
  id:string -> base_path:string -> readers:External_activity.owner list ->
  (Yojson.Safe.t, External_activity.error) result
(** Read the single visible receipt and its current source. The text has
    the same masks as the feed, with original spacing and no preview cut.
    No media, blocks or other rows are hydrated by this text-only read. *)
