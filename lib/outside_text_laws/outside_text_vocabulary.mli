(** The vocabulary of session writers and tool effects in patches. *)
open Outside_text_laws

val standing : standing -> string
val effect_name : effect_kind -> string
val standings : standing list
val channel_writer : standing -> bool
val channel_writers : standing list
val channel_writer_named : string -> standing option
val outward_effects : effect_kind list
val standing_named : string -> standing option
val effect_named : string -> effect_kind option
