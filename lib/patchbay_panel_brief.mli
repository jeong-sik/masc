(** What a deliberation started by a patch cable is given to read: the records
    the event points at, as they are when the deliberation starts.

    A cable carries pointers and no text ({!Patchbay_producer}), so the
    prompt is made here. A Task, a Goal with its latest transition note and the
    verdict on its current criterion, a Board post with its newest
    comments ({!Board.Comment_page.newest}), the public output of an earlier model flow, the
    body a signed webhook received, the output an Add-on committed and the
    result of an action it finished are read as text. A pointer of any other kind is named by its kind, id and revision.

    The Task may have moved to the archive since this event was queued.
    Both a walk and a deliberation read it there by the same Task id.
    They receive its completion criteria and required evidence. A rejection
    includes the reason from the committed transition and any recorded
    flaws for the verification the event names. Other rejections, private
    evaluator reads and the contents of submitted files stay out.

    An Add-on's output is read at the revision the pointer names
    ({!Patchbay_addon_evidence}): the commit the event is about, whatever the
    Add-on committed after it.

    An exact request an Add-on asks is read as its system text, its messages
    with their roles, and the schema the host checks the answer against. It can
    hold what no Keeper may see, such as a quiz's answer key, so only a cable
    from [out.exact:<output>] brings it here.

    A Board post is read as a reader the Board names nowhere, who opens every
    post but a Direct one.

    @stability Evolving *)

(** Why a pointer's record gave no text. *)
type cause =
  | Record_absent
      (** Nothing is stored under the pointer's id, or it is a Direct post,
          or the Lane store holds no Add-on record at the pointer's
          revision. *)
  | Record_unreadable
      (** The store could not be read, or the deliberation or the exact
          request the pointer names is not at the revision it names, or that
          request holds images, which a text prompt cannot show. The log has
          the detail. *)
  | Kind_unread
      (** Nothing reads this kind of pointer as text, and the event carries
          no pointer of a kind that is. *)

val cause_to_string : cause -> string

type unread = {
  pointer : Patchbay_first_class.payload_ref;
  cause : cause;
}

val read :
  config:Workspace.config ->
  headline:string ->
  event:Patchbay_signal.trigger_envelope ->
  ?rejection:Patchbay_task_input.rejection ->
  Patchbay_first_class.payload_ref ->
  Patchbay_first_class.payload_ref list ->
  (string, unread) result
(** The prompt for [event], which carries the given pointers, the first and
    the rest: [headline], then what each one names. [Error] names the first
    pointer whose record gave no text. *)
