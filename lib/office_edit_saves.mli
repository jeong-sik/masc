(** What became of each edit of an Excel file, one append-only file per edit
    in [<base>/.masc/office_edits]. A row names the attachment the edit started
    from, the one a save made of it, and who opened the edit. The files stay:
    nothing else says where an edited copy came from. *)

type outcome =
  | Saved of Agent_core_sha256.t  (** The new attachment. *)
  | Failed of string  (** Why no attachment was made. *)
  | Unchanged  (** What the editor holds is the original, so there is no copy. *)

type row =
  { at : float
    (** When the editor saved the file, by the editor's clock; for a row without
        a file, when masc heard of it. *)
  ; document : Agent_core_sha256.t
  ; editor_name : string
  ; still_open : bool  (** Saved from an editor that stays open. *)
  ; outcome : outcome
  }

val append : base_path:string -> edit:Office_editor.edit -> row -> (unit, string) result

val read : base_path:string -> edit:Office_editor.edit -> (row list, string) result
(** In the order the editor saved, whatever order masc received the files in.
    Rows of the closed editor come last: the edit is over when there is one,
    and a failed one may be followed by another when the editor tries again. *)

val row_to_json : row -> Yojson.Safe.t

val dirname : string
(** The directory the files sit in below [<base>/.masc]. *)
