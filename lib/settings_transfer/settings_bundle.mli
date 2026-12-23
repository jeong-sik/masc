(** The settings file that moves from one server to another
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 3).

    A value of {!t} proves the envelope: known items, document names that stay
    inside their folder, no name twice, and content that matches its digest.
    It does not prove that a document is one its store accepts; the import
    preview asks the store. [origin] says where the file came from and never
    where it is written.

    Bodies can hold confidential settings. Do not log them. *)

module Document_name : sig
  type t = private string
  (** A relative path of plain segments, such as ["alpha.toml"] or
      ["my-skill/references/usage.md"]. *)

  val of_string : string -> t option
  (** [None] for an empty name or segment, ["."], [".."], a leading or
      trailing slash, a backslash or a control character. *)

  val to_string : t -> string

  val folder : t -> (t * string) option
  (** The first segment and the path below it. [None] for a single segment. *)
end

type document = private
  { name : Document_name.t
  ; content : string
  ; sha256 : string
  }

type section = private
  { item : Settings_item.t
  ; documents : document list
  }
(** A ticked item with nothing in it keeps its empty section, so a reader can
    tell "there were none" from "it was not ticked". *)

type origin =
  { masc_version : string  (** The release that wrote the file. *)
  ; base_path : string
  ; config_root : string
  }

type left_out_reason =
  | Persons_own  (** Only its owner reads it. Nothing of its text is in the file. *)
  | Not_recognized  (** No item covers this file of the configuration folder. *)

type left_out =
  { path : string
  ; reason : left_out_reason
  }

type t = private
  { origin : origin
  ; sections : section list  (** In the order of {!Settings_item.all}. *)
  ; left_out : left_out list
  }

type error =
  | Invalid_json of string
  | Invalid_envelope of string
  | Unsupported_version of int
  | Unknown_item of string
  | Duplicate_item of Settings_item.t
  | Invalid_document_name of
      { item : Settings_item.t
      ; name : string
      }
  | Duplicate_document of
      { item : Settings_item.t
      ; name : Document_name.t
      }
  | Not_text of
      { item : Settings_item.t
      ; name : Document_name.t
      }  (** The file is JSON, which holds UTF-8 text only. *)
  | Digest_mismatch of
      { item : Settings_item.t
      ; name : Document_name.t
      }

val make
  :  origin:origin
  -> left_out:left_out list
  -> (Settings_item.t * (string * string) list) list
  -> (t, error) result
(** Each item with its [(name, content)] documents. Every document is kept
    byte for byte or the whole file is an error. *)

val find_section : t -> Settings_item.t -> section option
(** [None] when the item was not ticked. *)
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, error) result
(** Refuses missing, unknown and duplicate fields. *)

val to_string : t -> string
val of_string : string -> (t, error) result

val error_to_string : error -> string
(** Names the item and the document, never their content. *)
