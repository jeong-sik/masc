open Mac_apps.Mac_port

type picture = { png : string; window : window; region : View.area; width : int; height : int; step : int option }
type t =
  | Lines of string list
  | Picture of picture
  | Left_out of picture
  | Same of picture
  | Untaken of { window : window; screen : screen; why : string }

let size { View.width; height; x = _; y = _ } = Printf.sprintf "%dx%d" width height

(* Whoever reads a place off a picture of a part has to know what a pixel of it is. *)
let caption { region; width; height; png = _; window = _; step = _ } =
  if width = region.width && height = region.height then
    Printf.sprintf "%s from %d,%d" (size region) region.x region.y
  else
    Printf.sprintf "%s from %d,%d, drawn as %dx%d. Coordinates stay those of the whole window" (size region) region.x
      region.y width height
