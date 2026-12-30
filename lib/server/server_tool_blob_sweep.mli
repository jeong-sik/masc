(** Deletes the tool results nothing uses, once a day, inside the server.

    {!Tool_blob_sweep} says which those are. The time without use is
    [maintenance.jsonl_retention_days], the window that also prunes the
    tool-call log. Attachments are not looked at: what a person uploaded cannot
    be made again.

    The clock is the mtime of the scan marker, so a restart
    neither skips a day nor scans twice. The scan and the deletion run on a
    thread of {!Systhread_host}'s domain, off the main domain, and their counts
    or error go to the server log. A sweep that raises is logged and the loop
    goes on. A sweep that the end of the server interrupts deletes the rest a
    day later.

    The scan reads the places {!Server_tool_blob_scope.scope} classifies; a
    scan that leaves entries unclassified or sees an unpinnable malformed
    structured reference deletes nothing and logs a warning naming
    them. A file below [tool_calls/] or [wire-capture/] that no store wrote
    does not end the scan: every stored result it names counts as referenced,
    and a warning names the file. *)

val start :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  unit
