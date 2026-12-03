(** Surface pigments and backgrounds in the portrait's drawing coordinates. *)

type rgb = { red : int; green : int; blue : int }

val mix : rgb -> rgb -> float -> rgb

val plate_sample : (int * int * string) array -> width:float -> float -> float -> rgb
(** Sample the embedded mip level fitted to the target pixel width.
    Both coordinates range from -1 to 1, with (-1, -1) at top left. *)

val backdrop :
  Keeper_portrait_style.t -> hue:float -> sky:rgb -> rim:rgb -> light:rgb ->
  radius:float -> pixel:float -> float -> float -> rgb option
(** Samples a medallion centred at the origin. [pixel] is the width of one
    output pixel in scene coordinates; subpixel engraving fades at icon size. *)

val wax :
  Keeper_portrait_style.t -> pixel:float -> base:rgb -> u:float -> v:float -> rgb
(** [u] goes from -1 to 1 across the candle; [v] goes from 0 to 1 down it.
    [pixel] is the width of one output pixel in these horizontal coordinates. *)

val pigment : Keeper_portrait_style.t -> rgb -> rgb
(** The reflected light on clothing and coloured ornaments. *)
