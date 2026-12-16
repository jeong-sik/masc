(** What was said on a Keeper's Discord and Slack rows of an activity page.
    The text is read from the Keeper's own record when the page is read and is
    never stored with the activity, so a deleted record leaves no text. *)

val enrich_page : base_path:string -> Yojson.Safe.t -> Yojson.Safe.t
(** Adds [message] to each row whose source was kept. The caller must already
    have limited the page to Keepers whose private record the reader may read.

    - [{"status":"shown", "author", "author_id", "text", "truncated"}]: the
      text is masked with the secrets the Keeper had when it arrived and with
      those it has now, like its conversation, then cut to a preview. It is
      empty when the message had none, such as a lone attachment.
    - [{"status":"missing"}]: the record no longer holds the message.
    - [{"status":"withheld"}]: the record names another Keeper, workspace or
      room than the row.

    A row without a source stays as it was. So does every row of a Keeper whose
    record cannot be read now: the failure is logged and the next read tries
    again. Rows, their order and the cursor never change. *)
