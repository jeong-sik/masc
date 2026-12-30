(** The messages between masc and an ONLYOFFICE editor at another host.

    Both hold one secret. masc signs the configuration a browser opens the
    editor with, and the editor's server signs what it asks of masc. The two
    kinds of token are told apart by [payload], which only the editor's server
    writes: the configuration a browser holds opens the editor and nothing
    else. *)

module Secret : sig
  type t

  val minimum_bytes : int
  (** 32: HMAC-SHA256 takes a key of at least its own size (RFC 7518, 3.2). *)

  val of_string : string -> t option
  (** [None] for a text shorter than {!minimum_bytes}. *)
end

module Origin : sig
  type t

  val of_string : string -> (t, string) result
  (** The scheme, host and port of [http://host:port] or [https://host].
      [Error] says what is wrong with another text: a path, a query, a user
      name or a server that cannot be read. *)

  val to_string : t -> string
end

type edit =
  { document : Agent_core_sha256.t  (** The workbook the edit starts from. *)
  ; key : string
        (** Names the document inside the editor. The editor opens the same key
            with what was last typed into it, so an edit never reuses one. *)
  ; title : string
  ; editor_name : string  (** Shown to the others who edit the file. *)
  }

val ticket : secret:Secret.t -> edit -> string
(** The edit itself, signed by masc, in characters a path takes as they are.
    It names the edit in the addresses the editor calls, so masc keeps no list
    of open edits and a restart forgets none. It is no credential: the
    editor's server has to sign the request that brings it. *)

val documents_prefix : string
val saves_prefix : string
(** The paths, before the ticket, where the editor's server reads the workbook
    and says what became of the edit. *)

val configuration : secret:Secret.t -> masc:Origin.t -> edit -> Yojson.Safe.t
(** The signed configuration that opens a workbook for editing. [masc] is
    where the editor's server reaches this masc. *)

type refusal =
  | Unsigned
  | Wrong_signature
  | Unreadable of string
  | Not_a_ticket  (** masc did not sign it, or signed it with another secret. *)
  | Not_from_the_editor  (** Signed, but it is a browser's configuration. *)
  | Another_document
  | Another_edit

val refusal_to_string : refusal -> string

val admit_read :
  secret:Secret.t -> masc:Origin.t -> authorization:string option -> ticket:string -> (edit, refusal) result
(** The edit whose workbook the editor's server asks for. *)

val edit_of_ticket : secret:Secret.t -> string -> (edit, refusal) result
(** The edit a ticket names, for a caller that has shown who it is in another
    way. *)

type news =
  | Being_edited
  | Closed_unchanged
  | Saved of
      { file : Uri.t
            (** At the editor that masc knows, whatever server the message
                names. *)
      ; still_open : bool
      }
  | Not_saved of { still_open : bool }
      (** The editor could not write the file. What was typed is not in masc. *)

val news :
  secret:Secret.t
  -> editor:Origin.t
  -> authorization:string option
  -> ticket:string
  -> (edit * news, refusal) result
(** What the editor's server says about the edit of this ticket. Only the signed content of
    the header counts, not the body beside it. *)
