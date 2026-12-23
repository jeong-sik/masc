(** The provenance index of a transcript file, kept beside it between
    appends.

    An append-once delivery asks the index of every row in the transcript
    whether its row is already there. [update_indexed_transcript] keeps that
    index in the file {!Keeper_chat_store_paths.chat_index_path} names, with
    the end of the rows it folded and the sha256 of the bytes before that
    end. Each update reads only the rows written after that end: the rows
    this process appended, and the rows any other writer appended. Memory
    keeps no index between updates, only that sha256 for each path.

    The index is folded again from the first row when the file at the path
    is not the file that was folded (another device or inode), is shorter
    than the end, has no row starting at the end, or has other bytes before
    the end than the ones folded; and when the index file cannot be read as
    this build's index. The index file is removed by an update that met a
    row it could not read, could not fold its rows into the file, or could
    not read a stored value back: that update is refused, and the next one
    folds the whole transcript into a new file. While a transcript has a row
    that cannot be read, each update reads the whole file, and so does the
    first update after its repair.

    A row is a line that ends with its newline. Bytes after the last newline
    are an append that stopped part way, whether or not they read as a row:
    the sender of that append got no answer, so its delivery is not in the
    index, and the update that appends a row cuts those bytes first, as a
    plain append does.

    The first update of each process hashes the bytes before the end. Later
    updates hash only the bytes after what this process hashed, so a change
    before that place made while the process runs is not seen. The writers
    of the chat store never make such a change: they append, take back an
    append that failed, and cut an incomplete last row before an append, all
    after that place. A transcript whose rows can all be read is therefore
    edited by hand only with the server stopped, and the next process reads
    it again from its first row. That includes one that refuses a delivery
    key for rows that can be read (two rows of one provenance): the refusal
    stays with the index until the index is folded again for one of the
    reasons above or the transcript is purged. *)

val update_indexed_transcript :
  ?verify_rows:(string -> (unit, string) result) ->
  string ->
  ((Keeper_chat_store_provenance_index.provenance_index, string) result ->
   string option * 'a) ->
  ('a, Fs_compat.durable_append_error) Fs_compat.private_file_transaction_outcome
(** [update_indexed_transcript path decide] is
    {!Fs_compat.update_private_file_durable_locked_result}, except that
    [decide] receives the index of every row in the file in place of its
    bytes: [Error] when a row cannot be read, with the line it is on, or when
    the index file cannot be opened or written. The rows [decide] appends
    are read by the next update.

    [verify_rows] requests a read from the first byte for replay. It
    receives the complete rows on the same descriptor and under the same
    write lock as [decide]. A failed verification gives [decide] an error.
    The callback must not yield, reopen the file or take another lock.

    Updates of one path take turns in this process, as do its purges. Updates
    of other processes take turns with them through the transcript's file
    lock, under which the index file is opened, read, written and closed. A
    fiber that is already cancelled when it calls, or is cancelled while it
    waits for its turn, writes nothing and raises. An update that has its
    turn runs to its end whatever happens to its fiber, and the caller meets
    the cancellation at its next cancellation point.

    [decide] runs under the file lock in the blocking worker and must not
    perform Eio effects. It must not update or purge the same transcript
    either: that call would wait for the turn its caller holds. Called from
    an Eio fiber's update it never returns; called outside Eio it raises
    [Sys_error]. *)

val read_index :
  base_dir:string ->
  keeper_name:string ->
  (Keeper_chat_store_provenance_index.provenance_index -> ('a, string) result) ->
  ('a, string) result
(** An update of the Keeper's transcript that appends nothing and answers with
    what the function read of the index. Like any update, it makes the
    transcript and the index file that are not there. *)

val delivered_row_id :
  base_dir:string ->
  keeper_name:string ->
  Keeper_chat_delivery_identity.delivery_provenance ->
  (string option, string) result
(** The id of the row that a delivery left in one slot, or [None] when it left
    none. The index answers, so an absent row costs no look through the
    transcript. A Keeper with no transcript has no such row, and none is
    made. *)

val purge_indexed_transcript : string -> remove:(string -> 'a) -> 'a
(** [purge_indexed_transcript path ~remove] runs [remove path] while no
    [update_indexed_transcript] of [path] is in flight, then removes the
    index file and forgets the sha256 of the file whatever [remove] answers
    or raises. *)

type hashed_prefix
(** The sha256 of the first bytes of one file, as this process read them. *)

val check_prefix :
  hashed_prefix option ->
  Fs_compat.private_jsonl_locked_file ->
  Keeper_chat_store_index_sidecar.transcript_end ->
  (hashed_prefix, string) result
(** [check_prefix kept file stored] is [Ok] when [file] is the file of
    [stored]'s device and inode, at least [stored.end_offset] long, and the
    sha256 of its bytes before that end is [stored.prefix_sha256]. It hashes
    the bytes after [kept] when [kept] is of the same file and no longer
    than that end, and every byte before the end otherwise. [Error] says
    which part differs. *)
