open Result.Syntax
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

(* The sentences around the variable parts live in config/prompts/keeper.postcard.*.md.
   A key the registry cannot render is an [Error]: the caller must not send a
   postcard request whose instructions were silently dropped. [required]
   names the placeholders the effective template must hold, so an operator
   override that leaves the memory out is an [Error] too. *)
let render ?(required = []) key vars =
  Prompt_registry.resolve_and_render_prompt_template ~required_variables:required key vars
  |> Result.map (fun (_resolution, text) -> String.trim text)

let subject (body : Look.body) =
  let palette = Draw.palette body in
  render Prompt_names.keeper_postcard_subject
    [ "wax_colour", colour palette.wax_rgb
    ; "wicks", (if body.twin_flame then "two wicks" else "one wick")
    ; "flame_colour", colour palette.flame_rgb
    ; "horns", horns body.horns
    ; "horn_colour", colour palette.horn_rgb
    ; "eyes", eyes body.eyes
    ; "mouth", mouth body.mouth
    ]

let source ~equipment ~claim =
  `Assoc ["wardrobe", Keeper_portrait_equipment.to_json equipment; "remembered_scene", `String claim]
  |> Yojson.Safe.to_string

let prompt ~body ~equipment ~claim =
  let* subject = subject body in
  render ~required:[ "source" ] Prompt_names.keeper_postcard_memory
    [ "subject", subject; "source", source ~equipment ~claim ]

let scene_prompt scene ~body ~equipment ~claim =
  let setting = match scene with
    | Keeper_portrait_scene.Chapel -> "the Keeper's chapel"
    | Eclipse -> "a world around the Keeper under a solar eclipse" in
  let* subject = subject body in
  render ~required:[ "visit" ] Prompt_names.keeper_postcard_visit
    [ "setting", setting
    ; "subject", subject
    ; "wardrobe", Yojson.Safe.to_string (Keeper_portrait_equipment.to_json equipment)
    ; "visit", claim
    ]

let reference ~body ~equipment =
  (* The shape, shading and worn items are drawn by the same portrait renderer
     used by the dashboard. This size preserves eye and wardrobe detail. *)
  let size = match Draw.size_of_int 160 with
    | Some size -> size
    | None -> invalid_arg "postcard portrait size is outside renderer range"
  in
  let image = Draw.render ~style:Keeper_portrait_style.Gothic body equipment size in
  Rgb_png.encode_rgba ~width:image.edge ~height:image.edge ~rgba:image.rgba
