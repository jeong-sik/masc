(** Which image a call of [keeper_image_read] or [keeper_analyze_image]
    names. The handlers and the call's writers
    ({!Keeper_tool_effect_vocabulary.image_read}) read it here, so a call
    the record calls a sandbox read reads the sandbox, and no other call
    does. *)

val sandbox_path : Yojson.Safe.t -> string option
(** The sandbox file the input names: a non-blank string [path], with no
    stored handle ([artifact], [attachment_id]) beside it. [None] when the
    input names a stored image, names none, or names both. *)
