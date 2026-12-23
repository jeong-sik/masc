(** A checkpoint held as one small head and content-addressed objects.

    Every message is written once as a {e message object}: the validated bytes
    {!Checkpoint.to_string} would write for it. A closed Keeper turn is written
    once as a {e bundle}: its messages' bytes in order behind a header that
    names each one's digest and length. The header's system prompt and tools
    are {e header objects}. Closed turns past a few dozen go into {e turn
    segments}, each naming the one before it. The {e head} holds the rest of
    the header, the header objects' digests, the last segment, the turns after
    it as [(bundle, message count, chain)] and the digests of the open turn's
    messages, so a save writes what it has not written before and a head
    whose size does not follow the header's or the history's.

    This module plans and decodes; it does no I/O. The store writes the
    planned objects before the head, so a head names only objects that are
    already durable. *)

(** {1 Digests and the hash chain} *)

(** The SHA-256 of an object's bytes, 64 lowercase hex characters. It names
    the object. *)
type digest = private string

val digest_of_hex : string -> (digest, string) result
val digest_of_bytes : string -> digest

(** [chain_start] is the SHA-256 of a fixed tag; [chain_step chain d] is the
    SHA-256 of [chain]'s hex followed by [d]'s hex, in hex. [chain k] over a
    history is [chain_start] stepped by its first [k] message digests, so two
    histories with the same [chain k] share their first [k] messages. *)
type chain = private string

val chain_start : chain
val chain_step : chain -> digest -> chain
val chain_of_hex : string -> (chain, string) result

(** {1 Head} *)

type turn =
  { bundle : digest
  ; messages : int  (** At least one. *)
  ; chain : chain  (** [chain k] where [k] counts every message up to this turn's last. *)
  }

(** The last turn segment: its digest, the messages the segments up to it
    hold, and [chain] over them. *)
type segment_ref =
  { segment : digest
  ; segment_messages : int
  ; segment_chain : chain
  }

type history =
  { segment : segment_ref option
  ; turns : turn list  (** After the segments, oldest first; fewer than {!turns_per_segment}. *)
  ; open_messages : digest list  (** The open turn's messages, in order. *)
  }

(** A turn segment object: {!turns_per_segment} closed turns, oldest first,
    and the segment before them. *)
type segment =
  { previous : digest option
  ; segment_turns : turn list
  }

(** What a reader needs from the header without an object read. *)
type header =
  { session_id : string
  ; turn_count : int
  ; created_at : float
  }

(** The objects that hold the header's system prompt and tools, each the
    compact JSON of that field's value. *)
type header_objects =
  { system_prompt : digest
  ; tools : digest
  }

(** [header_json] is the rest of the header as the head writes it, with an
    empty message list; [history] says where the messages are. *)
type head = private
  { header : header
  ; header_json : Yojson.Safe.t
  ; header_objects : header_objects
  ; history : history
  }

val turns_per_segment : int
val message_count : history -> int

(** The messages of the closed turns: all but the open turn's. *)
val closed_message_count : history -> int

(** The objects [head] names itself: the header objects, the last segment,
    the turns' bundles, then the open messages. A segment names the rest
    ({!segment_objects}). *)
val head_objects : head -> digest list

(** The segment before it and its turns' bundles. *)
val segment_objects : segment -> digest list

(** {1 Content digest}

    The SHA-256 of a fixed tag, the head's checkpoint and header object
    fields as written and the chain over every message. For a given header,
    the same encoded messages give the same digest however they are split
    into turns. A head may name bytes that encode its messages differently
    from this build. Computing its digest needs no object read. *)

val head_content_digest : head -> digest

(** {1 Saving} *)

(** Whether the save ends a Keeper turn. [Turn_closes] writes the messages
    after the last kept turn as one bundle and leaves no open message.
    [Turn_closes_before { open_from }] writes the messages after the last
    kept turn and before position [open_from] as one bundle, and leaves the
    message at [open_from] and those after it open, as [Turn_continues]
    does. A kept turn stays closed: when it ends past [open_from], the
    messages after it are open. A position past the last message closes
    them all. *)
type boundary =
  | Turn_continues
  | Turn_closes
  | Turn_closes_before of { open_from : int }

(** The written messages of the last save or load with their chain values.
    A save whose messages begin with those values ([==]), or with the still
    live source messages they were encoded from, hashes only what follows
    them. Source-message identities are weak: the memo does not keep fields
    the writer omitted, such as [ToolResult.json], alive after their caller
    releases them. One memo serves one sequence of saves of one checkpoint.

    Encoded entries are shared with the process's weak identity cache, so a
    save, a digest or another memo reuses entries for still-live messages
    already encoded by this process. What a load read stays in the memo the
    load filled: another memo encodes the loaded records once. *)
type memo

val create_memo : unit -> memo

(** Where a tail starts: the closed messages before it and the chain through
    them. *)
type tail_base =
  { base_messages : int
  ; base_chain : chain
  }

(** Where a whole history starts: no message before it and {!chain_start}. *)
val whole : tail_base

(** What a load or a save knows about the head it read or wrote: that head's
    content digest, the chain over its messages, its base, and, one per
    position from the base on, the messages the caller holds for it.
    {!load_proven} makes one for the whole history it returns, {!load_tail}
    for a tail of it, and a plan for the checkpoint it was given
    ([written]), with the base of the proof it was planned onto. Nothing else
    makes one, so a proof's messages are the decode of the bytes the head
    names or the source of those bytes.

    A proof holds its messages weakly. It keeps none of them, or the fields
    a writer drops from them, alive: it costs a word per message, and the
    proven head's turns and open message digests ({!chain_at}). *)
type proof

(** The number of messages the proven head holds, those before the base
    included. *)
val proof_message_count : proof -> int

(** How many of them end in a closed turn; the rest are the open turn's. *)
val proof_closed_message_count : proof -> int

(** The messages before the proof's first: none and {!chain_start} for a
    proof of a whole history. The checkpoints a proof is used with begin
    at its base: their first message is the head's message at
    [base_messages]. *)
val proof_base : proof -> tail_base

(** Whether a proof's chain is over the bytes this build encodes for its
    messages. {!plan_save} gives [Encoded_by_this_build] when every entry
    was encoded by this build. A load, or a save reusing entries from a
    load's memo, gives [Stored_bytes]: another build of the same
    [checkpoint_version] may have written those bytes. {!plan_onto} keeps
    the given proof's encoding. {!confirm_proof} and {!with_encoding_of}
    can confirm a stored proof. *)
type proof_encoding =
  | Encoded_by_this_build
  | Stored_bytes

val proof_encoding : proof -> proof_encoding

(** What a save writes: [objects] first, in order, each named by its digest,
    then [head_bytes] in place of the head. [content] is the written head's
    content digest. [written] proves the written head for the checkpoint's
    messages, so the next save of those messages and more can be planned
    onto it ({!plan_onto}). *)
type plan =
  { objects : (digest * string) list
  ; head_bytes : string
  ; head : head
  ; content : digest
  ; written : proof
  }

(** [plan_save memo ?previous boundary checkpoint]. The segments and turns of
    [previous] whose messages are still the first messages of [checkpoint]
    (their chain values match) are kept as they are; the segments are kept
    whole or not at all, and turns after segments that are not kept are not
    kept either. Every message after the kept turns is open, or one new
    bundle when [boundary] is [Turn_closes], or one new bundle up to the
    position [Turn_closes_before] names and open after it; then closed turns past
    {!turns_per_segment} - 1 become a new segment. An open message or header
    object that [previous] already names is not written again. [absent] names
    objects of [previous] that are not stored: an absent last segment is not
    kept, a kept turn whose bundle is absent has its bundle written again from
    [checkpoint]'s messages, and an absent open message or header object is
    written again. After a success, [memo] holds the written messages and
    their encodings, with weak identities for [checkpoint]'s source messages.
    Fails when a message or the fields around them do not pass the checkpoint
    codec's checks. *)
val plan_save
  :  memo
  -> ?previous:head
  -> ?absent:digest list
  -> boundary
  -> Checkpoint_types.t
  -> (plan, Error.t) result

(** The content digest of a value, hashing only the messages after those
    [memo] holds. [memo] is left as it was. Fails as {!plan_save} does. *)
val content_digest : memo -> Checkpoint_types.t -> (digest, Error.t) result

type digest_onto_error =
  | Digest_prefix_not_proven
      (** The checkpoint does not begin with every message the proof holds,
          by identity ([==]): it is shorter, or a message at a proven
          position is another value. *)
  | Digest_proof_not_confirmed
      (** The checkpoint begins with the proof's messages, but the proof's
          chain is over stored bytes ({!Stored_bytes}): {!confirm_proof}. *)
  | Digest_unencodable of Error.t
      (** A message after the proven ones or the fields around the messages
          do not pass the checkpoint codec's checks, as for {!plan_save}. *)

val digest_onto_error_to_string : digest_onto_error -> string

(** Whether [checkpoint] begins with every message [proof] holds, by
    identity ([==]), as {!content_digest_onto} requires. A tail's proof that
    holds no message covers no checkpoint. *)
val covers : proof -> Checkpoint_types.t -> bool

(** [checkpoint]'s messages after the last one [proof] holds, and the base
    they follow: every message of the proven head, with the chain over them
    as stored. [None] when [proof] does not cover [checkpoint] ({!covers}).
    Nothing is encoded. *)
val messages_after : proof -> Checkpoint_types.t -> (tail_base * Types.message list) option

(** [content_digest_onto proof checkpoint] is the content digest of a head
    with [checkpoint]'s header whose messages are the proven head's before
    the proof's base, then [checkpoint]'s: {!content_digest} of [checkpoint]
    with a fresh memo for a proof of a whole history. It needs [checkpoint]
    to begin with every message [proof] holds and [proof] to be
    {!Encoded_by_this_build}. The proof's chain covers those messages, so
    only the messages after them are encoded; nothing is read.
    A refusal stops at the first message that is not the proof's, so a caller
    can try several proofs. A tail's proof that holds no message covers no
    checkpoint. *)
val content_digest_onto
  :  proof
  -> Checkpoint_types.t
  -> (digest, digest_onto_error) result

(** [confirm_proof proof checkpoint] is the content digest of the head whose
    messages are the proven head's before the proof's base, then
    [checkpoint]'s ({!content_digest} of [checkpoint] for a proof of a whole
    history), which encodes every message of [checkpoint], and [proof] as
    {!Encoded_by_this_build}
    when [checkpoint] begins with every message it holds and its chain gives
    the same digest: then this build encodes the proven messages to the
    bytes the proof's chain is over. [None] when it does not cover
    [checkpoint] or the stored bytes are another encoding; a [checkpoint]
    that does not begin with the proof's messages is digested as a whole
    history. Fails as {!content_digest} does. *)
val confirm_proof
  :  proof
  -> Checkpoint_types.t
  -> (digest * proof option, Error.t) result

(** [proof] as {!Encoded_by_this_build} when both proofs name the same
    content, [confirmed]'s base is at or before [proof]'s, and [confirmed]
    establishes that the decoded messages encode back to the stored bytes. Encoding the producer's messages alone does
    not establish that: a JSON integer literal can normalize on decode.
    Otherwise returns [proof] as it is. *)
val with_encoding_of : confirmed:proof -> proof -> proof

(** {1 Loading} *)

type load_error =
  | Head_invalid of string
  | Checkpoint_invalid of Error.t
      (** The head's checkpoint field does not decode, or the document names
          another [checkpoint_version] ([Serialization (VersionMismatch _)]): a
          head in its checkpoint field, any other document at its top. The
          version is read before the head's shape. *)
  | Object_missing of digest
  | Object_unreadable of
      { digest : digest
      ; detail : string
      }
  | Object_digest_mismatch of
      { expected : digest
      ; actual : digest
      }
  | Bundle_invalid of
      { bundle : digest
      ; detail : string
      }
  | Turn_mismatch of
      { bundle : digest
      ; detail : string
      }
      (** The bundle's messages do not give the count or chain its turn names. *)
  | Message_invalid of
      { digest : digest
      ; detail : string
      }
  | Segment_invalid of
      { segment : digest
      ; detail : string
      }
      (** The segment does not parse, or its turns do not give the message
          count and chain the head names for it. *)
  | Header_object_invalid of
      { digest : digest
      ; detail : string
      }

val load_error_to_string : load_error -> string

val head_of_string : string -> (head, load_error) result

(** A segment object's bytes, read under [digest]. *)
val segment_of_string : digest:digest -> string -> (segment, load_error) result

(** [read_object digest] returns the object's bytes, [None] when there is no
    such object, or why it could not be read. Every object is checked against
    its digest, every bundle against its turn's count and chain, the segments
    against the count and chain the head names. [memo] then holds the loaded
    messages, so a save through that memo writes none of them. Another memo
    encodes the loaded records once, since only a save's encoding validation
    can publish their encoding to the process's identity tables. *)
val load
  :  memo
  -> read_object:(digest -> (string option, string) result)
  -> head
  -> (Checkpoint_types.t, load_error) result

(** One bundle's messages, in order. The bundle is checked against
    [digest] and each message against the digest its header names, as
    {!load} checks them. No head is read, so the count and chain of the turn
    the bundle closed are not checked. [read_object] is as for {!load}. *)
val load_bundle
  :  read_object:(digest -> (string option, string) result)
  -> digest
  -> (Types.message list, load_error) result

(** Read the complete checkpoint with the same object, message, count and
    chain checks as {!load}, without retaining encoded message bytes in an
    encoding memo. This is for a snapshot that will not be saved through that
    memo. A later save must use its ordinary encoding validation. *)
val load_read_only
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (Checkpoint_types.t, load_error) result

(** {!load_read_only}, with the proof of [head] for the messages it returns,
    so a save of those messages and more can be planned onto [head]
    ({!plan_onto}). *)
val load_proven
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (Checkpoint_types.t * proof, load_error) result

(** [load_tail ~read_object ~from head] reads the checkpoint from the latest
    closed-turn boundary at or before [from] to its end: that turn and every
    closed turn after it, then the open messages. Position 0 is a boundary,
    so [from] at or below 0 reads every closed turn; [from] at or past the
    closed messages reads only the open ones.

    It reads every turn segment the head names, back to the first, and the
    bundles of the closed turns from the boundary on. Every object read gets
    {!load}'s digest and decode checks. The segments' turns must hold the
    messages the head counts in them, so the first segment starts at message
    0; when the boundary is in the head's turns, the last segment must also
    end at the chain the head names. The chain is stepped from the base
    through every closed message returned and compared with each turn's
    chain and with the segment chain the head names.

    Bundles before the base are not read, so this does not prove they are
    stored or hold the messages their turns count. The base's count is the
    sum of the turn counts the head and its segments name before the
    boundary. Its chain is the one they name for the turn before it, checked
    only by stepping the tail's closed turns from it; with no closed turn in
    the tail it is checked only against the segments when it is where the
    segments end.

    The returned value's messages are the tail's and its other fields the
    header's, with the proof of [head] for those messages: its base
    ({!proof_base}) is where the tail starts. It is not the whole
    checkpoint: a save of it and more is planned onto [head] with the proof
    ({!plan_onto}). A save planned from it with {!plan_save} writes a head
    that holds only the tail. *)
val load_tail
  :  read_object:(digest -> (string option, string) result)
  -> from:int
  -> head
  -> (Checkpoint_types.t * proof, load_error) result

(** {1 Chains at a position} *)

(** The number of messages [head] holds and the chain over all of them.
    Nothing is read. *)
val head_chain : head -> int * chain

type chain_at_error =
  | Position_outside of
      { position : int
      ; messages : int
      }
      (** The position is negative or past the proven head's messages. *)
  | Chain_unreadable of load_error

val chain_at_error_to_string : chain_at_error -> string

(** [chain_at ~read_object proof position] is [chain position] over the
    messages of the head [proof] proves, as stored: before and after the
    proof's base. Two heads with the same chain at a position hold the same
    first messages up to it ({!chain_step}).

    No message is decoded. Past the head's closed messages nothing is read:
    the head names each open message's digest. Before them every turn
    segment is read, as {!load_tail} reads them for a base at [position],
    and a position inside a closed turn reads that turn's bundle for its
    message digests, checked against its digest, its turn's count and its
    turn's chain. *)
val chain_at
  :  read_object:(digest -> (string option, string) result)
  -> proof
  -> int
  -> (chain, chain_at_error) result

(** Validate the complete header with its actual system-prompt and tools
    objects, reading and digest-checking those two objects in that order.
    The head has already passed {!head_of_string}'s version, shape and
    empty-message checks (or was produced by {!plan_save}).

    Uses the same header decoder as {!load_read_only}, but reads no history
    object and returns no checkpoint. Success establishes only header
    validity, not message integrity, source freshness or write authority. *)
val validate_header
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (unit, load_error) result

(** The header's system prompt, read from its header object alone. *)
val system_prompt
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (string option, load_error) result

(** The first [Some] that [find] gives for [head]'s messages. [find] is asked
    one message at a time, from the last message to the first, with none
    skipped and none asked twice, and is not asked again once it gives
    [Some]. Objects are read only as far back as needed: the open messages,
    then each turn's bundle from the last, then each segment and its turns; a
    bundle is read whole. Every object read is checked against its digest and
    every bundle against its turn's message count. The chains are not
    checked, since they run from the first message, and the header objects
    are not read. So an answer says nothing about the messages [find] was not
    asked, and a checkpoint to continue from comes from {!load}. *)
val find_last
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (Types.message -> 'a option)
  -> ('a option, load_error) result

(** {1 Closing the open turn} *)

(** What closing a head's open turn writes: [closing_objects] first, in
    order, then [closing_head_bytes] in place of the head. Only
    {!close_open_turn} makes one, so the bytes are [closing_head]'s. *)
type closing = private
  { closing_objects : (digest * string) list
  ; closing_head_bytes : string
  ; closing_head : head
  }

(** [close_open_turn ~read_object head] closes [head]'s open messages as one
    turn, as {!plan_save} with [Turn_closes] does for the checkpoint [head]
    names when every object of [head] is stored: one bundle of the open
    messages' bytes, then closed turns past {!turns_per_segment} - 1 become a
    new segment. Only the open messages are read, each checked against its
    digest. No closed turn, segment or header object is read, and no message
    is decoded, so the cost follows the open turn, not the history. The closed
    head names the same content ({!head_content_digest}) as [head]. [None]
    when [head] has no open message. [read_object] is as for {!load}. *)
val close_open_turn
  :  read_object:(digest -> (string option, string) result)
  -> head
  -> (closing option, load_error) result

(** {1 Saving onto the stored head} *)

(** Why {!plan_onto} does not plan a save, so the caller plans it with
    {!plan_save} instead. That holds for a checkpoint of a whole history: a
    {!plan_save} of a tail writes a head without the messages before its
    base, so a tail's caller plans the whole history instead. *)
type onto_refusal =
  | Onto_not_proven
      (** [onto] has another content digest or message count than the proof
          names: another writer saved since, or the proof is of another
          head. *)
  | Onto_not_at_base
      (** The proof is of a tail and the checkpoint does not begin with the
          first message it holds, or it holds none, so nothing shows that the
          checkpoint's messages begin at the proof's base. *)
  | Onto_objects_absent
      (** The caller found objects [onto] names missing from the store. *)
  | Onto_rewrites_closed_turns of
      { diverges_at : int
      ; rewritable_from : int
      }
      (** The checkpoint's messages leave the proven ones at [diverges_at],
          before [rewritable_from], where the last closed turn [onto] names
          itself begins. Both are head positions, counted from the head's
          first message. *)

type onto_error =
  | Onto_refused of onto_refusal
  | Onto_unencodable of Error.t
      (** A new message or the fields around the messages do not pass the
          checkpoint codec's checks, as for {!plan_save}. *)
  | Onto_unreadable of load_error
      (** An open message or the last bundle it reads is missing, unreadable
          or not what [onto] names. *)

val onto_error_to_string : onto_error -> string

(** [plan_onto ~read_object ~onto ?absent proof boundary checkpoint] plans
    what {!plan_save} plans for [checkpoint] over [onto], from [onto] and
    [proof] instead of every message's encoding. [onto] is the head the
    store holds now, and [absent] the objects of [onto] the store lacks, as
    for {!plan_save}.

    [checkpoint]'s messages begin at the proof's base ({!proof_base}): its
    message [i] stands at the head's position [base_messages + i], and the
    head keeps every message before the base as it names them. For a proof
    of a whole history the base is 0. [Turn_closes_before]'s [open_from]
    counts [checkpoint]'s messages.

    The messages of [checkpoint] that are, position by position, the
    messages [proof] holds ([==]) are the ones [onto] names, since [proof]
    names [onto]'s content digest and message count. Only the messages after
    them are encoded. The rest of [onto] is kept as it names it: its
    segments, its closed turns up to where the messages differ, and its open
    messages up to there. Closing a nonempty turn includes its bundle in the
    write list even if an earlier turn names the same digest.
    When the messages differ inside the last closed turn [onto] names
    itself, that turn's bundle is read and the turn written again from its
    bytes; when the turn closes, the open messages it keeps are read. Their
    bytes are checked against their digests and nothing read is decoded.
    Message encoding starts at the first unproven message. Object reads for
    the turn depend on the bundle or open messages described above. Finding
    the proven prefix still compares message identities from the start.
    Building the message array and the new weak proof each takes time and
    space proportional to the total number of messages.

    The plan names the content digest a {!plan_save} of the head's messages
    before the base and [checkpoint]'s would name, and its head loads back
    those messages. When [checkpoint] holds
    the proven messages and more, its head bytes are a {!plan_save}'s too.
    Refused when [proof] does not name [onto], when [proof] is of a tail
    that [checkpoint] does not begin with, when [absent] is not empty,
    and when the messages leave the proven ones before the last closed turn
    [onto] names itself. *)
val plan_onto
  :  read_object:(digest -> (string option, string) result)
  -> onto:head
  -> ?absent:digest list
  -> proof
  -> boundary
  -> Checkpoint_types.t
  -> (plan, onto_error) result

(** {1 Saving a tail after its base} *)

(** Why {!plan_after_base} does not plan a save. *)
type after_base_refusal =
  | Base_not_in_head
      (** No closed turn [onto] names ends at the base's message count with
          the base's chain, or that count is negative: the messages before
          the base are not the ones the tail was read after. *)
  | Base_objects_absent
      (** [absent] names [onto]'s last segment, or the bundle of a turn the
          plan keeps before the base: the plan has no messages to write them
          again from. *)

type after_base_error =
  | After_base_refused of after_base_refusal
  | After_base_unencodable of Error.t
      (** A message or the fields around the messages do not pass the
          checkpoint codec's checks, as for {!plan_save}. *)
  | After_base_unreadable of load_error
      (** A segment read to find the base is missing, unreadable or not
          what the head names, or the first segment does not begin at
          message 0. *)

val after_base_error_to_string : after_base_error -> string

(** [plan_after_base ~read_object ~onto ?absent ~base boundary checkpoint]
    plans a head whose messages are [onto]'s before [base] and then
    [checkpoint]'s: the save of a tail ({!load_tail}) when {!plan_onto}
    refuses it. [checkpoint]'s message [i] stands at the head's position
    [base_messages + i], and [Turn_closes_before]'s [open_from] counts
    [checkpoint]'s messages.

    [onto] is read as {!load_tail} reads it from the base, without the
    bundles: every segment, checked against the head's counts. Its segments
    and closed turns before the base are kept as it names them. Every message
    of [checkpoint] is encoded. The closed turns of [onto] after the base
    stay while [checkpoint]'s messages reproduce their chains; the messages
    after them close or stay open by [boundary] as in {!plan_save}, and
    the closed turns are packed into segments again from the last kept
    segment. A segment rebuilt from the same turns is the same object and is
    in the write list again.

    The plan names the content digest a {!plan_save} of [onto]'s messages
    before the base and [checkpoint]'s would name, and its head loads back
    those messages. When [onto]'s turns after the base are kept as far as
    {!plan_save} would keep them over [onto], its head bytes are that
    {!plan_save}'s too. Its proof ([written]) has [base] for its base and
    holds [checkpoint]'s messages, so the next save of them and more is
    planned onto it when [checkpoint] holds a message; a proof of a tail
    that holds none plans nothing ({!Onto_not_at_base}).
    Refused when [onto] has no closed turn boundary at [base] with [base]'s
    chain, and when [absent] names [onto]'s last segment or the bundle of a
    turn kept before the base. An absent bundle of a turn after the base,
    open message or header object is written again from [checkpoint]. *)
val plan_after_base
  :  read_object:(digest -> (string option, string) result)
  -> onto:head
  -> ?absent:digest list
  -> base:tail_base
  -> boundary
  -> Checkpoint_types.t
  -> (plan, after_base_error) result
