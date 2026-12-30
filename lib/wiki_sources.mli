(** The [## Sources] section of a page body. Pure.

    One source per line: [- <kind>:<target>], with an optional space after the
    colon and an optional note after the target. The section is the only place
    a page keeps its sources; [masc_wiki_create] and the lint read it here.
    Whether the thing a reference names exists is not checked: that needs the
    Board or the artifact store. *)

type reference =
  | Repo of
      { repository : string
      ; commit : string  (** A full Git object id. *)
      ; path : string
      }  (** [repo:<repository>@<commit>:<path>] *)
  | Board of Board_types.Post_id.t  (** [board:<post id>] *)
  | Artifact of
      { id : string  (** {!Published_artifact.valid_id}. *)
      ; revision : int  (** From 1. *)
      }  (** [artifact:<id>@<revision>] *)
  | Url of string  (** [url:<address>], absolute [http] or [https]. *)

type t =
  { references : reference list  (** In reading order. *)
  ; hearsay : int
    (** [said:] lines. There is nothing to read again, so they are not
        references. *)
  ; unread : string list
    (** Lines that begin with one of the four kinds and do not have its form,
        as written after the dash. *)
  }

val forms : string list
(** How each kind of reference is written, for a message to a writer. *)

val of_body : string -> t
(** The sources under the first [## Sources] heading, up to the next heading.
    A page without that heading has none. Lines inside a fenced code block and
    lines of any other shape are passed over. *)
