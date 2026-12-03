type motif = Votives | Stars

(* A short rounded brushstroke with one pixel of edge coverage. It visits
   only the clipped rectangle around the stroke, even at wallpaper size. *)
let stroke rgba ~width ~height (red, green, blue) opacity radius x0 y0 x1 y1 =
  let dx = x1 -. x0 and dy = y1 -. y0 in
  let length_sq = dx *. dx +. dy *. dy in
  let reach = radius +. 0.5 in
  let first a b = max 0 (int_of_float (floor (Float.min a b -. reach))) in
  let last edge a b = min (edge - 1) (int_of_float (ceil (Float.max a b +. reach))) in
  for y = first y0 y1 to last height y0 y1 do
    for x = first x0 x1 to last width x0 x1 do
      let px = float_of_int x +. 0.5 -. x0 and py = float_of_int y +. 0.5 -. y0 in
      let t = if length_sq = 0.0 then 0.0
        else Float.max 0.0 (Float.min 1.0 ((px *. dx +. py *. dy) /. length_sq)) in
      let u = px -. t *. dx and v = py -. t *. dy in
      let distance = Float.sqrt (u *. u +. v *. v) in
      if distance < reach then begin
        let alpha = opacity *. Float.min 1.0 (reach -. distance) in
        let base = 4 * (y * width + x) in
        let mix i pigment =
          let original = Char.code (Bytes.get rgba i) in
          let value = float_of_int original +. alpha *. float_of_int (pigment - original) in
          Bytes.set rgba i (Char.chr (int_of_float (Float.round value)))
        in
        mix base red; mix (base + 1) green; mix (base + 2) blue
      end
    done
  done

let paint motif ~seed ~width ~height ~scale ~x ~y rgba =
  let line colour opacity radius x0 y0 x1 y1 =
    stroke rgba ~width ~height colour opacity (radius *. scale)
      (x +. x0 *. scale) (y +. y0 *. scale)
      (x +. x1 *. scale) (y +. y1 *. scale) in
  let dot colour opacity radius u v = line colour opacity radius u v u v in
  let iron = 42, 31, 33 and brass = 150, 105, 56 in
  let shelf u = 0.035 *. u in
  (match motif with
   | Votives ->
       let leg u =
         let v = shelf u in
         line iron 0.92 1.35 u v u (v +. 11.0);
         line brass 0.65 0.50 (u -. 0.5) v (u -. 0.5) (v +. 10.0);
         line iron 0.90 1.10 (u -. 2.4) (v +. 11.0) (u +. 2.4) (v +. 11.0) in
       leg (-25.0); leg 25.0;
       line iron 0.95 1.9 (-33.0) (shelf (-33.0)) 33.0 (shelf 33.0);
       line brass 0.90 0.72 (-33.0) (shelf (-33.0) -. 1.1) 33.0 (shelf 33.0 -. 1.1)
   | Stars -> ());
  let unit_byte i = float_of_int (String.get_uint8 seed i) /. 255.0 in
  let count = 3 + String.get_uint8 seed 8 mod 4 in
  for i = 0 to count - 1 do
    let offset = 9 + 3 * i in
    let position = (float_of_int i +. 0.18 +. 0.64 *. unit_byte offset) /. float_of_int count in
    let u = 61.0 *. (position -. 0.5) in
    let v = shelf u -. 6.0 -. 16.0 *. unit_byte (offset + 1) in
    let strength = 0.70 +. 0.65 *. unit_byte (offset + 2) in
    match motif with
    | Votives ->
        let wax = 213, 167, 106 in
        line iron 0.86 1.7 u (shelf u -. 1.0) u (v +. 3.0);
        line wax 0.96 1.20 u (shelf u -. 2.0) u (v +. 2.2);
        line brass 0.95 0.85 (u -. 1.8) (shelf u -. 1.5) (u +. 1.8) (shelf u -. 1.5);
        dot (246, 142, 48) 0.11 (4.0 *. strength) u v;
        line (255, 189, 89) 0.85 (1.15 *. strength) u v (u +. 0.24) (v -. 1.40 *. strength);
        line (255, 238, 179) 0.98 (0.63 *. strength) u (v +. 0.18) u (v -. 0.90 *. strength)
    | Stars ->
        let u = u *. 1.45 and v = v *. 1.45 in
        dot (248, 211, 158) 0.12 (2.5 *. strength) u v;
        dot (251, 229, 193) 0.88 (1.00 *. strength) u v
  done
