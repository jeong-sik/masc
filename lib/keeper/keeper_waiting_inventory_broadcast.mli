(** Invalidate the dashboard Keeper waiting-inventory read model after a
    durable queue mutation. The event carries no queue rows or revision ID;
    consumers in the matching workspace re-read the authoritative inventory. *)

type source = Chat_operation | Event_queue | Approval_count | Approval_detail

val source_to_string : source -> string
val source_of_string_opt : string -> source option

val changed : keeper_name:string -> source:source -> unit
