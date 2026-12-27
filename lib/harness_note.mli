(** A bounded, masked submission excerpt. A preview and a recorded
    quotation have the same representation. *)
type t = private string

val mask_for_review : string -> string
(** Protect named values in prose and JSON as well as recognizable tokens.
    Titles and quotations share the same rule. Only a preview is clipped. *)

val of_references : string list -> (t option, string) result
(** Consider only the submitted note references. Mask before cutting. *)

val of_string : string -> (t, string) result
(** Read a previously shown excerpt verbatim. Invalid or oversized text
    must not silently become a different quotation. *)
