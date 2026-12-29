(** Closed export formats supported by collaborative artifact drafts
    (RFC workspace-documents-are-written-together §4.7). *)

type t =
  | Docx
  | Pptx
  | Pdf
  | Xlsx
  | Hwpx
  | Hwp

val all : t list
(** Every export format in canonical display order. *)

val to_string : t -> string
(** Canonical wire token: ["docx"], ["pptx"], ["pdf"], ["xlsx"], ["hwpx"],
    or ["hwp"]. *)

val of_string : string -> t option
(** Strict inverse of {!to_string}. Only exact lowercase tokens parse; anything
    else is [None]. *)

val to_document_format : t -> Document_format.t
(** The {!Document_format.t} that {!Media_format.detect} must verify on the
    exported bytes. *)

val extension : t -> string
(** File extension with leading dot ([".docx"], [".pptx"], [".pdf"], [".xlsx"],
    [".hwpx"], [".hwp"]). *)

val output_filename : t -> string
(** Closed tar entry filename emitted by the document renderer worker
    (["export.docx"], ["export.pptx"], ["export.pdf"], ["export.xlsx"],
    ["export.hwpx"], ["export.hwp"]). *)
