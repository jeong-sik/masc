(** The wire format shared by Slack account links, Keeper owner registrations
    and guest invitations. *)
type kind = Link | Owner | Guest

val draw : kind -> string
(** Draw a prefixed 16-byte random value. Only the issuing store can make
    the code redeemable. *)

val contains : kind -> string -> bool
(** A complete code of this kind occurs anywhere in the text, including
    after a mention or inside a quote. Used to keep codes out of conversation
    even after they expire. A direct message redeems a code only when it is
    {!whole} and still has a live entry in the relevant store. *)

val all : kind -> string -> string list
(** Every code of this kind in the text, in order. *)

val whole : kind -> string -> string option
(** The code, when the text is one code of this kind and nothing else. Blanks
    around it do not count, nor do the marks Slack puts around text that was
    set as code, which a code copied from a page can arrive as, or in bold,
    italics or strikethrough. *)

val is_control : string -> bool
(** A complete code of any kind occurs in the text, so the text stays out of
    every conversation and every history read. *)
