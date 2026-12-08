(** Pure framing-independent decoding of one persisted posts row.
    Blank rows retain their line number at the caller. No diagnostics are
    emitted here, including when a rejected outer row carries nested errors. *)
type row =
  | Blank
  | Accepted of {
      post : Board_types.post;
      diagnostics : Board_content_json.diagnostic list;
    }
  | Rejected of {
      error : Board_types.posts_row_error;
      diagnostics : Board_content_json.diagnostic list;
    }

(** Weak ephemeron cache keyed by physical identity ([==]) of immutable
    [private_jsonl_snapshot.content] values, hashed by their length. Old
    snapshots become GC-eligible as soon as the source observation
    advances. *)
module Snapshot_content_cache : sig
  type 'a t

  val create : int -> 'a t
  val find_opt : 'a t -> Fs_compat.Private_jsonl_content.t -> 'a option
  val replace : 'a t -> Fs_compat.Private_jsonl_content.t -> 'a -> unit
end

(** Canonical byte slice of a snapshot's file (including its trailing
    ['\n']); [offset] is where the row starts in the file. *)
type slice = {
  offset : int;
  length : int;
}

val slice_has_content : string -> start:int -> stop:int -> bool
(** True when [bytes[start..stop)] contains at least one non-ASCII-whitespace
    byte, without allocating a trimmed copy. Raises [Invalid_argument] when
    [start < 0] or [stop > String.length bytes]. *)

val is_canonical_slice : string -> start:int -> stop:int -> has_newline:bool -> bool
(** True when [bytes[start..stop)] is a clean JSON object line without leading
    or trailing whitespace and followed by ['\n']. *)

val iter_lines_with_offsets :
  string -> (line_number:int -> start:int -> stop:int -> has_newline:bool -> unit) -> unit
(** Streaming line scan over [bytes] without allocating a split-line list. *)

val iter_content_lines :
  Fs_compat.Private_jsonl_content.t ->
  (line_number:int -> offset:int -> text:string -> start:int -> stop:int ->
   has_newline:bool -> unit) ->
  unit
(** The same scan over a snapshot's pieces. The line is [text.[start..stop)]
    and starts at file offset [offset]. [text] is the piece itself, so no line
    is copied, except one that crosses a piece boundary: that line alone is
    joined into a fresh [text]. *)

val content_lines : Fs_compat.Private_jsonl_content.t -> string list
(** The content's lines as [String.split_on_char '\n'] gives them for the
    whole file, without joining the file into one string. *)

val rewrite_snapshot_receipt :
  content:Fs_compat.Private_jsonl_content.t ->
  (Fs_compat.Private_jsonl_cursor.t, Fs_compat.private_jsonl_transaction_error) result ->
  ( Fs_compat.private_jsonl_snapshot Fs_compat.private_jsonl_success_receipt
  , Fs_compat.private_jsonl_transaction_error )
  result
(** The receipt of an at-snapshot rewrite that published [content], as the
    snapshot the file now holds. A settlement failure after the rewrite
    committed is still a receipt, as for the cursor. *)

val decode : line:int -> string -> row

val register_snapshot :
  content:Fs_compat.Private_jsonl_content.t ->
  by_id:Board_types.post Set_util.StringMap.t ->
  slices:slice Set_util.StringMap.t ->
  covered_bytes:int ->
  unit

val line_is_canonical : string -> bool
(** A newline-terminated [line] whose row is a clean JSON object line. *)

val register_append :
  before:Fs_compat.Private_jsonl_content.t ->
  after:Fs_compat.Private_jsonl_content.t ->
  line:string ->
  Board_types.post ->
  unit
(** Continue [before]'s index under [after], which is [before] with [line]
    appended. Whether the new row's slice can be reused is judged on [line]. *)

val all_in_snapshot :
  Fs_compat.private_jsonl_snapshot ->
  (Board_types.post Set_util.StringMap.t, Board_types.board_error) result
(** Pure physical-order decode of every post in [snapshot]. Every row must
    decode, and the last row for each ID wins. Uses the weak snapshot cache on
    hit. *)

val latest : post_id:string -> Fs_compat.private_jsonl_snapshot ->
  (Board_types.post, Board_types.board_error) result
(** Pure physical-order lookup. Every row must decode, and the last matching
    row wins as on reload. No parser diagnostics or other effects are emitted. *)

type rendered =
  | Unchanged
      (** The table holds exactly the rows of the base content, with no
          replacement: the file already has these bytes. *)
  | Rendered of { bytes : string; content : Fs_compat.Private_jsonl_content.t }
      (** New file bytes, and the one-piece content holding them that the
          index cache knows. *)

val render_snapshot :
  ?replacement:Board_types.post ->
  base:Fs_compat.Private_jsonl_content.t ->
  (string, Board_types.post) Hashtbl.t ->
  rendered
(** Render [table] (with optional [replacement]) into JSONL bytes, copying
    exact row slices out of [base] for physically unchanged posts. *)
