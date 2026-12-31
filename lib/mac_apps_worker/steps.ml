open Mac_apps.Mac_port
open Argument_shape

type place = Element of int | At of point

type press = { button : button; count : int; held : modifier list }

type t =
  | Open of { app : string; file : string option }
  | Click of { on : place; press : press }
  | Drag of { from : place; to_ : place; held : modifier list }
  | Hover of place
  | Scroll of { over : place; right : int; down : int }
  | Fill of { element : int; text : string }
  | Type of string
  | Press of { key : Keys.t; called : string; times : int }
  | Menu of { path : string list; of_ : int option }
  | Wait of float
  | Wait_for_quiet of { most : float }
  | Wait_for_text of { text : string; most : float }
  | Wait_for_window of { title : string option; most : float }
  | Picture of View.area option

(* -- What a step may hold. -- *)

let element = told "The number of an element, as a list names it." count
let coordinate = told "In coordinates of the window: the pixels of its whole picture." number

let place =
  that (function
      | (Some element, None), None -> Ok (Element element)
      | (None, Some x), Some y -> Ok (At { x; y })
      | (Some _, _), _ | (None, _), _ -> Error "it needs element, or x and y")
    (let+ element = may "element" element and+ x = may "x" coordinate and+ y = may "y" coordinate in
     (element, x), y)

let held =
  let+ names = may "modifiers" (told "Held down in the meantime." (many (one_of Keys.modifiers))) in
  Option.value names ~default:[]

let most_clicks = 3

let press =
  let+ button = may "button" (one_of [ "left", Left; "right", Right; "middle", Middle ])
  and+ count = may "count" (told "2 is a double click." (whole ~least:1 ~most:most_clicks))
  and+ held = held in
  { button = Option.value button ~default:Left; count = Option.value count ~default:1; held }

(* As far as anyone scrolls at once. A wheel counts in 32 bits. *)
let farthest = 100_000
let distance says = told says (whole ~least:(-farthest) ~most:farthest)

let region =
  told "A part of the window, in its coordinates." (
    closed (
      let side = whole ~least:1 ~most:farthest in
      let+ x = need "x" count and+ y = need "y" count and+ width = need "width" side and+ height = need "height" side in
      { View.x; y; width; height }))

let most_times = 100

(* A run holds its app, and nobody else can use that in the meantime. *)
let longest_wait = 60.

let milliseconds =
  checked (fun wait ->
      if wait >= 0. && wait <= longest_wait *. 1000. then Ok (wait /. 1000.)
      else Error (Printf.sprintf "must be from 0 to %.0f" (longest_wait *. 1000.))) number

let at_most seconds =
  let says = Printf.sprintf "How long to wait at most. Without it, %.0f." (seconds *. 1000.) in
  let+ most = may "milliseconds" (told says milliseconds) in
  Option.value most ~default:seconds

let key = checked (fun called -> Result.map (fun key -> called, key) (Keys.read called)) text

(* Blanks and line breaks count here. *)
let something = checked (function "" -> Error "must not be empty" | text -> Ok text) any_text

let kinds = [
  "open", (
    let+ app = need "app" (told "Its name, its bundle id or its path." text)
    and+ file = may "file" (told "The whole path of a file for it to open." text) in
    Open { app; file });
  "click", (let+ on = place and+ press = press in Click { on; press });
  "drag", (
    let+ from = need "from" (closed place) and+ to_ = need "to" (closed place) and+ held = held in
    Drag { from; to_; held });
  "hover", (let+ on = place in Hover on);
  "scroll", (
    let+ over = place
    and+ right = may "right" (distance "To what is so many coordinates to the right. Negative goes left.")
    and+ down = may "down" (distance "To what is so many coordinates below. Negative goes up.") in
    Scroll { over; right = Option.value right ~default:0; down = Option.value down ~default:0 });
  "fill", (
    let+ element = need "element" element and+ text = need "text" (told "All that it is to hold." any_text) in
    Fill { element; text });
  "keyboard.type", (let+ text = need "text" something in Type text);
  "keyboard.press", (
    let+ called, key = need "key" (told ("One key, " ^ Keys.examples ^ ".") key)
    and+ times = may "times" (whole ~least:1 ~most:most_times) in
    Press { key; called; times = Option.value times ~default:1 });
  "menu", (
    let+ path = need "path" (told "The titles down to the item, such as [\"File\", \"Export…\"]." (many ~least:1 text))
    and+ of_ = may "element" (told "Its own menu, of a pop up button or of a right click, and not the menu bar." count) in
    Menu { path; of_ });
  "waitForQuiet", (let+ most = at_most 15. in Wait_for_quiet { most });
  "waitForTimeout", (let+ time = need "milliseconds" milliseconds in Wait time);
  "waitForText", (
    let+ text = need "text" (told "What a name or a value in the window is to contain." text)
    and+ most = at_most 30. in
    Wait_for_text { text; most });
  "waitForWindow", (
    let+ title = may "title" (told "What the title is to contain. Without it, any window that the run has opened." text)
    and+ most = at_most 15. in
    Wait_for_window { title; most });
  "screenshot", (let+ region = may "region" region in Picture region) ]

let one = by_kind kinds

let opens = function
  | Open _ -> true
  | Click _ | Drag _ | Hover _ | Scroll _ | Fill _ | Type _ | Press _ | Menu _ | Wait _ | Wait_for_quiet _
  | Wait_for_text _ | Wait_for_window _ | Picture _ -> false

let goes_elsewhere = function
  | Open _ | Wait_for_window _ -> true
  | Click _ | Drag _ | Hover _ | Scroll _ | Fill _ | Type _ | Press _ | Menu _ | Wait _ | Wait_for_quiet _
  | Wait_for_text _ | Picture _ -> false

let elements step =
  let places = match step with
    | Click { on = place; press = _ } | Hover place | Scroll { over = place; right = _; down = _ } -> [ place ]
    | Drag { from; to_; held = _ } -> [ from; to_ ]
    | Fill { element; text = _ } | Menu { of_ = Some element; path = _ } -> [ Element element ]
    | Menu { of_ = None; path = _ } | Open _ | Type _ | Press _ | Wait _ | Wait_for_quiet _ | Wait_for_text _
    | Wait_for_window _ | Picture _ -> [] in
  List.filter_map (function Element number -> Some number | At _ -> None) places

let kind = function
  | Open _ -> "open" | Click _ -> "click" | Drag _ -> "drag" | Hover _ -> "hover" | Scroll _ -> "scroll"
  | Fill _ -> "fill" | Type _ -> "keyboard.type" | Press _ -> "keyboard.press" | Menu _ -> "menu"
  | Wait _ -> "waitForTimeout" | Wait_for_quiet _ -> "waitForQuiet" | Wait_for_text _ -> "waitForText"
  | Wait_for_window _ -> "waitForWindow" | Picture _ -> "screenshot"
