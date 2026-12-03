module Draw = Keeper_portrait_draw
module Art = Keeper_portrait_illustration
module Plates = Keeper_portrait_plates
module Lights = Keeper_portrait_scene_lights

type t = Chapel | Eclipse

let to_string = function Chapel -> "chapel" | Eclipse -> "eclipse"
let of_string = function "chapel" -> Some Chapel | "eclipse" -> Some Eclipse | _ -> None

type size = int
let min_width = 64
(* The native landscape is 960 px wide. A larger buffer only magnifies it. *)
let max_width = 960
let size_of_width n = if n >= min_width && n <= max_width then Some n else None
let width_of_size n = n

type image = { width : int; height : int; rgba : string }

(* Footing and light direction are coordinates in the uncropped paintings. *)
type stage = {
  plate : (int * int * string) array;
  footing_x : float;
  footing_y : float;
  figure_scale : float;
  cast : float;
  lights_x : float;
  lights_y : float;
}

let staging scene alternate =
  match scene, alternate with
  | Chapel, false -> { plate = Plates.chapel_scene; footing_x = 0.70;
      footing_y = 0.69; figure_scale = 0.51; cast = -0.34; lights_x = 0.15; lights_y = 0.76 }
  | Chapel, true -> { plate = Plates.chapel_cloister; footing_x = 0.70;
      footing_y = 0.80; figure_scale = 0.52; cast = 0.40; lights_x = 0.36; lights_y = 0.83 }
  | Eclipse, false -> { plate = Plates.eclipse_scene; footing_x = 0.77;
      footing_y = 0.85; figure_scale = 0.62; cast = 0.47; lights_x = 0.19; lights_y = 0.31 }
  | Eclipse, true -> { plate = Plates.eclipse_observatory; footing_x = 0.72;
      footing_y = 0.82; figure_scale = 0.55; cast = 0.42; lights_x = 0.83; lights_y = 0.27 }

(* Grade the painted midtones, retaining black ink and white highlights.
   These three small lookup tables are built once for each scene render. *)
let pigment_curve shift =
  Array.init 256 (fun value ->
    let level = float_of_int value /. 255.0 in
    int_of_float (Float.round (float_of_int value +. shift *. 4.0 *. level *. (1.0 -. level))))

let shadow ~x ~y ~radius ~cast =
  let ellipse u v = Float.max 0.0 (1.0 -. u *. u -. v *. v) in
  let dx = x /. radius and dy = y /. radius in
  if Float.abs dx > 2.3 || Float.abs dy > 0.50 then 1.0
  else
    let contact = ellipse dx (dy /. 0.15) in
    let cast_shadow = ellipse ((dx -. cast) /. 1.70) ((dy -. 0.065) /. 0.27) in
    1.0 -. 0.53 *. contact *. contact -. 0.23 *. cast_shadow *. cast_shadow

let render scene ~style ~name equipment width =
  let height = (width * 9 + 8) / 16 in
  let seed = Agent_core_sha256.(digest_string ("masc.keeper-portrait.sanctuary\000" ^ name) |> to_raw_string) in
  (* Each scene has its own composition, orientation and camera distance.
     Its temperature and tint are the Keeper's across both settings. *)
  let offset = match scene with Chapel -> 0 | Eclipse -> 3 in
  let composition = String.get_uint8 seed offset in
  let stage = staging scene (composition land 1 <> 0) in
  let facing = if composition land 2 = 0 then 1.0 else -1.0 in
  let zoom = 1.0 +. 0.14 *. float_of_int (String.get_uint16_be seed (offset + 1)) /. 65535.0 in
  let pigment i = float_of_int (String.get_uint8 seed i) /. 127.5 -. 1.0 in
  let warmth = pigment 6 and tint = pigment 7 in
  let reds = pigment_curve (30.0 *. warmth +. 12.0 *. tint) in
  let greens = pigment_curve (-24.0 *. tint) in
  let blues = pigment_curve (-34.0 *. warmth +. 10.0 *. tint) in
  let sample = Art.plate_sample stage.plate ~width:(float_of_int width *. zoom) in
  let sprite_edge = int_of_float (Float.round (float_of_int height *. stage.figure_scale *. zoom)) in
  let size = match Draw.size_of_int sprite_edge with
    | Some size -> size
    | None -> invalid_arg "Keeper scene staging exceeds the character raster range"
  in
  let sprite, ground_row = Draw.render_character ~style (Keeper_portrait_look.body_of_name name) equipment size in
  let projected extent direction point =
    (0.5 +. direction *. (point -. 0.5) *. zoom) *. float_of_int extent in
  let centre = int_of_float (Float.round (projected width facing stage.footing_x)) in
  let ground = int_of_float (Float.round (projected height 1.0 stage.footing_y)) in
  let cast = facing *. stage.cast in
  let left = centre - sprite_edge / 2 and top = ground - ground_row in
  let radius = float_of_int sprite_edge *. (match equipment.Keeper_portrait_look.base with
    | No_dish -> 0.16 | Dish _ -> 0.23) in
  let rgba = Bytes.create (width * height * 4) in
  let coord extent p = ((2.0 *. (float_of_int p +. 0.5) /. float_of_int extent) -. 1.0) /. zoom in
  let columns = Array.init width (fun x -> facing *. coord width x) in
  for y = 0 to height - 1 do
    let v = coord height y in
    for x = 0 to width - 1 do
      let pigment = sample columns.(x) v in
      let dst = 4 * (y * width + x) in
      Bytes.set rgba dst (Char.chr reds.(pigment.red));
      Bytes.set rgba (dst + 1) (Char.chr greens.(pigment.green));
      Bytes.set rgba (dst + 2) (Char.chr blues.(pigment.blue));
      Bytes.set rgba (dst + 3) '\255'
    done
  done;
  let motif = match scene with Chapel -> Lights.Votives | Eclipse -> Lights.Stars in
  Lights.paint motif ~seed ~width ~height ~scale:(float_of_int width *. zoom /. 640.0)
    ~x:(projected width facing stage.lights_x) ~y:(projected height 1.0 stage.lights_y) rgba;
  (* The lights belong to the painting. The foreground pass covers only the
     sprite and its cast shadow so both can occlude what lies behind them. *)
  let shadow_w = int_of_float (ceil (radius *. 2.3)) in
  let shadow_h = int_of_float (ceil (radius *. 0.50)) in
  let x0 = max 0 (min left (centre - shadow_w)) in
  let x1 = min (width - 1) (max (left + sprite_edge - 1) (centre + shadow_w)) in
  let y0 = max 0 (min top (ground - shadow_h)) in
  let y1 = min (height - 1) (max (top + sprite_edge - 1) (ground + shadow_h)) in
  for y = y0 to y1 do
    for x = x0 to x1 do
      let light = shadow ~x:(float_of_int (x - centre)) ~y:(float_of_int (y - ground)) ~radius ~cast in
      let tx = x - left and ty = y - top in
      let inside = tx >= 0 && ty >= 0 && tx < sprite_edge && ty < sprite_edge in
      let src = 4 * (ty * sprite_edge + tx) and dst = 4 * (y * width + x) in
      let alpha = if inside then Char.code sprite.rgba.[src + 3] else 0 in
      if alpha <> 0 || light < 1.0 then
        for channel = 0 to 2 do
          let bg = int_of_float (Float.round (float_of_int (Bytes.get_uint8 rgba (dst + channel)) *. light)) in
          let value = if alpha = 0 then bg
            else (alpha * Char.code sprite.rgba.[src + channel] + (255 - alpha) * bg + 127) / 255 in
          Bytes.set_uint8 rgba (dst + channel) value
        done
    done
  done;
  { width; height; rgba = Bytes.unsafe_to_string rgba }
