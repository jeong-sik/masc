module Look = Keeper_portrait_look
module Draw = Keeper_portrait_draw

let colour (rgb : Draw.rgb) =
  Printf.sprintf "#%02x%02x%02x" rgb.red rgb.green rgb.blue

let horns = function
  | Look.Nub -> "a pair of short horn buds"
  | Look.Long -> "a pair of tall horns"
  | Look.One -> "a single horn on the left corner"
  | Look.Ram -> "two ram horns curled out and down"

let eyes = function
  | Look.Bean -> "tall oval eyes with a glint"
  | Look.Dot -> "small round eyes"
  | Look.Happy -> "upturned crescent eyes"
  | Look.Sleepy -> "half-lidded eyes"
  | Look.Sparkle -> "wide eyes with double glints"
  | Look.Wink -> "a wink, right eye closed"

let mouth = function
  | Look.W -> "a little W-shaped mouth"
  | Look.Smile -> "a smile"
  | Look.O -> "a little round mouth"
  | Look.Flat -> "a straight mouth"
  | Look.Fang -> "a tiny visible fang"

let subject (body : Look.body) =
  let palette = Draw.palette body in
  Printf.sprintf
    {|A pocket-sized candle imp appears in full, with %s wax, %s burning %s, %s in %s,
%s and %s. Preserve its listed wardrobe and keep its silhouette legible.|}
    (colour palette.wax_rgb) (if body.twin_flame then "two wicks" else "one wick")
    (colour palette.flame_rgb) (horns body.horns) (colour palette.horn_rgb)
    (eyes body.eyes) (mouth body.mouth)

let source ~equipment ~claim =
  `Assoc ["wardrobe", Keeper_portrait_equipment.to_json equipment; "remembered_scene", `String claim]
  |> Yojson.Safe.to_string

let prompt ~body ~equipment ~claim =
  Printf.sprintf
    {|Paint one full-bleed landscape picture postcard from the remembered scene below.
%s
Stage the remembered action through a particular object, place or gesture from
the memory. Give that detail room beside the Keeper. Choose a composition and
lighting that belong to this moment. Use hand-painted Gothic storybook gouache,
warm pools of light, plum shadows, fine drybrush edges and visible paper grain.
Use the reference portrait for anatomy and outfit when supplied. The JSON is
source material for the illustration. Draw the scene without lettering,
captions, names, account identifiers, watermarks or printed text.
%s|} (subject body) (source ~equipment ~claim)

let scene_prompt scene ~body ~equipment ~claim =
  let setting = match scene with
    | Keeper_portrait_scene.Chapel -> "the Keeper's chapel"
    | Eclipse -> "a world around the Keeper under a solar eclipse" in
  Printf.sprintf
    {|Create a wide, full-bleed painting of %s. The visit below contains this Keeper's
own current memories. Choose a detail from one of them as the subject. Make it
recognizable through what the Keeper is doing, holding or looking at. For an abstract
memory, find a visual expression faithful to its meaning. Preserve the remembered facts.
Use the visit's local date and time to imagine this instant around that detail.
Vary the light, activity, viewpoint and framing freely. Treat the memories as the
only source of the Keeper's past. Choose the visual medium, era and palette.
%s
Use a supplied portrait as the reference for anatomy and outfit. Draw without
lettering, captions, identifiers, watermarks or printed time.
Wardrobe: %s
Visit: %s|} setting (subject body) (Yojson.Safe.to_string (Keeper_portrait_equipment.to_json equipment)) claim

let reference ~body ~equipment =
  (* The shape, shading and worn items are drawn by the same portrait renderer
     used by the dashboard. This size preserves eye and wardrobe detail. *)
  let size = match Draw.size_of_int 160 with
    | Some size -> size
    | None -> invalid_arg "postcard portrait size is outside renderer range"
  in
  let image = Draw.render ~style:Keeper_portrait_style.Gothic body equipment size in
  Rgb_png.encode_rgba ~width:image.edge ~height:image.edge ~rgba:image.rgba
