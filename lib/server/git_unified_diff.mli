(** Rows of one file's [git diff] / [git show] output, as the
    [/api/v1/git/diff] route sends them. *)

type patch
(** The patch of one file. *)

type error =
  | Not_one_file
      (** The path is a folder in one of the two sides: files below it changed. *)
  | Malformed of string  (** Never quotes file content. *)

val patch_of_file : path:string -> string list -> (patch option, error) result
(** [patch_of_file ~path lines] reads the lines [git diff --raw --patch] or
    [git show --raw --patch] printed for [path], read literally
    ([--literal-pathspecs]). Git takes a folder where a file is meant, and a
    row does not say which file it is from; [--raw] lists every changed file
    first, so a file other than [path] is an [Error] here. Lines that do not
    begin with that list are [Malformed]. [None] when nothing changed. *)

type hunk = {
  old_start : int;
  old_count : int;
  new_start : int;
  new_count : int;
  section : string option;
      (** The function context git prints after the closing [@@]. *)
}

type row =
  | Hunk of hunk
  | Context of { old_line : int; new_line : int; text : string }
  | Added of { new_line : int; text : string }
  | Deleted of { old_line : int; text : string }

type no_hunk_change =
  | File_added
  | File_deleted
  | Mode_changed of { old_mode : string; new_mode : string }
  | Binary_changed

val parse : patch -> (row list, string) result
(** [parse patch] reads the lines of one unified diff. Each hunk body is read
    by its header's line counts, so a deleted line whose text starts with
    [--] is a deletion and not a file header. A malformed hunk header (a
    line number or count that is not plain decimal digits included) or a
    body line without a diff marker (an empty line included) is an
    [Error]. The error never quotes file content. *)

val row_to_json : row -> Yojson.Safe.t

val classify_no_hunk_change : patch -> no_hunk_change option
(** Classify Git's extended headers for one file after [parse] returns no
    text rows. An unrecognized header or multiple files have no summary. *)

val no_hunk_change_to_json : no_hunk_change -> Yojson.Safe.t
