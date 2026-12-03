module Style = Keeper_portrait_style

type rgb = { red : int; green : int; blue : int }

let rgb red green blue = { red; green; blue }
let clamp t = Float.max 0.0 (Float.min 1.0 t)
let mix a b t =
  let t = clamp t in
  let channel x y = x + int_of_float (Float.round (float_of_int (y - x) *. t)) in
  rgb (channel a.red b.red) (channel a.green b.green) (channel a.blue b.blue)

let night = rgb 15 16 35
let oxblood = rgb 79 18 37
let vermilion = rgb 229 72 55
let bone = rgb 247 216 170
let copper = rgb 150 90 82
let gilt = rgb 233 195 122
let midnight = rgb 30 36 74
let sq x = x *. x

(* Choose the smallest source level that still covers the output diameter.
   Pixel centres align with texel centres. Linear sampling within that level
   keeps leadwork and etched contours legible down to terminal size. *)
let plate_sample levels ~width =
  let level = Array.fold_left (fun ((current_width, _, _) as selected) ((n, _, _) as next) ->
    if n < current_width && float_of_int n >= width then next else selected) levels.(0) levels in
  let columns, rows, pixels = level in
  let axis edge v =
    let coord = Float.max 0.0 (Float.min (float_of_int (edge - 1))
        ((v +. 1.0) *. 0.5 *. float_of_int edge -. 0.5)) in
    let lower = int_of_float coord in
    lower, min (edge - 1) (lower + 1), coord -. float_of_int lower
  in
  fun u v ->
    let x0, x1, fx = axis columns u and y0, y1, fy = axis rows v in
    let a = 3 * (y0 * columns + x0) and b = 3 * (y0 * columns + x1) in
    let c = 3 * (y1 * columns + x0) and d = 3 * (y1 * columns + x1) in
    let read i = float_of_int (Char.code pixels.[i]) in
    let channel i =
      let upper = (1.0 -. fx) *. read (a + i) +. fx *. read (b + i) in
      let lower = (1.0 -. fx) *. read (c + i) +. fx *. read (d + i) in
      int_of_float (Float.round ((1.0 -. fy) *. upper +. fy *. lower))
    in
    rgb (channel 0) (channel 1) (channel 2)

let backdrop style ~hue ~sky ~rim ~light ~radius ~pixel =
  let phase = Float.sin (2.0 *. Float.pi *. hue) in
  let classic x y r =
    let star cx cy size =
      Float.abs (x -. cx) +. 0.60 *. Float.abs (y -. cy) < size
    in
    if r > 0.973 then rim
    else if star (-0.63) (-0.33 +. phase *. 0.14) 0.053
         || star (-0.48) (-0.59 -. phase *. 0.07) 0.020
         || star 0.61 (-0.44 -. phase *. 0.13) 0.040
         || star 0.72 (-0.21 +. phase *. 0.06) 0.021 then light
    else
      let halo = clamp (1.0 -. (sq (x +. 0.10) +. sq (y +. 0.35)) *. 1.65) in
      mix (mix night sky (0.82 -. 0.31 *. sq r)) rim (0.42 *. sq halo)
  in
  let painted levels rim_shadow rim_light =
    let sample = plate_sample levels ~width:(2.0 *. radius /. pixel) in
    fun x y r ->
      if r > 0.978 then mix rim_shadow rim_light (clamp (0.48 -. y *. 0.60 -. x *. 0.27))
      else sample (x /. radius) (y /. radius)
  in
  let sample = match style with
    | Style.Classic -> classic
    | Style.Gothic -> painted Keeper_portrait_plates.gothic midnight gilt
    | Style.Gore -> painted Keeper_portrait_plates.gore oxblood vermilion
  in
  fun x y ->
    let r2 = (sq x +. sq y) /. sq radius in
    if r2 >= 1.0 then None else Some (sample x y (Float.sqrt r2))

let pigment style colour = match style with
  | Style.Classic -> colour
  | Style.Gothic -> mix colour (rgb 141 134 195) 0.15
  | Style.Gore -> mix colour (rgb 198 112 90) 0.20

(* An uneven lip of molten wax. The three falls have different widths and
   lengths. Its boundaries and highlights move with the candle during a bob. *)
let melted_lip u =
  let fall x width depth =
    let dx = (u -. x) /. width in
    let cap = 1.0 -. dx *. dx in
    if cap <= 0.0 then 0.0 else depth *. Float.sqrt cap
  in
  0.113 +. (0.023 *. Float.cos (6.7 *. u)) +.
  Float.max (fall (-0.76) 0.103 0.50)
    (Float.max (fall 0.04 0.078 0.19) (fall 0.64 0.15 0.34))

let classic_wax ~base ~u ~v =
  let edge = clamp (0.20 +. 0.28 *. u +. 0.39 *. sq u +. 0.12 *. sq v) in
  let shine = clamp (1.0 -. Float.abs (u +. 0.71) *. 7.5) in
  let pool = sq ((u +. 0.04) /. 0.68) +. sq ((v -. 0.046) /. 0.030) in
  if pool < 1.0 then
    let centre = clamp (0.93 -. Float.sqrt pool) in
    mix (mix base copper (0.40 *. centre)) bone (0.21 +. 0.50 *. sq shine)
  else
    let surface = mix base (rgb 93 65 112) (0.53 *. edge) in
    let surface = mix surface (rgb 255 246 211) ((0.27 *. sq shine) +. 0.12 *. sq (1.0 -. v)) in
    let rolled_edge = v -. 0.36 *. melted_lip u in
    if rolled_edge < 0.0 then mix surface (rgb 255 245 215) (0.27 +. 0.12 *. shine)
    else mix surface (rgb 132 99 143) (0.23 *. clamp (1.0 -. rolled_edge /. 0.024))

let wax style ~pixel =
  let glazed levels =
    let sample = plate_sample levels ~width:(2.0 /. pixel) in
    fun ~base ~u ~v ->
      let texel = sample u (2.0 *. v -. 1.0) in
      (* Dye the body with the Keeper's wax; relief highlights still reflect
         the illuminant. Both copper wire and the red seal keep their colour. *)
      let dye paint pigment =
        let reflected = float_of_int paint /. 255.0 in
        let absorption = 0.92 -. (0.29 *. sq reflected) in
        int_of_float (Float.round (float_of_int paint *.
          (1.0 -. absorption *. (1.0 -. float_of_int pigment /. 255.0))))
      in
      let colour = rgb (dye texel.red base.red) (dye texel.green base.green) (dye texel.blue base.blue) in
      let edge = clamp (0.16 +. 0.28 *. u +. 0.44 *. sq u) in
      mix colour night (0.38 *. edge)
  in
  match style with
  | Style.Classic -> classic_wax
  | Style.Gothic -> glazed Keeper_portrait_plates.gothic_wax
  | Style.Gore -> glazed Keeper_portrait_plates.gore_wax
