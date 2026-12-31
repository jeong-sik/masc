(** What an [addon_output] or [exact_request] pointer names, read back from the
    Lane store.

    A cable carries the pointer and no content. An Add-on's committed
    observation and the result of a finished action are records the Lane
    store never rewrites, so the reader takes the one the pointer's revision
    names, whatever the Add-on committed after it.

    The event names the Add-on and the output, and its pointer's revision is
    {!Patchbay_addon_chain.observation_revision} of an instance and a
    sequence. Nothing else keeps those two, so the commit is looked for among
    the installation's instances from each one's newest commit down. A
    deliberation starts moments after the commit it is about, and the walk
    hashes a short string per step and reads no file.

    Reads are made as the operator: only a deliberation and a walk read a
    pointer, and only an operator's patch holds a cable into either.

    @stability Evolving *)

type failure =
  | Absent of string
      (** No retained record is at the pointer's revision. *)
  | Unreadable of string
      (** The Lane store or a record in it could not be read, or the record
          is not open to the operator. *)

val read :
  config:Workspace.config ->
  event:Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.payload_ref ->
  (Yojson.Safe.t option, failure) result
(** The record [pointer] names on [event]. For an output an Add-on committed:
    the rows of that commit the output's port selects. For a finished action:
    the result the worker confirmed. [Ok None] when [event] is neither.

    The read blocks on files and runs off the caller's fiber. *)

type asked = {
  request : Lane_addon_exact.request;
  schema : Yojson.Safe.t;  (** What the host checks the answer against. *)
}

val read_exact_request :
  config:Workspace.config ->
  event:Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.payload_ref ->
  (asked option, failure) result
(** The exact request [event] rings for. The record is found by the event's
    source and subject, and must be the one [pointer] names, digest included.
    The schema is the running installation's. [Ok None] when [event] is no
    exact request. Runs off the caller's fiber as {!read} does. *)
