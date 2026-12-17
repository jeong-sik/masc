(** The browsers the operator's waits are pushed to.

    The file is a log: each save and each removal adds one line, under the
    file's lock, and the subscriptions are what the lines add up to. Two
    writers at once both land, and a line that fails to write is taken back
    whole. A last line left without its newline, by a server that stopped
    while writing it, is cut by the next call: no caller was told it was
    saved. *)

val file_name : string
(** [subscriptions.jsonl], mode 0600. *)

type error =
  | Malformed of { path : string; line : int; detail : string }
      (** A whole line that does not read, numbered from 1. Nothing is
          written to a file with one, and [detail] never quotes the line. *)
  | Store_failed of { path : string; detail : string }

val error_to_string : error -> string

val list : dir:string -> (Web_push_subscription.t list, error) result
(** In the order they were saved. *)

val save :
  dir:string ->
  Web_push_subscription.endpoint ->
  Web_push_encryption.subscription_keys ->
  account:string ->
  key_id:string ->
  saved_at:float ->
  (Web_push_subscription.t, error) result
(** A subscription with a new id. One saved before with the same endpoint is
    replaced: a browser has one subscription per push service and server
    key. *)

val delete : dir:string -> string list -> (string list, error) result
(** Removes the subscriptions with these ids and answers the ids that were
    there. An id that is not there writes nothing. *)
