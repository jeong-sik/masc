(** Runtime_model_input_tail_window — bounded transmission view over
    provider-bound conversation history (#26544, #26551).

    [project] keeps only the most recent atoms of the message list that AGENT_CORE
    is about to send to a provider. One atom is either an organic [User]
    message or an [Assistant] message together with the [Tool] messages that
    answer it, so a cut can never separate a tool result from the tool call
    that produced it. Durable agent state and checkpoints are untouched: AGENT_CORE
    applies a [model_input_projection] to the provider-bound copy only
    ({!Runtime_agent_context.config.model_input_projection}).

    The cut is chosen by measured bytes against the target's declared request
    capacity, not by atom count. An atom count cannot bound a request because
    atom weight is not uniform: live checkpoints on 2026-08-04 measured 0.3KB
    to 8.7KB per atom across the fleet, so a window sized for the light end
    transmits an over-capacity request at the heavy end (#26551).

    Cut placement is quantized to whole windows where the budget allows: the
    cut lands on the first atom opened at or after a message number that is a
    multiple of {!messages_per_window}, the earliest such atom whose remaining
    history fits, so the transmitted prefix stays byte-identical while the
    conversation grows inside one window, which preserves provider
    prompt-cache reuse between jumps (#26535 measured the alternative: a
    per-turn sliding cut changes the prefix on every request). When no
    quantized cut fits, an exact cut is used instead — correctness outranks
    cache reuse.

    Two properties of that quantization are worth stating because they are
    costs, not guarantees. History growth moves the cut in one direction
    only, but the budget also depends on inputs that shrink: pinned context
    is re-assembled each turn, so a smaller pinned block can move the cut
    back and change the prefix once. The cost of that is a cache miss, never
    a refusal. And because a window is a fixed message count against a byte
    budget, a jump can free far more room than it needed — a keeper whose
    atoms are heavy transmits well under its budget right after a jump and
    refills toward it, the same sawtooth an atom-count window had, now
    bounded in the unit the target actually refuses on.

    Messages carrying AGENT_CORE per-request turn context ([System_context] or
    ephemeral [Outside_context]) are never counted as atoms and never dropped;
    those carriers are re-assembled fresh each request by the keeper hooks and
    must survive the cut. When the cut leaves a
    non-[User] message at the head of the transmitted history, a constant
    synthetic [User] preamble is prepended so providers that require a
    [User]-first conversation accept the request; being constant, it does not
    perturb the quantized prefix. Both are charged against the budget before
    any atom is considered, because no cut can remove them. *)

val messages_per_window : int
(** Window quantum for cut placement, in message numbers. This bounds how
    often the transmitted prefix changes; it does not bound the request size
    — {!project} does that from measured bytes. On production checkpoints
    (2026-12-11, 507,043 messages) an atom averaged 1.8 messages, and in the
    newest 3,000 messages of each session 60 atoms spanned 80, 113 and 120
    messages at p10, p50 and p90, so 120 keeps a jump about as rare as the
    60-atom window it replaces. *)

val preamble_marker_key : string
(** Metadata key tagging the synthetic preamble message, so a captured
    request distinguishes the marker from organic history. The preamble
    exists only in the transmitted copy; nothing writes it to durable
    state. *)

val is_extra_context : Agent_core.Types.message -> bool
(** Whether the per-turn context assembler authored the message as the
    host-owned [System_context] carrier. Such a message is {!Pinned} (never
    counted as a durable history atom), and a request carrying it opens a turn
    and is not a sample of the carried history's size. Ephemeral
    [Outside_context] carriers use {!is_outside_context} instead, so post-tool
    rounds carrying [Completion_authority] on [Outside_context] remain ledger
    samples and do not reopen a turn mid-flight. The Librarian working state
    is not this context; see {!is_working_state}. *)

val is_outside_context : Agent_core.Types.message -> bool
(** Whether the message is an ephemeral per-request [Outside_context] carrier.
    Such a message is {!Pinned} (never counted as a durable history atom and
    preserved across tail cuts) without marking the request as
    {!is_extra_context}. *)

val working_state_marker_key : string
(** Metadata key tagging the Librarian working state that opens a
    summarized range. Distinct from the per-turn context carrier's tag: the
    provenance check over a request expects exactly one carrier, appended by
    AGENT_CORE, while the working state is composed by the range. The
    message exists only in the transmitted copy; nothing writes it to
    durable state. *)

val working_state_metadata : Agent_core.Types.metadata
(** The metadata a working-state message carries: {!working_state_marker_key}
    alone. *)


val is_working_state : Agent_core.Types.message -> bool
(** Whether the message carries {!working_state_marker_key} under any value.
    Such a message is {!Pinned}. *)

val compaction_anchor_marker_key : string
(** Metadata key tagging an immutable anchored compaction summary message
    ({!Keeper_compaction}). Treated as {!Pinned} so it survives every provider
    tail cut and supersedes the static omission preamble. *)

val compaction_anchor_metadata : Agent_core.Types.metadata
(** The metadata a compaction-anchor message carries:
    {!compaction_anchor_marker_key} alone. *)

val is_compaction_anchor : Agent_core.Types.message -> bool
(** Whether the host marked the message as a compaction summary. *)

val opens_atom : Agent_core.Types.message -> bool
(** Whether the message opens an atom in any list that holds it: [User] and
    [Assistant] messages do, unless the message is pinned or joins the atom
    before it as a [Historical_system_context] row does. A list whose first
    message opens an atom numbers its atoms as the end of any longer list it
    is the end of. *)

type label =
  | Pinned
      (** Survives every cut: [System] entries other than historical
          context, per-request context carriers ([System_context] and
          [Outside_context]), and the Librarian working state, all
          re-assembled fresh each request. *)
  | Atom of int  (** Zero-based index of the atom this message belongs to. *)

val annotate
  :  Agent_core.Types.message list
  -> (Agent_core.Types.message * label) list * int
(** Label every message with its atom index, in order, and return the atom
    count. [User] and [Assistant] open a new atom; [Tool] joins the atom of the
    assistant that issued the call, so both sides of a tool exchange always
    share one label. A [Historical_system_context] row joins the atom it
    follows, whatever role it was stored with, so a cut never keeps it
    without the user or tool span it was sent after.

    Exported because the atom is now a shared unit of the projection pipeline
    rather than a private detail of the cut: a stage that runs before
    {!project} and needs to reason about age must use the same labelling, and
    a second implementation of it would let the two stages disagree about
    where an atom begins. *)

type openings
(** The message that opens each atom of one list of messages, from one
    application of {!annotate}, and the message number of the list's first
    message. Building it hashes no message. *)

val openings : Agent_core.Types.message list -> openings
(** [openings history] for a whole history: its first message is message
    number 0. *)

val openings_from : first_message:int -> Agent_core.Types.message list -> openings
(** [openings_from ~first_message messages] for a list whose first message is
    message number [first_message], as a checkpoint tail is (RFC
    keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3c2). Atom indexes
    count from the list's first atom; message numbers count from the whole
    history's first message. The list must start on a message that opens an
    atom, or a pinned one, for its atoms to be the whole history's. *)

val openings_atom_count : openings -> int
(** The history's atom count, as {!annotate} gives it. *)

val opening_message : openings -> int -> Agent_core.Types.message option
(** The message that opens atom [atom]; [None] when the list has no such
    atom. *)

val opening_digest : openings -> int -> string option
(** {!atom_opening_digest} of the history [openings] was built from. *)

val opening_witness : openings -> int -> Model_input_front.Stored.witness option
(** The message number of the message that opens atom [atom] — the count of
    the history's messages before it — with {!opening_digest} of that atom.
    [None] when the history has no such atom. This is how a turn record
    names a position (RFC keeper-checkpoint-cost-follows-what-a-turn-touches
    §4 S3): an atom index counts from whatever history a reader holds, and a
    message number names the same message on any later history that keeps
    the messages before it. *)

val atom_opened_by : openings -> message:int -> int option
(** The atom whose opening message is message number [message]; [None] when
    that message opens no atom of this history, or the history is shorter.
    The inverse of {!opening_witness}'s position. *)

val message_of_position : openings -> int -> int option
(** The message number that names position [atom]: the number of the message
    that opens that atom, or for the end position, the atom count, the number
    just past the newest atom's opener (the list's first number when it opens
    no atom). The end is not the list's end: trailing pinned rows, such as a
    turn's carriers, are not counted. [None] for any other index. A position named
    this way outlives the list: {!position_of_message} turns it back into an
    atom index of any later list that holds the same messages, whatever its
    first message. *)

type message_position =
  | Before_list  (** The number is below the list's first message. *)
  | Position of int
      (** The atoms the list opens before that message: the position the
          number names. A message that joins an atom names the next atom's
          position. *)
  | Past_list  (** The number is past the list's end. *)

val position_of_message : openings -> int -> message_position
(** Where message number [message] falls on the list. {!message_of_position}
    round-trips through [Position]. *)

val atom_opening_index
  :  Agent_core.Types.message list
  -> int * (int -> string option)
(** The atom count and opening-digest lookup from one application of
    {!annotate}. The lookup has the same bytes, bounds and lazy encoding as
    {!atom_opening_digest}: constructing the index hashes no message. *)

val atom_opening_digest
  :  Agent_core.Types.message list
  -> int
  -> string option
(** [atom_opening_digest history atom] is the SHA-256 hex of the message that
    opens atom [atom] of [history], as {!annotate} numbers the atoms: the
    first message labelled with that index. [None] when [history] has no
    such atom. The digest always includes the explicit typed message origin.

    A carried position is this index together with this digest (RFC
    keeper-context-window-in-tokens §10.4): the index alone cannot tell a
    history whose unsaved tail was dropped from one that restarted, or one
    whose opening message a checkpoint purge rewrote, and the digest can. Only the opening message is hashed, so a
    [Tool] message that later joins the same atom leaves the position as it
    was. The bytes hashed are {!Agent_core.Checkpoint.message_to_json} of
    that message, the durable encoding, so [history] must be the checkpoint
    history before any wire projection or tool-result demotion.

    Apply it to [history] once and keep the lookup: the labelling runs at
    that application, and each lookup encodes and hashes a single
    message. *)

val openings_first_message : openings -> int
(** The message number of the list's first message in the whole history. *)

val openings_message_end : openings -> int
(** The message number just past the list's last message: the count of
    messages up to the list's end in the whole history. *)

val atom_at_or_after : openings -> message:int -> message_position
(** Where message count [message] falls in the atom vocabulary: [Position]
    of the first message at or after it that is not pinned, which for a count
    that ends on a [Tool] message or a historical context row is the atom
    that message joins, or the atom count when no such message follows.
    [Before_list] for a count before the list's first message, [Past_list]
    for one past its end. {!first_atom_at_or_after} on a list that may start
    past message 0. *)

val sends_from : openings -> first_atom:int -> int
(** The message number a request that starts at atom [first_atom] sends
    from: just past the last message labelled below [first_atom], so the
    pinned rows between it and the first sent atom count as sent. The list's
    first message number when the request leaves out none of the list. *)

val first_atom_at_or_after
  :  Agent_core.Types.message list
  -> message_index:int
  -> int
(** Atom index of the first atom whose message sits at or after
    [message_index]; the atom count when none does. {!atom_at_or_after} on a
    whole history, which starts at message 0.

    Converts a position in the message list into the atom vocabulary the cut
    and the demotion boundary both speak. A caller that knows a boundary as a
    message count — how many messages a turn was seeded with, say — cannot use
    that number directly: pinned messages are not atoms, and a [Tool] message
    belongs to the atom its [Assistant] opened, so the two indices drift apart.
    Kept here so the conversion uses the same labelling as the cut rather than
    a second reading of where an atom begins. *)

type measured_history
(** Scalar byte measurements for one exact transmitted history. The value
    retains neither messages nor the measurement callback. It belongs to that
    history's next/floor calculation, before any later source projection. *)

val measure_history
  :  measure_message_bytes:(Agent_core.Types.message -> int)
  -> Agent_core.Types.message list
  -> measured_history
(** Measure every list occurrence once, in input order, then measure the
    canonical omission preamble once when the history has an atom. Already
    materialized preambles count toward the rejected size but not the atoms.
    The callback must give the stable byte size of this message rendering;
    its exceptions propagate in occurrence order. No value-equality cache
    coalesces distinct encodings, including signed zero. *)

val measured_bytes : measured_history -> int
(** Sum of the original history's measured occurrences, including any
    materialized preamble. *)

val next_shrink_capacity_bytes
  :  ?allow_empty_history:bool
  -> target_capacity_bytes:int
  -> measured_history
  -> int option
(** Choose a smaller projection capacity at an atom boundary of the measured
    history. [None] means there is no smaller structural view.

    [allow_empty_history=false] preserves the newest atom. When explicitly
    [true], a caller that carries the current goal outside the history may use a
    zero-prior-history floor after every atom boundary has been exhausted.

    The returned capacity is never below the bytes required by pinned
    messages, the synthetic preamble, and the newest atom, and it is strictly
    smaller than the exact rejected window after synthetic framing is
    charged. Candidate views are tried largest first: every atom boundary at
    or below [target_capacity_bytes], then the newest atom alone, then the
    empty history when allowed; the first that frames strictly smaller is the
    answer, and [None] means none does. A boundary can fail that test while a
    deeper one passes: dropping only the oldest atom saves less than the
    preamble the cut adds when that atom is shorter than the preamble
    encoding (#33217). Thus applying {!project} cannot replace a size-driven
    refusal with an equal or larger request. *)

val minimum_capacity_bytes : measured_history -> int option
(** Return the exact measured capacity of the zero-prior-history view: pinned
    messages plus the omission preamble. [None] means the measured history has no
    shrinkable atom or the framed floor is not strictly smaller than the
    rejected view. Callers must pass [allow_empty_history=true] to {!project}
    when applying this capacity. *)

type budget_error =
  | Reservation_exceeds_capacity of
      { capacity_bytes : int
      ; reserved_bytes : int
      ; undroppable_bytes : int
      }
      (** The caller's reservation plus the messages no cut can remove
          already fill the target's capacity, so no history can be
          transmitted. Dropping atoms cannot resolve this, which is why it is
          refused rather than cut further. *)
  | Newest_atom_exceeds_available of
      { available_bytes : int
      ; newest_atom_bytes : int
      }
      (** A single atom is larger than the whole history budget. Splitting it
          would separate a tool result from its call, so the request is
          refused instead. *)

type projection =
  { messages : Agent_core.Types.message list
  ; dropped_atoms : int
        (** Exact raw-history cut chosen for [messages]. Describes this cut and
            nothing else: the stage that rewrites historical bytes used to
            anchor its own boundary here, and now chooses one from the
            conversation's structure instead, so a reader must not take this as
            a boundary anyone else is required to share. *)
  ; atom_count : int
        (** Atoms the input history contained, before the cut. [atom_count -
            dropped_atoms] is what the provider receives. Both are reported
            because a share is not recoverable from the transmitted list alone:
            the dropped atoms leave no trace in [messages], so an observer
            given only the result cannot tell a keeper that transmitted all of
            a short history from one that transmitted the tail of a long one.
            Pinned messages are not atoms and are counted in neither. *)
  }

type window_observation =
  { transmitted_atoms : int
  ; model_input_front : Model_input_front.Stored.t
        (** The oldest carried atom ({!carried_front}), or the witnessed end
            when no atom rides. *)
  }
(** How much of a history one projection carried, kept without the messages so
    an observer can hold it for the length of a turn. *)

val carried_front : openings -> first_atom:int -> Model_input_front.Stored.t option
(** How a record names the range a request carried from atom [first_atom] of
    this list: [From_first_atom] when the request skipped nothing of the
    history, [At_atom] otherwise. A list that starts past message 0 skipped
    the messages before it, so its atom 0 is an [At_atom] too. [None] when
    the list has no such atom. *)

val observe : openings -> projection -> window_observation option
(** [observe openings projection] pairs what [projection] transmitted with
    the list [openings] was built from, the history the request was cut from,
    and names the front it carried from ({!carried_front}). A zero-atom
    transmission reports [After_history] with the last offered atom's
    witness, or [Empty_history] when the list itself is empty. [None] means a
    required witness could not be read; empty carriage is an observation and
    replaces the preceding attempted range.

    The atom count is read off [openings] and not off [projection] because a
    projection only knows the list it was handed. The demotion pipeline cuts,
    materializes, and on a storage failure re-cuts the surviving sublist —
    and that last projection's own [atom_count] is the size of the sublist,
    not of the turn's history. Reading the denominator from it inflates the
    share by whatever the earlier cuts already removed: a keeper that reached
    over 800 of 5,000 atoms would report 800 of 1,000 (illustrative shape,
    not a measured trace). *)

val budget_error_to_string : budget_error -> string
(** Diagnostic rendering carrying the measured values. *)

val budget_error_to_core_error : budget_error -> Agent_core.Error.t
(** The [Error] payload of an [Agent_core.Agent.model_input_projection], which
    aborts the turn before request measurement or dispatch.

    Both constructors are named [Api (ContextOverflow _)]: each says this
    candidate's declared ceiling cannot carry the turn, which is a
    per-candidate capacity bound rather than a defect in the request, and the
    lane loop already treats that constructor as grounds to try the next
    candidate. [limit] is [None] — it is a token count and this window
    measures bytes. *)

val project_with_drop_from
  :  first_message:int
  -> ?allow_empty_history:bool
  -> ?window_messages:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> capacity_bytes:int
  -> reserved_bytes:int
  -> Agent_core.Types.message list
  -> (projection, budget_error) result
(** The canonical projection result, including the exact atom cut selected
    from the unmodified input. [messages] is physically the input list when
    it leaves nothing out: [dropped_atoms = 0] on a list from message 0.
    [first_message] is the message number of the list's first unpinned
    message. A tail cut at its first atom still leaves out the messages
    before it, and takes the preamble as {!project_from_atom} says. The
    quantized grid counts unpinned messages from message 0 of the whole
    history, so a list that starts later and the whole history it ends offer
    the same cuts from the list's first grid line on.
    A list whose first message is off the grid does not offer its atom 0: it
    is cut back to its first grid candidate even when it fits whole, so
    [dropped_atoms] cannot tell whether an earlier cut would have fit. *)

val grid_line_at_or_below : quantum:int -> int -> int
(** [grid_line_at_or_below ~quantum message] is the last line of the grid of
    [quantum] messages at or before message number [message]. A tail that
    starts there or earlier offers every cut the whole history offers from
    that line on, so a position at or past [message] is placed against the
    lane's own cut as the whole history places it. *)

val project_with_drop
  :  ?allow_empty_history:bool
  -> ?window_messages:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> capacity_bytes:int
  -> reserved_bytes:int
  -> Agent_core.Types.message list
  -> (projection, budget_error) result
(** {!project_with_drop_from} on a list whose first message is message 0: a
    whole history, or a range whose grid is counted from its own start. *)

val project
  :  ?allow_empty_history:bool
  -> ?window_messages:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> capacity_bytes:int
  -> reserved_bytes:int
  -> Agent_core.Types.message list
  -> (Agent_core.Types.message list, budget_error) result
(** [project ~measure_message_bytes ~capacity_bytes ~reserved_bytes messages]
    returns the most recent suffix of [messages] whose measured size fits
    [capacity_bytes - reserved_bytes], with pinned messages preserved in
    place.

    [capacity_bytes] is the target's declared request-body cap. MASC does not
    own provider serialization, so [reserved_bytes] is the caller's account
    of every request byte that is not conversation history — tool schemas,
    system prompt, and an allowance for the provider-specific fields MASC
    cannot measure. Under-reserving does not corrupt state: the provider
    refusal stays typed, and the next assembly re-measures.

    [measure_message_bytes] is injected rather than fixed here because the
    canonical message encoder lives above this library. It must be the same
    encoder for every message of one call; exact agreement with the
    provider's own serializer is not required, since [reserved_bytes] carries
    that allowance.

    By default the newest atom is mandatory. [allow_empty_history=true] is for
    bootstrap callers whose current goal is carried outside [messages]; when
    no prior atom fits, the projection may retain only pinned messages and the
    omission preamble.

    Never raises. Returns the input list physically unchanged when the whole
    history fits (including the empty list), so a request that needs no cut
    is byte-identical to the uncut one. *)

val project_from_atom
  :  ?allow_empty_history:bool
  -> ?history_already_announced:bool
  -> first_message:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> first_atom:int
  -> Agent_core.Types.message list
  -> projection * int
(** The carried range (RFC keeper-context-window-in-tokens §10.4): the atoms
    at or after [first_atom], the pinned messages in place, and the preamble
    when the cut lands on a non-[User] head. The second component is that
    view's measured bytes: the pinned messages, the kept atoms, and the
    preamble when one was prepended. [first_atom] is a position {!annotate}
    assigns, oldest first from
    0; below 0 it is the whole history, and at or past the newest atom it is
    the newest atom alone by default. [allow_empty_history=true] permits an
    exclusive end at [atom_count] after the caller has preserved that prefix.
    [history_already_announced=true] means the caller supplies the saved summary:
    an empty suffix needs no omission preamble. A non-User suffix still gets
    the opening preamble required by its message role.
    [first_message] is the message number of the list's first message, as
    {!openings_from} takes it. Past 0 the list is a tail: the messages before
    it are left out as the atoms below [first_atom] are, so a range from
    [first_atom = 0] gets the preamble on a non-[User] head as the whole
    history's range from the same atom does. That holds while no pinned
    message stands before the tail; the whole history would keep one.
    [measure_message_bytes] is called only for the messages in the view,
    never for an atom the cut leaves out.
    Never raises. *)

val preamble_message : Agent_core.Types.message
(** The constant User message the cut prepends when the first kept atom
    cannot open a conversation. Exported so the replayed-result-age eval
    seeds the same opening a carried range gets (RFC
    replayed-tool-results-carry-their-time §6.1). *)

val is_synthetic_preamble : Agent_core.Types.message -> bool
(** Whether a message is the constant preamble the cut prepends when the
    first kept atom cannot open a conversation. Exported so a stage that
    reads the transmitted list back (the model-input ledger measuring the
    per-request tail) counts it as tail, not as an atom, the same way
    {!project} excludes it before annotating. *)
