module Draw = Keeper_portrait_draw
module Art = Keeper_portrait_illustration
module Plates = Keeper_portrait_plates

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

(* Coordinates on the paintings: the altar slab and the foreground path
   have different heights and perspectives. Scale the figure with the floor
   on which it stands. Light enters the chapel from the right-hand window
   and descends from the eclipse to the left of the figure on the path. *)
let staging = function
  | Chapel -> Plates.chapel_scene, 0.70, 0.69, 0.51, -0.34
  | Eclipse -> Plates.eclipse_scene, 0.77, 0.85, 0.62, 0.47

let shadow ~x ~y ~radius ~cast =
  let ellipse u v = Float.max 0.0 (1.0 -. u *. u -. v *. v) in
  let dx = x /. radius and dy = y /. radius in
  if Float.abs dx > 2.3 || Float.abs dy > 0.50 then 1.0
  else
    let contact = ellipse dx (dy /. 0.15) in
    let cast_shadow = ellipse ((dx -. cast) /. 1.70) ((dy -. 0.065) /. 0.27) in
    1.0 -. 0.53 *. contact *. contact -. 0.23 *. cast_shadow *. cast_shadow

let render scene ~style body equipment width =
  let height = (width * 9 + 8) / 16 in
  let painted, anchor_x, anchor_y, scale, cast = staging scene in
  let sample = Art.plate_sample painted ~width:(float_of_int width) in
  let sprite_edge = int_of_float (Float.round (float_of_int height *. scale)) in
  let size = match Draw.size_of_int sprite_edge with
    | Some size -> size
    | None -> invalid_arg "Keeper scene staging exceeds the character raster range"
  in
  let sprite, ground_row = Draw.render_character ~style body equipment size in
  let centre = int_of_float (Float.round (anchor_x *. float_of_int width)) in
  let ground = int_of_float (Float.round (anchor_y *. float_of_int height)) in
  let left = centre - sprite_edge / 2 and top = ground - ground_row in
  let radius = float_of_int sprite_edge *. (match equipment.Keeper_portrait_look.base with
    | No_dish -> 0.16 | Dish _ -> 0.23) in
  let rgba = Bytes.create (width * height * 4) in
  let coord p extent = (2.0 *. (float_of_int p +. 0.5) /. float_of_int extent) -. 1.0 in
  for y = 0 to height - 1 do
    let v = coord y height in
    for x = 0 to width - 1 do
      let floor = sample (coord x width) v in
      let light = shadow ~x:(float_of_int (x - centre)) ~y:(float_of_int (y - ground)) ~radius ~cast in
      let tx = x - left and ty = y - top in
      let inside = tx >= 0 && ty >= 0 && tx < sprite_edge && ty < sprite_edge in
      let src = 4 * (ty * sprite_edge + tx) in
      let alpha = if inside then Char.code sprite.rgba.[src + 3] else 0 in
      let blend channel background =
        let bg = int_of_float (Float.round (float_of_int background *. light)) in
        if alpha = 0 then Char.chr bg
        else
          let fg = Char.code sprite.rgba.[src + channel] in
          Char.chr ((alpha * fg + (255 - alpha) * bg + 127) / 255)
      in
      let dst = 4 * (y * width + x) in
      Bytes.set rgba dst (blend 0 floor.red);
      Bytes.set rgba (dst + 1) (blend 1 floor.green);
      Bytes.set rgba (dst + 2) (blend 2 floor.blue);
      Bytes.set rgba (dst + 3) '\255'
    done
  done;
  { width; height; rgba = Bytes.unsafe_to_string rgba }
