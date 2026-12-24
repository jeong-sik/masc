(** The parts of a Markdown document that a surface drawing text as text can
    still lay out: headings, bullet lists and callouts. Their words stay as
    typed, inline marks included. *)

type tone =
  | Info
  | Warn
  | Bad

type t =
  | Heading of string
  | Bullets of string list
      (** An item keeps its later lines and what nests under it, without the
          indent that places them there. *)
  | Callout of
      { tone : tone
      ; text : string
      }  (** A quote that opens with [[!NOTE]], [[!TIP]], [[!IMPORTANT]],
             [[!WARNING]] or [[!CAUTION]]. *)

type span =
  { first : int
  ; stop : int
  ; part : t
  }

val lines : string -> string list
(** Split on the same line endings as Cmarkit so that a line on its own
    has the same meaning in the chat and in a public outline. *)

val of_block : string -> Cmarkit.Block.t -> span option
(** [of_block text block] reads one top-level block of the document parsed
    from [text], with the bytes of its whole lines. [None] leaves the block's
    lines as they are: any other block, an empty one, and one that holds an
    image, which is drawn as an image. *)
