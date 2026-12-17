(** A locked private-file transaction of {!Fs_compat}, with every failure as a
    value. Both Web Push files go through it. *)

val dir_name : string
(** [web_push]: the folder under the workspace's [.masc] folder that holds the
    VAPID key and the subscriptions. *)

val run :
  path:string ->
  (unit -> ('a, Fs_compat.durable_append_error) Fs_compat.private_file_transaction_outcome) ->
  ('a, string) result
(** The transaction's own value, or why it failed. A transaction that cannot
    make the folder or open the file raises [Sys_error] or [Unix_error]; those
    come back as [Error] too. A descriptor that settled late after a
    transaction that succeeded is logged, and the value is kept: the file
    holds what the transaction decided. *)
