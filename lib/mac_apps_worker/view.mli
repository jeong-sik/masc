(** How a window is told to a model: in coordinates that are the pixels of a
    picture of the whole window. *)

open Mac_apps.Mac_port

type limits = { edge : int; patches : int }
(** The largest picture that a model takes as it is: no side longer than
    [edge] pixels, and no more than [patches] squares of 28 pixels
    ({:https://platform.claude.com/docs/en/build-with-claude/vision-coordinates}).
    Past it the model sees a smaller picture than the one it was sent, and the
    places it names are off. *)

type t = { frame : frame; scale : float }
(** A window on the screen, and how many coordinates a point of it has. *)

val of_window : limits -> frame -> t
(** One coordinate for each point. There are fewer when the window is larger
    than the largest picture, and more when it is too small to read. *)

val size : t -> int * int
(** Of the window, in coordinates. *)

val holds : t -> point -> bool
(** These coordinates are in the window. *)

val in_window : t -> point -> point
(** The place in the window, in points, that these coordinates name. *)

val on_screen : t -> point -> point
(** Where a place in the window is on the screen. Both in points. *)

type area = { x : int; y : int; width : int; height : int }
(** In coordinates. *)

val whole : t -> area
val area : t -> frame -> area
(** What is at this place on the screen, in coordinates. *)

val middle : area -> point
val contains : area -> point -> bool

val cut : t -> area -> area option
(** What of an area is in the window. *)

val part : t -> area -> frame
(** The same area in points of the window. *)

val close_up : limits -> sharpness:float -> frame -> int * int
(** The width and the height, in pixels, of a picture of this part alone: as
    sharp as the screen draws it, and larger when it is too small to read. *)
