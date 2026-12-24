(** The lines that differ between two texts, as the hunks of a unified diff. *)

(** Lines count from 1. *)
type line =
  | Context of
      { old_line : int
      ; new_line : int
      ; text : string
      }
  | Removed of
      { old_line : int
      ; text : string
      }
  | Added of
      { new_line : int
      ; text : string
      }

(** The header numbers of a unified diff. A side with no lines starts at the line
    before it. *)
type hunk =
  { old_start : int
  ; old_count : int
  ; new_start : int
  ; new_count : int
  ; lines : line list
  }

val hunks : before:string array -> after:string array -> hunk list * int * int
(** The hunks in order, with up to three unchanged lines around each change, and
    how many lines were added and removed. As few lines as possible are shown as
    changed. The time is the product of the lines left between the first and the
    last difference. *)
