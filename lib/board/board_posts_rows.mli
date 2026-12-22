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

val slice_has_content : string -> start:int -> stop:int -> bool
(** True when [bytes[start..stop)] contains at least one non-ASCII-whitespace
    byte, without allocating a trimmed copy. Raises [Invalid_argument] when
    [start < 0] or [stop > String.length bytes]. *)

val line_span :
  string -> start:int -> stop:int -> has_newline:bool -> Board_row_index.span option
(** Where the line [bytes[start..stop)] stands with its newline, when it is a
    JSON object with no whitespace around it, as the Board writes its own
    lines. [None] for any other line. *)

val iter_lines_with_offsets :
  string -> (line_number:int -> start:int -> stop:int -> has_newline:bool -> unit) -> unit
(** Streaming line scan over [bytes] without allocating a split-line list. *)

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
