(** The pictures that a Keeper sends with a page. *)

module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

val given :
  Kit.t -> files:(string * Lane_addon_call_context.file) list -> Tools.picture_file list option ->
  (Words.picture list option, Reply.refusal) result
(** Once their bytes are kept. [files] as in {!Design_studio_shared.handed_over}. *)
