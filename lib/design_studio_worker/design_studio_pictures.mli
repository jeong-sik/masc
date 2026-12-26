(** The pictures that a Keeper sends with a page. They are files of the folder
    that the Keepers share with masc. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

val given : Kit.t -> Tools.picture_file list option -> (Words.picture list option, Reply.refusal) result
(** Once their bytes are kept. No link is followed, so nothing outside of the
    folder is read. *)
