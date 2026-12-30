(** What masc heard of each edit of an Excel file, one append-only file per edit
    in [<base>/.masc/office_edits]. A row names the attachment the edit started
    from, the one a save made of it, and who opened the edit. The files stay:
    nothing else says where an edited copy came from. *)

type outcome =
  | Saved of Agent_core_sha256.t  (** The new attachment. *)
  | Failed of string  (** Why no attachment was made. *)
  | Unchanged  (** The file is the original, so there is no copy. *)

type save =
  { edited_at : float  (** {!Office_editor.news}: by the editor's clock. *)
  ; still_open : bool  (** Saved from an editor that stays open. *)
  ; outcome : outcome
  }

type event =
  | Opened
  | Closed  (** With nothing typed, so without a file. *)
  | File of save

type t =
  { being_edited : bool
    (** What masc heard last of the editor, by the time it heard it. A lost
        connection closes the editor and coming back opens it again, so [false]
        is not the end of the edit. *)
  ; closings : int
    (** How often masc heard the editor close. Whoever closes it for good waits
        for one more than there were before. *)
  ; saves : save list
    (** By the last change in the file, then by when masc heard of it: the
        larger of two files can arrive second. *)
  }

val append
  :  base_path:string
  -> edit:Office_editor.edit
  -> heard_at:float
     (** When the message came, by masc's clock, and not when its file was
         fetched. *)
  -> event
  -> (unit, string) result

val read : base_path:string -> edit:Office_editor.edit -> (t, string) result

val save_fields : save -> (string * Yojson.Safe.t) list
(** [edited_at], [still_open], and one of [saved], [failed] and [unchanged]. *)

val dirname : string
(** The directory the files sit in below [<base>/.masc]. *)
