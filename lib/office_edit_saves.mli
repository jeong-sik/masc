(** What became of each edit of an Excel file, one append-only file per edit
    in [<base>/.masc/office_edits]. A row names the attachment the edit started
    from, the one a save made of it, and who opened the edit. *)

type outcome =
  | Saved of Agent_core_sha256.t  (** The new attachment. *)
  | Failed of string  (** Why no attachment was made. *)
  | Unchanged  (** The editor closed with nothing left to save. *)

type row =
  { at : float
  ; document : Agent_core_sha256.t
  ; editor_name : string
  ; still_open : bool  (** Saved from an editor that stays open. *)
  ; outcome : outcome
  }

val append : base_path:string -> edit:Office_editor.edit -> row -> (unit, string) result

val read : base_path:string -> edit:Office_editor.edit -> (row list, string) result
(** Oldest first. The edit is over at the first row that is not
    [still_open]. *)

val row_to_json : row -> Yojson.Safe.t

val dirname : string
(** The directory the files sit in below [<base>/.masc]. *)
