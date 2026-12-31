open Mac_apps.Mac_port

type limits = { edge : int; patches : int }

(* A model reads a picture in squares of this many pixels on each side. *)
let patch = 28
let across length = (length + patch - 1) / patch

let fits { edge; patches } wide high =
  across wide * patch <= edge && across high * patch <= edge && across wide * across high <= patches

let pixels length scale = max 1 (Float.to_int (Float.round (length *. scale)))

let scale_within limits ~wide ~high ~most =
  let fits scale = fits limits (pixels wide scale) (pixels high scale) in
  if fits most then most
  else
    let long = Float.max wide high in
    (* The longer side fits with [low] pixels, and with [past] it does not. *)
    let rec between low past =
      if past - low <= 1 then Float.of_int low /. long
      else
        let middle = (low + past) / 2 in
        if fits (Float.of_int middle /. long) then between middle past else between low middle in
    between 1 (pixels long most)

(* A model reads a picture badly when one side of it is shorter than this. *)
let readable = 200

let at_least sharpness ~wide ~high = Float.max sharpness (Float.of_int readable /. Float.min wide high)

type t = { frame : frame; scale : float }

let of_window limits ({ wide; high; _ } as frame) =
  { frame; scale = scale_within limits ~wide ~high ~most:(at_least 1. ~wide ~high) }

let size { frame; scale } = pixels frame.wide scale, pixels frame.high scale

let holds view { x; y } =
  let wide, high = size view in
  x >= 0. && y >= 0. && x < Float.of_int wide && y < Float.of_int high

let in_window { scale; _ } { x; y } = { x = x /. scale; y = y /. scale }
let on_screen { frame; _ } { x; y } = { x = frame.left +. x; y = frame.top +. y }

type area = { x : int; y : int; width : int; height : int }

let whole view =
  let width, height = size view in
  { x = 0; y = 0; width; height }

let area { frame; scale } (there : frame) =
  let along length = Float.to_int (Float.round (length *. scale)) in
  { x = along (there.left -. frame.left); y = along (there.top -. frame.top);
    width = pixels there.wide scale; height = pixels there.high scale }

let middle { x; y; width; height } : point =
  { x = Float.of_int x +. (Float.of_int width /. 2.); y = Float.of_int y +. (Float.of_int height /. 2.) }

let contains { x; y; width; height } (at : point) =
  let x = Float.of_int x and y = Float.of_int y in
  at.x >= x && at.y >= y && at.x < x +. Float.of_int width && at.y < y +. Float.of_int height

let cut view { x; y; width; height } =
  let wide, high = size view in
  let left = max 0 x and top = max 0 y in
  let width = min wide (x + width) - left and height = min high (y + height) - top in
  if width > 0 && height > 0 then Some { x = left; y = top; width; height } else None

let part { scale; _ } { x; y; width; height } =
  let along length = Float.of_int length /. scale in
  { left = along x; top = along y; wide = along width; high = along height }

let close_up limits ~sharpness { wide; high; _ } =
  let scale = scale_within limits ~wide ~high ~most:(at_least sharpness ~wide ~high) in
  pixels wide scale, pixels high scale
