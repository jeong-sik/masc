val auditor : base_path:string -> unit -> unit
(** [auditor ~base_path] is one pass of {!Keeper_chat_journal_audit.sweep} over
    the turns of the last two hours. Whether a turn still runs is the chat
    operation registry's answer. A turn whose journal and transcript differ is
    counted and logged.

    An incomplete audit is counted separately and retried while its journal
    remains available, including beyond the initial discovery window. *)
