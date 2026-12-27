open Masc_tui_core
open Masc_tui_term
open Chart_spec

type tier = Braille | Blocks | Ascii

let tier_of (caps : Presenter.capabilities) =
  if not caps.unicode_blocks then Ascii else if caps.braille_safe then Braille else Blocks

(* ---------- What a level looks like ---------- *)

(* A cell of the plot holds 0 to 4 dots of a column, from the zero line on. *)
let dots_per_cell = 4

let braille_left_up = [| 0x00; 0x40; 0x44; 0x46; 0x47 |]
let braille_right_up = [| 0x00; 0x80; 0xA0; 0xB0; 0xB8 |]
let braille_left_down = [| 0x00; 0x01; 0x03; 0x07; 0x47 |]
let braille_right_down = [| 0x00; 0x08; 0x18; 0x38; 0xB8 |]
let block_up = [| " "; "▂"; "▄"; "▆"; "█" |]
let block_down = [| " "; "▔"; "▀"; "▀"; "█" |]
let ascii_area = [| ' '; '.'; ':'; '='; '#' |]

(* A row on its own has eight levels in a cell. *)
let levels_per_cell = 8

let spark_blocks = [| 0x20; 0x2581; 0x2582; 0x2583; 0x2584; 0x2585; 0x2586; 0x2587; 0x2588 |]
let spark_ascii = [| ' '; '.'; ':'; '-'; '='; '+'; '*'; '#'; '@' |]

(* The empty cell of a bar shows its track. *)
let bar_blocks = [| 0x2591; 0x258F; 0x258E; 0x258D; 0x258C; 0x258B; 0x258A; 0x2589; 0x2588 |]
let bar_ascii = [| '-'; '='; '='; '='; '='; '#'; '#'; '#'; '#' |]

let put_level ?clip grid ~x ~y ~style ~unicode ~blocks ~ascii level =
  if unicode then Cell_grid.put_uchar_w1 ?clip grid ~x ~y ~style blocks.(level)
  else Cell_grid.put_ascii ?clip grid ~x ~y ~style ascii.(level)

let coloured ~bg rgb = Style.make ~fg:(Color.of_rgb rgb) ~bg ()
let shaded ~(theme : Theme.t) ~bg gradient share =
  coloured ~bg (Theme.gradient_sample theme gradient share)

let still_loading ?clip grid ~x ~y ~(theme : Theme.t) ~bg =
  Cell_grid.put_glyph ?clip grid ~x ~y
    ~style:(coloured ~bg theme.text_muted)
    Glyph.Transport_reconnecting

(* ---------- Plots ---------- *)

type growth = Up | Down

let area grid ~(rect : Rect.t) ~(theme : Theme.t) ~bg ~tier ~growth ~ceiling
    (series : Series.t) =
  let samples_per_cell = match tier with Braille -> 2 | Blocks | Ascii -> 1 in
  let put ~x ~y ~style left right =
    match (tier, growth) with
    | Braille, Up ->
        Cell_grid.put_braille ~clip:rect grid ~x ~y ~style
          (braille_left_up.(left) lor braille_right_up.(right))
    | Braille, Down ->
        Cell_grid.put_braille ~clip:rect grid ~x ~y ~style
          (braille_left_down.(left) lor braille_right_down.(right))
    | Blocks, (Up | Down) ->
        let blocks = match growth with Up -> block_up | Down -> block_down in
        Cell_grid.set_cell ~clip:rect grid ~x ~y
          { glyph = Cell_grid.Utf8 blocks.(left); width = 1; style }
    | Ascii, (Up | Down) ->
        Cell_grid.put_ascii ~clip:rect grid ~x ~y ~style ascii_area.(left)
  in
  if Series.all_unread series.samples then
    still_loading ~clip:rect grid ~x:rect.x ~y:rect.y ~theme ~bg
  else
    let levels =
      Series.resample ~len:(rect.w * samples_per_cell) series.samples
      |> Array.map (Series.dot_level ~dots:(rect.h * dots_per_cell) ~ceiling)
    in
    let zero_style = coloured ~bg theme.text_muted in
    for row = 0 to rect.h - 1 do
      let from_zero = match growth with Up -> rect.h - 1 - row | Down -> row in
      let share = Float.of_int from_zero /. Float.of_int (Int.max 1 (rect.h - 1)) in
      let row_style = shaded ~theme ~bg series.gradient share in
      let dots_here level =
        Int.max 0 (Int.min dots_per_cell (level - (from_zero * dots_per_cell)))
      in
      for col = 0 to rect.w - 1 do
        let first = col * samples_per_cell in
        let left = levels.(first) and right = levels.(first + samples_per_cell - 1) in
        let left_dots = dots_here left and right_dots = dots_here right in
        if left_dots > 0 || right_dots > 0 then
          let only_zeros = from_zero = 0 && Int.max left right = 1 in
          put ~x:(rect.x + col) ~y:(rect.y + row)
            ~style:(if only_zeros then zero_style else row_style)
            left_dots right_dots
      done
    done

let sparkline ?clip grid ~x ~y ~width ~(theme : Theme.t) ~bg ~unicode ~gradient samples =
  if width <= 0 then 0
  else if Series.all_unread samples then begin
    still_loading ?clip grid ~x ~y ~theme ~bg;
    1
  end
  else begin
    let samples = Series.resample ~len:width samples in
    let ceiling = Scale.ceiling Scale.Highest ~highest:(Series.highest samples) in
    let put column sample =
      let level = Series.dot_level ~dots:levels_per_cell ~ceiling sample in
      let style =
        if level <= 1 then coloured ~bg theme.text_muted
        else
          let share = Float.of_int (level - 2) /. Float.of_int (levels_per_cell - 2) in
          shaded ~theme ~bg gradient share
      in
      if level > 0 then
        put_level ?clip grid ~x:(x + column) ~y ~style ~unicode ~blocks:spark_blocks
          ~ascii:spark_ascii level
    in
    Array.iteri put samples;
    width
  end

let ratio_bar ?clip grid ~x ~y ~width ~(theme : Theme.t) ~bg ~unicode ~gradient ~ratio =
  if width <= 0 then 0
  else begin
    let ratio =
      if Float.is_finite ratio then Float.max 0.0 (Float.min 1.0 ratio) else 0.0
    in
    let filled =
      if ratio > 0.0 then
        Int.max 1
          (Float.to_int (Float.round (ratio *. Float.of_int (width * levels_per_cell))))
      else 0
    in
    let share column =
      if width = 1 then ratio else Float.of_int column /. Float.of_int (width - 1)
    in
    for column = 0 to width - 1 do
      let level =
        Int.max 0 (Int.min levels_per_cell (filled - (column * levels_per_cell)))
      in
      let style =
        if level = 0 then coloured ~bg theme.border_inactive
        else shaded ~theme ~bg gradient (share column)
      in
      put_level ?clip grid ~x:(x + column) ~y ~style ~unicode ~blocks:bar_blocks
        ~ascii:bar_ascii level
    done;
    width
  end

let shares ~width weights =
  let weights = List.map (fun w -> if Float.is_finite w && w > 0.0 then w else 0.0) weights in
  let total = List.fold_left ( +. ) 0.0 weights in
  if width <= 0 || total <= 0.0 then List.map (fun _ -> 0) weights
  else begin
    let weights = Array.of_list weights in
    let exact = Array.map (fun w -> w *. Float.of_int width /. total) weights in
    let cells = Array.map (fun e -> Float.to_int (Float.floor e)) exact in
    let positive =
      Array.fold_left (fun n w -> if w > 0.0 then n + 1 else n) 0 weights
    in
    if positive <= width then
      Array.iteri (fun i w -> if w > 0.0 then cells.(i) <- Int.max 1 cells.(i)) weights;
    let given () = Array.fold_left ( + ) 0 cells in
    (* The cells given to small weights come off the widest. *)
    while given () > width do
      let widest = ref 0 in
      Array.iteri (fun i n -> if n > cells.(!widest) then widest := i) cells;
      cells.(!widest) <- cells.(!widest) - 1
    done;
    (* The cells left over go to the largest remainders. *)
    let remainder i = exact.(i) -. Float.floor exact.(i) in
    List.init (Array.length weights) Fun.id
    |> List.filter (fun i -> weights.(i) > 0.0)
    |> List.stable_sort (fun a b -> Float.compare (remainder b) (remainder a))
    |> List.take (width - given ())
    |> List.iter (fun i -> cells.(i) <- cells.(i) + 1);
    Array.to_list cells
  end

(* ---------- Text ---------- *)

type run = string * Style.t

let runs grid ~clip ~x ~y runs =
  let put at (text, style) =
    let room = Rect.right clip - at in
    if room <= 0 then at
    else
      at
      + Cell_grid.put_text ~clip grid ~x:at ~y ~style
          (Grapheme.truncate_to_width ~max_width:room text)
  in
  List.fold_left put x runs - x

let least_left_w = 4

let header grid ~(rect : Rect.t) ~left ~right =
  let row ~x ~w = Rect.make ~x ~y:rect.y ~w ~h:1 in
  let right_w =
    List.fold_left (fun w (text, _) -> w + Grapheme.display_width text) 0 right
  in
  let left_w =
    if right_w > 0 && rect.w > right_w + least_left_w then rect.w - right_w - 2
    else rect.w
  in
  let drawn = runs grid ~clip:(row ~x:rect.x ~w:left_w) ~x:rect.x ~y:rect.y left in
  let taken = if drawn > 0 then drawn + 1 else 0 in
  let w = Int.min right_w (rect.w - taken) in
  if w > 0 then
    let x = Rect.right rect - w in
    ignore (runs grid ~clip:(row ~x ~w) ~x ~y:rect.y right)

let axis_label grid ~(rect : Rect.t) ~y ~w ~theme ~bg text =
  let text = Grapheme.truncate_to_width ~max_width:(w - 1) text in
  let x = rect.x + w - 1 - Grapheme.display_width text in
  ignore
    (Cell_grid.put_text ~clip:rect grid ~x ~y
       ~style:(Typography.whisper ~bg ~italic:false theme)
       text)

let ticks grid ~clip ~x ~y ~cols ~theme ~bg (first, middle, last) =
  let put x text =
    ignore (Cell_grid.put_text ~clip grid ~x ~y ~style:(Typography.whisper ~bg theme) text)
  in
  let first_w = Grapheme.display_width first in
  let middle_w = Grapheme.display_width middle in
  let last_w = Grapheme.display_width last in
  put x first;
  if cols >= first_w + middle_w + last_w + 4 then put (x + ((cols - middle_w) / 2)) middle;
  if cols >= first_w + last_w + 2 then put (x + cols - last_w) last

let no_data grid ~(rect : Rect.t) ~theme ~bg ~lang ~loading =
  let text =
    if loading then
      Glyph.to_utf8 Glyph.Transport_reconnecting
      ^ Say.resolve lang (Say.make ~ko:" 관측 데이터 수집 중…" ~en:" Loading observations…")
    else
      Say.resolve lang
        (Say.make ~ko:"관측 데이터 없음 · [r] 새로고침" ~en:"No observed data · [r] refresh")
  in
  let text = Grapheme.truncate_to_width ~max_width:rect.w text in
  let x = rect.x + ((rect.w - Grapheme.display_width text) / 2) in
  ignore
    (Cell_grid.put_text ~clip:rect grid ~x
       ~y:(rect.y + (rect.h / 2))
       ~style:(Typography.whisper ~bg theme)
       text)
