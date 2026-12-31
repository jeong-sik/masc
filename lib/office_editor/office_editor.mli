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

val ticket_at : prefix:string -> string -> string option
(** The ticket in the target of a request, when it is [prefix] and a ticket's
    characters and nothing else: no query, no further segment. *)

val documents_prefix : string
val saves_prefix : string
(** The paths, before the ticket, where the editor's server reads the workbook
    and says what became of the edit. *)

val configuration : secret:Secret.t -> masc:Public_base_url.t -> edit -> Yojson.Safe.t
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
  secret:Secret.t -> masc:Public_base_url.t -> authorization:string option -> ticket:string -> (edit, refusal) result
(** The edit whose workbook the editor's server asks for. *)

val edit_of_ticket : secret:Secret.t -> string -> (edit, refusal) result
(** The edit a ticket names, for a caller that has shown who it is in another
    way. *)

(** What a save of a workbook loses is known by saving it. Before a person types,
    the editor's server opens the workbook, changes nothing and saves it, and
    masc compares the two (D4 of the design).

    That server signs its request for the script of a trial and not the one for
    the workbook, which the script opens. So the name of a trial is a secret: it
    is random, and it leads to the workbook only while the trial runs. *)
module Trial : sig
  val prefix : string
  (** The path of a trial's files, before its name. *)

  type file =
    | Script
    | Workbook

  val file_at : string -> (string * file) option
  (** The trial's name and the file in the target of a request, when it is one of
      a trial's two addresses and nothing else. *)

  val service : editor:Public_base_url.t -> string
  (** Where the editor's server takes an order. *)

  val order : secret:Secret.t -> masc:Public_base_url.t -> string -> string
  (** The body that has the editor's server run the script of the trial. *)

  val script : masc:Public_base_url.t -> string -> string
  (** Opens the workbook in the editor and saves it as it is. *)

  val admit_script :
    secret:Secret.t
    -> masc:Public_base_url.t
    -> authorization:string option
    -> string
    -> (unit, refusal) result

  val saved : editor:Public_base_url.t -> string -> (Uri.t, string) result
  (** The saved workbook that the answer to an order names, at the editor that
      masc knows. *)
end

type news =
  | Being_edited  (** Someone joined the edit, for the first time or again. *)
  | Closed_unchanged  (** Nobody is left and nothing was typed. *)
  | Saved of
      { file : Uri.t
            (** At the editor that masc knows, whatever server the message
                names. *)
      ; edited_at : float
            (** The last change in the file, by the editor's clock. Saving the
                same content again gives the same time. *)
      ; still_open : bool
      }
  | Not_saved of
      { edited_at : float
      ; still_open : bool
      }
      (** The editor could not write the file. What was typed is not in masc. *)

val news :
  secret:Secret.t
  -> editor:Public_base_url.t
  -> authorization:string option
  -> ticket:string
  -> (edit * news, refusal) result
(** What the editor's server says about the edit of this ticket. Only the signed content of
    the header counts, not the body beside it. *)
