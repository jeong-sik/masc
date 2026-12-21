module B = Keeper_chat_blocks

type t = { png : string; summary : string }

(* A chart is a local illustration. Labels and the exact source values stay
   selectable text in the message, in the same order as the numbered key. *)
let width = 960
let height = 480
let ink = 0x26374d
let paper = 0xffffff
let rule = 0xdde6ee
let colours =
  [| 0x1864d9; 0xe15d23; 0x008374; 0x8755c7; 0xc02b66; 0xab7700
   ; 0x008cbe; 0x487a14; 0xcc4859; 0x4e5978; 0xb35b91; 0x78624d |]

let colour index = function
  | Some s when String.length s = 7 && s.[0] = '#'
                && String.for_all (function '0'..'9' | 'a'..'f' | 'A'..'F' -> true | _ -> false)
                     (String.sub s 1 6) ->
    int_of_string ("0x" ^ String.sub s 1 6)
  | Some _ | None -> colours.(index mod Array.length colours)

module Canvas = struct
  (* Rasterise at double resolution, then average the four samples. *)
  let scale = 2
  let w = width * scale
  let h = height * scale
  let create () = Array.make (w * h) paper
  let channel c shift = c lsr shift land 255
  let blend fg bg alpha =
    let mix shift =
      ((channel fg shift * alpha + channel bg shift * (255 - alpha) + 127) / 255) lsl shift
    in
    mix 16 lor mix 8 lor mix 0

  let set pixels ~alpha x y c =
    if x >= 0 && y >= 0 && x < w && y < h then (
      let i = y * w + x in
      pixels.(i) <- if alpha = 255 then c else blend c pixels.(i) alpha)

  let box ?(alpha = 255) pixels c x1 y1 x2 y2 =
    let left = max 0 (min x1 x2) and right = min (w - 1) (max x1 x2) in
    for y = max 0 (min y1 y2) to min (h - 1) (max y1 y2) do
      for x = left to right do set pixels ~alpha x y c done
    done

  let dot pixels c x y radius =
    for j = -radius to radius do
      for i = -radius to radius do
        if i*i + j*j <= radius*radius then set pixels ~alpha:255 (x+i) (y+j) c
      done
    done

  let segment pixels c x1 y1 x2 y2 =
    let n = max 1 (max (abs (x2 - x1)) (abs (y2 - y1))) in
    for i = 0 to n do
      dot pixels c (x1 + (x2 - x1)*i/n) (y1 + (y2 - y1)*i/n) 3
    done

  (* A fixed numeric face for ticks, scientific notation and the legend.
     No untrusted strings or system fonts reach the rasterizer. *)
  let glyph = function
    | '0' -> 0o75557 | '1' -> 0o26227 | '2' -> 0o71747 | '3' -> 0o71717
    | '4' -> 0o55711 | '5' -> 0o74717 | '6' -> 0o74757 | '7' -> 0o71111
    | '8' -> 0o75757 | '9' -> 0o75717 | 'e' -> 0o07647 | '.' -> 0o00002
    | '-' -> 0o00700 | '+' -> 0o02720 | _ -> 0

  let number pixels c ~center ~y s =
    let unit = 5 in
    let x = center - (String.length s * 4 - 1) * unit / 2 in
    String.iteri (fun k ch ->
      let bits = glyph ch in
      for row = 0 to 4 do
        for col = 0 to 2 do
          if bits land (1 lsl (14 - 3*row - col)) <> 0 then (
            let left = x + (k*4+col)*unit and top = y + (row-2)*unit - unit/2 in
            box pixels c left top (left+unit-1) (top+unit-1))
        done
      done) s

  let encode pixels =
    let rgb = Bytes.create (width * height * 3) in
    for y = 0 to height - 1 do
      for x = 0 to width - 1 do
        let src = scale * (y*w + x) and dest = (y*width+x)*3 in
        let avg shift =
          (channel pixels.(src) shift + channel pixels.(src+1) shift
           + channel pixels.(src+w) shift + channel pixels.(src+w+1) shift + 2) / 4
        in
        Bytes.set_uint8 rgb dest (avg 16);
        Bytes.set_uint8 rgb (dest+1) (avg 8);
        Bytes.set_uint8 rgb (dest+2) (avg 0)
      done
    done;
    Rgb_png.encode ~width ~height ~rgb:(Bytes.unsafe_to_string rgb)
end

let legend pixels palette =
  let n = Array.length palette in
  let step = min 164 ((Canvas.w - 80) / n) in
  let start = (Canvas.w - (n - 1)*step) / 2 in
  Array.iteri (fun i col ->
    let center = start + i*step in
    Canvas.box pixels col (center-36) 44 (center-12) 68;
    Canvas.number pixels ink ~center:(center+18) ~y:56 (string_of_int (i+1))) palette

let normalized ~magnitude value =
  if magnitude = 0. then 0. else value /. magnitude

let left = 238
let right = Canvas.w - 66
let plot_width = right - left

let axes pixels ~palette ~chart ~count =
  let top = 124 and bottom = Canvas.h - 104 in
  let span = plot_width in
  let data = List.map (fun (s : B.chart_series) -> s.values) chart.B.series in
  let kind = Option.value chart.chart_type ~default:B.Chart_line in
  let lo = List.fold_left (List.fold_left Float.min) 0. data in
  (* A requested maximum can extend the scale without excluding the zero
     baseline, including when every point is negative. *)
  let upper = Float.max 0. (Option.value chart.y_max ~default:0.) in
  let hi = List.fold_left (List.fold_left Float.max) upper data in
  let hi = if hi = lo then 1. else hi in
  (* Divide before subtracting, even when the series spans both extreme
     finite floats. The grid and zero baseline use the identical scale. *)
  let magnitude = Float.max hi (-. lo) in
  let normalized = normalized ~magnitude in
  let y value =
    let fraction = (normalized hi -. normalized value) /. (normalized hi -. normalized lo) in
    top + Float.to_int (Float.round (fraction *. float (bottom-top)))
  in
  let tick_steps = 4 in
  for i = 0 to tick_steps do
    let v = float i /. float tick_steps in
    let value = lo *. (1. -. v) +. hi *. v in
    let row = y value in
    Canvas.box pixels rule left row right (row+1);
    Canvas.number pixels ink ~center:116 ~y:row (Printf.sprintf "%.5g" value)
  done;
  let baseline = y 0. in
  Canvas.box pixels 0x93a9bc left baseline right (baseline+2);
  let x i = left + span * (2*i+1) / (2*count) in
  let number_width = 20 * (String.length (string_of_int count) + 1) in
  let stride = max 1 ((number_width*count + span-1) / span) in
  for i = 0 to count - 1 do
    if i mod stride = 0 then
      Canvas.number pixels ink ~center:(x i) ~y:(bottom+56) (string_of_int (i+1))
  done;
  let lines fill =
    List.iteri (fun series values ->
      let col = palette.(series) in
      let rec walk prev i = function
        | [] -> ()
        | value :: rest ->
          let x2 = x i and y2 = y value in
          Option.iter (fun (x1,y1) ->
            if fill then (
              for column = x1 to x2-1 do
                let row = y1 + (y2-y1)*(column-x1)/(x2-x1) in
                Canvas.box ~alpha:55 pixels col column row column baseline
              done)
            else Canvas.segment pixels col x1 y1 x2 y2) prev;
          walk (Some (x2,y2)) (i+1) rest
      in
      walk None 0 values;
      if not fill && (count = 1 || span/count >= 20) then
        List.iteri (fun i v ->
          Canvas.dot pixels paper (x i) (y v) 11;
          Canvas.dot pixels col (x i) (y v) 8) values)
      data
  in
  match kind with
  | B.Chart_bar ->
    let group = span * 4 / (count*5) and n = Array.length palette in
    List.iteri (fun series values ->
      let offset = group * series / n and stop = group * (series+1) / n in
      List.iteri (fun i value ->
        let a = x i - group/2 in
        if value <> 0. then
          Canvas.box pixels palette.(series) (a+offset) (y value)
            (a + max offset (stop-3)) baseline) values) data
  | Chart_area -> lines true; lines false
  | Chart_line -> lines false
  | Chart_pie -> ()

let pie pixels palette values =
  (* Work with ratios so values near max_float still have finite angles. *)
  let magnitude = List.fold_left Float.max 0. values in
  let weights = List.map (normalized ~magnitude) values in
  let total = List.fold_left ( +. ) 0. weights in
  let _, ends =
    List.fold_left (fun (sum, acc) point ->
      let next = sum +. point in next, (next /. total) :: acc) (0., []) weights
  in
  let ends = Array.of_list (List.rev ends) in
  let rec sector i angle =
    if i + 1 >= Array.length ends || angle < ends.(i) then i
    else sector (i+1) angle
  in
  let r = 394 and x0 = Canvas.w / 2 and y0 = 522 in
  for y = -r to r do
    for x = -r to r do
      if x*x + y*y <= r*r then (
        let turn = atan2 (float x) (float (-y)) /. (2. *. Float.pi) in
        let angle = if turn < 0. then turn +. 1. else turn in
        Canvas.set pixels ~alpha:255 (x0+x) (y0+y) palette.(sector 0 angle))
    done
  done;
  if Array.length ends > 1 then Array.iter (fun edge ->
    let a = edge *. 2. *. Float.pi in
    Canvas.segment pixels paper x0 y0 (x0 + int_of_float (float r *. sin a))
      (y0 - int_of_float (float r *. cos a))) ends

let key i text = Printf.sprintf "%d. %s" (i+1) text
let number value =
  let s = Yojson.Safe.to_string (`Float value) in
  if String.ends_with ~suffix:".0" s then String.sub s 0 (String.length s - 2) else s

let finish palette ~summary render =
  (* The key needs one colour swatch and a two-digit index per entry. *)
  if Array.length palette = 0 || Array.length palette > Array.length colours
  then Error "The chart key cannot distinguish every series"
  else
    let pixels = Canvas.create () in
    legend pixels palette;
    render pixels;
    Result.map (fun png -> { png; summary }) (Canvas.encode pixels)

let draw (chart : B.chart_block) =
  if chart.series = [] ||
     List.exists (fun (s : B.chart_series) ->
       s.values = [] || not (List.for_all Float.is_finite s.values)) chart.series ||
     not (Option.fold ~none:true ~some:Float.is_finite chart.y_max)
  then Error "Expected finite data in every series"
  else match chart.chart_type with
    | Some B.Chart_pie ->
      let slices = B.pie_slices chart in
      if List.exists (fun (_, value) -> not (Float.is_finite value)) slices then
        Error "A pie slice exceeds the finite range"
      else
        let palette = Array.init (List.length slices) (fun i -> colour i None) in
        let labels, values = List.split slices in
        let entries = List.map2 (fun label value -> label ^ " = " ^ number value) labels values in
        let summary = String.concat "\n" (chart.title :: List.mapi key entries) in
        finish palette ~summary (fun pixels -> pie pixels palette values)
    | Some (Chart_area | Chart_bar | Chart_line) | None ->
      let labels = B.chart_categories chart in
      let count = List.length labels in
      let groups = List.length chart.series in
      if count = 0 || List.exists (fun (s : B.chart_series) ->
          List.compare_length_with s.values count <> 0) chart.series then
        Error "Expected one point per category in every series"
      else if count > plot_width / Canvas.scale ||
              (chart.chart_type = Some B.Chart_bar && count > plot_width * 4 / (5*groups*Canvas.scale))
      then Error "The chart is too dense for this image"
      else
        let palette = List.mapi (fun i (s : B.chart_series) -> colour i s.color)
          chart.series |> Array.of_list in
        let axis title values = match title with None -> values | Some name -> name ^ " · " ^ values in
        let columns = List.mapi key labels |> String.concat "  " |> axis chart.x_label in
        let series = List.mapi (fun i (s : B.chart_series) ->
          key i s.label ^ "  " ^ (List.map number s.values |> String.concat " · ")) chart.series
        in
        let title = match chart.y_label with
          | Some label when String.trim label <> "" -> chart.title ^ " (" ^ label ^ ")"
          | Some _ | None -> chart.title
        in
        let summary = String.concat "\n" (title :: columns :: series) in
        finish palette ~summary (fun pixels -> axes pixels ~palette ~chart ~count)
