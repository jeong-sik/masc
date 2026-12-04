(** The same Candle identity is available to image-only endpoints through the
    prompt, and as a portrait to runtimes that can also read images. *)
val prompt : body:Keeper_portrait_look.body -> equipment:Keeper_portrait_look.equipment ->
  claim:string -> string

val scene_prompt : Keeper_portrait_scene.t -> body:Keeper_portrait_look.body ->
  equipment:Keeper_portrait_look.equipment -> claim:string -> string

val reference : body:Keeper_portrait_look.body -> equipment:Keeper_portrait_look.equipment ->
  (string, string) result
(** The Keeper’s full outfit as a PNG, ready for an image-input runtime. *)
