(** Named whole-machine checkpoints a workspace machine lane keeps on disk.

    A lane (the DOS machine today) hands this module two things: the machine's
    own bytes, which only that machine's core can read, and a small JSON
    [meta] the lane reads back itself (its input ledger, its step count). This
    module owns what every machine shares: the slot name, the file under a
    directory, a header that says which machine and which format wrote it,
    zstd compression, a checksum, and an atomic replace.

    A checkpoint is read only by the machine and the format that wrote it.
    Anything else is refused; there is no reader for another format. The
    writing core's identity rides in the header to be shown, never compared:
    a format number bumped by hand decides, not a digest that changes with
    every edit to the core.

    File layout: ["MASC-MACHINE-CHECKPOINT\000"], then length-prefixed machine
    tag and core identity, the format (int64), the body's length (int64), the
    body's MD5 (16 bytes), a compression byte, and the body — itself the
    length-prefixed [meta] JSON followed by the machine bytes. *)

type machine = Dos | Msx

val machine_to_string : machine -> string

type slot = private string
(** 1..64 letters, digits, underscores or hyphens: a file name, never a path. *)

val slot_of_string : string -> (slot, string) result
val slot_to_string : slot -> string

val same_slot : slot -> slot -> bool
(** The names differ in letter case at most. A filesystem that folds case
    keeps one file for both. *)

val callers_own : own:slot list -> slot -> slot option
(** The slot, when a caller may save under it and delete it. [own] are the
    names that the machine writes itself: one of those ({!same_slot}) is
    [None]. Everybody can still list, read and restore it, and {!room} does
    not count it. *)

val slot_of_arguments : default:string -> Yojson.Safe.t -> (slot, string) result
(** The slot a checkpoint call names: an object whose only field, if any, is
    ["slot"] holding one string. No field means [default]. The name is checked
    like {!slot_of_string}; any other shape is an [Error] naming what is wrong. *)

type header = {
  machine : machine;
  format : int;  (** the lane's own format number; the one thing compared *)
  core : string;  (** the writing core's identity, for display *)
}

type error =
  | No_slot of slot  (** nothing was saved under this name *)
  | Unreadable of string  (** a file that is there and will not read *)
  | Other_machine of { saved : machine; expected : machine }
  | Other_format of { saved : int; expected : int }
  | Corrupt of string
      (** not a checkpoint, or its checksum or layout does not hold *)

val error_to_string : error -> string

val extension : string
(** [".ckpt"], the suffix every file {!write} makes ends with. *)

val path : dir:string -> slot -> string
(** [dir/<slot>.ckpt]. *)

(** The text of a [meta]. Only JSON values go in, so text that would not read
    back cannot reach a slot and replace a good checkpoint. *)
module Meta : sig
  type t

  val of_json : Yojson.Safe.t -> t
  val obj : (string * t) list -> t

  type items
  (** An array that only grows. The text of an item is made when it is added,
      so a long history costs a copy per checkpoint and not a new encoding. *)

  val no_items : unit -> items
  val add : items -> Yojson.Safe.t -> unit

  val array : items -> t
  (** The items so far, in the order they were added. A later {!add} does not
      change it. *)
end

val write :
  dir:string -> slot -> header -> meta:Meta.t -> machine_bytes:string ->
  (unit, string) result
(** Replaces the slot atomically: the file is written beside its target,
    fsynced, and renamed over it. A reader sees the old checkpoint or the new
    one, never half of one, and a crash after [Ok] cannot leave an empty or
    partial file in the slot, because the bytes were fsynced before the
    rename. The directory is fsynced after the rename, but an error from that
    fsync is ignored, as is a file system's refusal to fsync at all (this is
    [Fs_compat.save_file_atomic]; its strict sibling reports both). So a crash
    right after [Ok] can bring the previous checkpoint back, which is a valid
    one. Creates [dir]. *)

val copy : dir:string -> from:slot -> to_:slot -> (unit, string) result
(** Copies the file of [from] over [to_] byte for byte, with {!write}'s atomic
    and fsynced replace. [from] is not read as a checkpoint, so a damaged or
    foreign one copies too, and it is never modified. [Error] when [from]
    cannot be read or [to_] cannot be replaced; [to_] is then as it was. *)

type contents = { header : header; meta : Yojson.Safe.t; machine_bytes : string }

val read :
  dir:string -> slot -> machine:machine -> format:int -> (contents, error) result
(** The slot's checkpoint, refused unless [machine] and [format] match. *)

type meta_contents = { header : header; meta : Yojson.Safe.t; modified : float }

val read_meta :
  dir:string -> slot -> machine:machine -> format:int -> (meta_contents, error) result
(** {!read} without the machine bytes: still the full header check, checksum
    and decompression -- nothing here skips those -- only the final
    [String.sub] that would carve the decompressed body's tail into a second
    string is skipped. For a caller that wants to say what a checkpoint is --
    not restore it -- so it never makes that second, guest-memory-sized copy
    just to read who saved it. [modified] is the file's own mtime, the slot's
    [Unix.stat], the same clock {!listed.modified} reads. *)

(** {2 Listing}

    A directory of saved slots is listed newest first, one page at a time,
    the way MCP's own list methods page: the page size has a default and a
    ceiling, and a page that stops short of the end hands back an opaque
    cursor for the next one. A listing therefore never answers with every
    slot at once, however many were saved. *)

type entry = {
  slot : slot;
  size : int;  (** bytes on disk *)
  modified : float;  (** Unix time of the last write *)
}

val entries : dir:string -> suffix:string -> (entry list, string) result
(** The regular files under [dir] named [<slot><suffix>], stat'ed, in no
    order; nothing is opened. A missing [dir] is an empty list. A file that
    goes between the directory read and its stat is left out: it is no longer
    saved. Any other failure, a directory that will not read or one file that
    will not stat (a symlink loop, an I/O error), is an [Error] naming it:
    "unreadable" is never read as "nothing saved", and a page cannot place a
    file whose time it does not know. *)

(** {2 Keeping}

    A machine keeps at most a fixed number of slots under names a caller
    chose ({!callers_own}). The number is the worker's, read from its Add-on
    manifest. A save under a new name past it is refused and names how many
    are kept; nothing is ever removed to make room. A save over a name already
    kept needs no room. A slot goes only when a caller removes it. *)

type slot_cap = private int
(** The most slots a machine keeps under names a caller chose: 1 or more. *)

val slot_cap_of_int : int -> (slot_cap, string) result

type full = {
  kept : int;
  cap : slot_cap;
  to_free : int;
      (** How many kept slots must go before a new name fits. More than one
          when the slots were saved before the cap, or by another worker over
          the same directory. *)
}

type no_room =
  | Full of full
  | Uncounted of string
      (** the slots could not be counted ({!entries}' error), so a new one
          is not written: an unknown count is never read as room *)

val room :
  slot_cap -> there:bool -> dir:string -> suffix:string -> own:slot list ->
  (unit, no_room) result
(** [Ok] when the slot is [there] already, or fewer than the cap of {!entries}
    under [dir] are {!callers_own}. They are read only for a new slot. The
    caller holds the lock its saves share, so two saves in one worker cannot
    both take the last place. Two processes over one directory can each
    pass. *)

type removal_error =
  | Nothing_saved of slot
  | Not_removed of string  (** the file is there and would not go: its name and why *)

val removal_error_to_string : removal_error -> string

val slot_to_remove_of_arguments : Yojson.Safe.t -> (slot, string) result
(** The slot a delete names: an object whose one field is ["slot"] holding
    one string. A delete has no default slot, so a call without one, or with
    any other field, is an [Error] naming what is wrong. *)

val remove : dir:string -> suffix:string -> slot -> (unit, removal_error) result
(** Unlinks [dir/<slot><suffix>] without reading it, so a damaged or foreign
    file goes too. *)

type limit = private int
(** How many rows one page holds: 1 to {!max_limit}. *)

val default_limit : limit
(** 50, the default the tool schemas name. *)

val max_limit : int
(** 200, the ceiling the tool schemas name. *)

val limit_of_int : int -> (limit, string) result

type position
(** Where a page stopped: the last row it showed. *)

val cursor_of_position : machine:machine -> position -> string
(** The opaque [next_cursor] a page hands back, bound to [machine]. It is
    not bound to one directory: handed to another listing of the same
    machine, it starts that listing at the same time and name. *)

val position_of_cursor : machine:machine -> string -> (position, string) result
(** A cursor this module issued for [machine]; anything else, a cursor of the
    other machine included, is an [Error] that says to list again without
    one. *)

type listing = { after : position option; limit : limit }

type restore_call =
  | List_slots of listing
  | Restore of slot

val restore_call_of_arguments :
  machine:machine -> restore_only:string list -> Yojson.Safe.t ->
  (restore_call, string) result
(** What a restore tool's arguments ask for, read once for every machine.
    With ["slot"] (one string that is a slot) it restores that slot, and the
    only other fields it takes are [restore_only]. Without one it lists:
    ["cursor"] (one string this module issued for [machine]) and ["limit"]
    (an integer 1 to {!max_limit}) page the list, and both may be absent.
    A listing field beside a slot, a [restore_only] field without one, any
    other field, or arguments that are not an object are an [Error] naming
    what is wrong, so no field is dropped unread. *)

type 'row page = { rows : 'row list; next : position option }
(** [next] is [Some] exactly when rows after the last one shown remain. *)

val page : listing -> entry list -> entry page
(** Newest first: by [modified], later before earlier, and by slot name
    within one instant, so the order is total and a cursor's place in it is
    fixed. The page holds the first [limit] entries after [listing.after].
    A slot saved again after a cursor was issued moves to the front, so the
    pages read with that cursor do not show it, whether or not an earlier
    page did. *)

type listed = {
  slot : slot;
  size : int;  (** bytes on disk *)
  modified : float;  (** Unix time of the last write *)
  header : (header, error) result;
      (** a file whose header does not read is still listed, with why *)
}

val list : listing -> dir:string -> (listed page, string) result
(** One page of the [*.ckpt] checkpoints under [dir] ({!entries}, {!page}).
    Only the page's own files are opened, and each only from its front, as
    far as the header: listing a directory of thousands of large checkpoints
    costs one stat a file and a few dozen bytes a row shown. *)
