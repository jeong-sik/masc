(** Runs {!Tool_blob_sweep.observe} inside the server once a day. The scan
    records what a deleting sweep would delete and deletes nothing: no tool
    blob and no attachment.

    It does not run {!Tool_blob_sweep.reclaim} because some blob references
    that reach a model are held by no durable record the scan reads, so the
    scan can count a blob the model may still read as unreferenced:
    - the markers for demoted tool results in input sent to a CLI or ACP
      lane. The copy that carries them is never persisted (the last paragraph
      on [Keeper_model_input_demotion.materialize]), and the vendor session
      can keep the marker after MASC stops writing that blob again;
    - the markers that [Keeper_own_recent_actions] and [Keeper_recent_work]
      make while a request is assembled;
    - the full text of a web fetch. The model gets the digest as plain text,
      and the scope classifies [artifacts/web-fetch] as writing no reference.

    [reclaim] also runs {!Tool_blob_sweep.sweep_attachments}, so the server
    does not run the attachment sweep either. Before the server deletes
    again, these references have to be held by durable records. The scan
    reads committed journal events but cannot see markers held only by a
    live client.

    The clock is the mtime of the scan marker, so a restart
    neither skips a day nor scans twice. The scan runs on a thread of
    {!Systhread_host}'s domain, off the main domain, and its report or error
    goes to the server log. A scan that raises is logged and the loop goes on.
    The scan reads the places {!Server_tool_blob_scope.scope} classifies; a
    scan that leaves entries unclassified or sees an unpinnable malformed
    structured reference names nothing deletable and logs a warning naming
    them. A file below [tool_calls/] or [wire-capture/] that no store wrote
    does not end the scan: every stored result it names counts as referenced,
    and a warning names the file. *)

val start :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  unit
