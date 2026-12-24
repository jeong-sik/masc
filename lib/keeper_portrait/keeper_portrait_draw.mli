(** Pixels for a keeper portrait.

    A 2D renderer: every sample of a supersampled grid evaluates the candle's
    signed distance fields and asks which part of the candle it is on (wax,
    flame, horn, eye, an item, ...). Light from the upper left follows a
    bevel normal derived from the silhouette. Classic uses a cel-shaded
    finish; Gothic and Gore use continuous shading over illustrated wax
    and a painted backdrop. The flame and eye glints emit light.
    Ink follows the silhouette and the boundaries between parts. The
    candle stands on a round backdrop and can extend outside it: the tallest flame's tip, the dish's rim and a scarf's tail on a
    short candle can reach past the backdrop's edge. Nothing reaches the
    image border. The square frame fits the backdrop and the whole outfit
    with a pixel of clearance. Everything else outside the backdrop is
    transparent. *)

type rgb = { red : int; green : int; blue : int }

type size
(** A portrait's edge length in pixels. *)

val min_size : int
(** Smaller than this and the eyes are less than a pixel. *)

val max_size : int
(** The supersampled grid is held whole in memory, a distance and a part per
    sample (about 16 MB at this size); this bounds it. *)

val size_of_int : int -> size option
(** [None] outside [min_size, max_size]. *)

val int_of_size : size -> int

type image = private {
  edge : int;  (** width and height in pixels *)
  rgba : string;  (** [edge * edge * 4] bytes, rows top to bottom, straight alpha *)
}

val render : ?style:Keeper_portrait_style.t -> Keeper_portrait_look.body -> Keeper_portrait_look.equipment -> size -> image
(** The portrait. Deterministic: the same arguments always give the same
    bytes. The default illustration style is Classic. *)

val render_character :
  style:Keeper_portrait_style.t -> Keeper_portrait_look.body ->
  Keeper_portrait_look.equipment -> size -> image * int
(** The transparent, fully equipped figure and the row of its contact with
    the ground. A saucer rests on its rim; a bare candle rests on its wax. *)

val pixel : image -> x:int -> y:int -> rgb * int
(** Colour and alpha of one pixel. [x] and [y] are clamped to the image. *)

(** The colours a body's parts are painted in. *)
type palette = {
  wax_rgb : rgb;
  drip_rgb : rgb;
  flame_rgb : rgb;  (** the flame's body *)
  flame_core_rgb : rgb;  (** its hot centre *)
  horn_rgb : rgb;
  eye_rgb : rgb;
  glint_rgb : rgb;  (** the sparkle in an eye *)
  blush_rgb : rgb;
  mouth_rgb : rgb;
  ink_rgb : rgb;  (** outlines *)
  backdrop_rgb : rgb;
}

val palette : Keeper_portrait_look.body -> palette

(** Geometry and colours the tests check the pixels against. *)
module For_testing : sig
  val render_unculled :
    Keeper_portrait_look.body -> Keeper_portrait_look.equipment -> size -> image
  (** {!render} evaluating every part at every sample, with no region
      skipped. It must give the same bytes. *)

  val render_in_frame_of :
    Keeper_portrait_look.body -> Keeper_portrait_look.equipment ->
    frame_of:Keeper_portrait_look.equipment -> size -> image
  (** Draw one outfit through another outfit's frame. Comparing their pixels
      then measures occlusion without mixing in a change of projection. *)

  val pixel_of_point : size -> float * float -> int * int
  (** The pixel a point in shape units (y grows downward) lands on in the
      default frame. *)

  val wax_bounds : Keeper_portrait_look.body -> float * float * float * float
  (** Left, top, right and bottom edges of the wax block, shape units. *)

  val eye_centres : Keeper_portrait_look.body -> (float * float) list
  val freckle_centres : Keeper_portrait_look.body -> (float * float) list

  val flame_probe : Keeper_portrait_look.body -> float * float
  (** A point inside the (first) flame, on its lower right where a lit solid
      would fall into the shade band. *)

  val line_reach_pixels : size -> float
  (** How far past a boundary between two parts the ink line reaches, in
      output pixels. *)

  val ink : Keeper_portrait_look.body -> rgb
  val wax_rgb : Keeper_portrait_look.body -> rgb
  val flame_rgb : Keeper_portrait_look.body -> rgb
  val eye_rgb : Keeper_portrait_look.body -> rgb
  val mouth_rgb : Keeper_portrait_look.body -> rgb
  val tooth_rgb : Keeper_portrait_look.body -> rgb
  val beard_rgb : Keeper_portrait_look.body -> rgb
  val backdrop_rgb : Keeper_portrait_look.body -> rgb
end
