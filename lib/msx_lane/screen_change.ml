type config = {
  sample_interval_frames : int;
  stable_samples : int;
  cell_threshold : int;
}

(* A coarse text picture of the frame, so a keeper with no vision runtime can
   still recognise the screen (a title, a menu, a map) in any mode. Each cell is
   the average luminance of the pixels under it, mapped to a ramp. Not a
   replacement for [screen_text] -- that reads a text-mode name table and is
   exact when the pattern set is a font; [screen_view] works in every mode,
   including the bitmap modes where the name table is not characters. *)
let screen_view_cols = 64
let screen_view_rows = 24
let screen_view_ramp = " .:-=+*#%@"

let ascii_view rgb ~w ~h =
  begin
    let ramp = screen_view_ramp in
    let levels = String.length ramp in
    let cols = screen_view_cols and rows = screen_view_rows in
    let buf = Buffer.create (rows * (cols + 1)) in
    for ry = 0 to rows - 1 do
      let y0 = ry * h / rows and y1 = (ry + 1) * h / rows in
      for cx = 0 to cols - 1 do
        let x0 = cx * w / cols and x1 = (cx + 1) * w / cols in
        let sum = ref 0 and n = ref 0 in
        for y = y0 to max y0 (y1 - 1) do
          for x = x0 to max x0 (x1 - 1) do
            let i = ((y * w) + x) * 3 in
            let r = Char.code rgb.[i]
            and g = Char.code rgb.[i + 1]
            and b = Char.code rgb.[i + 2] in
            sum := !sum + (((r * 30) + (g * 59) + (b * 11)) / 100);
            incr n
          done
        done;
        let lum = if !n = 0 then 0 else !sum / !n in
        Buffer.add_char buf ramp.[lum * (levels - 1) / 255]
      done;
      Buffer.add_char buf '\n'
    done;
    Buffer.contents buf
  end
;;

let max_cells = screen_view_cols * screen_view_rows

type sample = { width : int; height : int; rgb : string; view : string }

let sample ~width ~height ~rgb =
  let bytes = String.length rgb in
  if width <= 0 || height <= 0 || bytes mod 3 <> 0
     || bytes / 3 mod width <> 0 || bytes / 3 / width <> height
  then Error "Incomplete MSX RGB frame"
  else Ok { width; height; rgb; view = ascii_view rgb ~w:width ~h:height }
;;

let view s = s.view

let same_size a b = a.width = b.width && a.height = b.height

let differing_cells a b =
  if not (same_size a b) then None
  else if String.equal a.view b.view then Some 0
  else begin
    let n = ref 0 in
    String.iteri (fun i c -> if c <> b.view.[i] then incr n) a.view;
    Some !n
  end
;;

type report = {
  policy : config;
  frames_run : int;
  samples : int;
  changed : bool;
  saw_change : bool;
  differing_cells : int option;
  stable_run : int;
  stable : bool;
}

type fold = { start : sample; last : sample; report : report }

let initial policy start =
  { start; last = start
  ; report =
      { policy; frames_run = 0; samples = 0; changed = false; saw_change = false
      ; differing_cells = Some 0; stable_run = 0; stable = false }
  }
;;

let feed { start; last; report = r } ~frames next =
  let policy = r.policy in
  let changed = not (same_size start next && String.equal start.rgb next.rgb) in
  let stable_run =
    match differing_cells last next with
    | Some n when n <= policy.cell_threshold ->
        if frames = policy.sample_interval_frames then r.stable_run + 1
        else r.stable_run
    | Some _ | None -> 0
  in
  { start; last = next
  ; report =
      { policy; frames_run = r.frames_run + frames; samples = r.samples + 1
      ; changed; saw_change = r.saw_change || changed
      ; differing_cells = differing_cells start next
      ; stable_run; stable = stable_run >= policy.stable_samples }
  }
;;

let report state = state.report
