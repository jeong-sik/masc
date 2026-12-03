(** A Keeper, with its actual outfit, placed in a painted 16:9 environment. *)

type t = Chapel | Eclipse

val of_string : string -> t option
val to_string : t -> string

type size
val min_width : int
val max_width : int
val size_of_width : int -> size option
val width_of_size : size -> int

type image = private {
  width : int;
  height : int;
  rgba : string;
}

val render :
  t -> style:Keeper_portrait_style.t -> name:string ->
  Keeper_portrait_look.equipment -> size -> image
(** The public Keeper name determines its body, painted setting, framing and
    light. Changing style or equipment only changes the figure and its shadow.
    Height is the nearest integer to 9/16 of the requested width. The entire
    landscape is opaque; [rgba] contains row-major, straight RGBA8 pixels. *)
