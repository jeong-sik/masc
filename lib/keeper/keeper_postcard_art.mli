(** The same Candle identity is available to image-only endpoints through the
    prompt, and as a portrait to runtimes that can also read images. *)
val prompt : body:Keeper_portrait_look.body -> equipment:Keeper_portrait_look.equipment ->
  claim:string -> (string, string) result

(* [prompt] and [scene_prompt] read the managed prompts [keeper.postcard.memory],
   [keeper.postcard.visit] and [keeper.postcard.subject]. [Error] carries the
   registry's reason when one of them cannot be rendered. *)
val scene_prompt : Keeper_portrait_scene.t -> body:Keeper_portrait_look.body ->
  equipment:Keeper_portrait_look.equipment -> claim:string -> (string, string) result

val reference : body:Keeper_portrait_look.body -> equipment:Keeper_portrait_look.equipment ->
  (string, string) result
(** The Keeper’s full outfit as a PNG, ready for an image-input runtime. *)
