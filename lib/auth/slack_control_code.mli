(** The wire format shared by Slack account links and guest invitations. *)
type kind = Link | Guest

val draw : kind -> string
(** Draw a prefixed 16-byte random value. Only the issuing store can make
    the code redeemable. *)

val contains : kind -> string -> bool
(** A complete code of this kind occurs anywhere in the text, including
    after a mention or inside a quote. Used to keep codes out of conversation
    even after they expire. Redemption requires the entire trimmed DM to
    match a live entry in the relevant store. *)

type presentation = Alone of kind | Embedded of kind

val presentation : string -> presentation option
(** Distinguish a complete trimmed code from a quote, prose, markup or
    several codes. No text is extracted or returned for redemption. *)
