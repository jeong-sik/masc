(** A Keeper's portrait over GraphQL: the candle it is, how it is painted, and
    what it wears. *)

type t

val of_reading : keeper:string -> Keeper_portrait_equipment.reading -> t

val make :
  unit ->
  ('ctx, [ `Keeper_portrait ]) Gql_field_error.Schema.abstract_typ
  * (t -> ('ctx, [ `Keeper_portrait ]) Gql_field_error.Schema.abstract_value)
(** The [KeeperPortraitReading] union of one schema, and the way into it.

    The body and the style follow from the Keeper's name
    ({!Keeper_portrait_look.body_of_name}, {!Keeper_portrait_style.of_name}).
    They are worked out only for a query that selects them.

    The measures of the block, the lean of the flame and the drips are in the
    shape units of {!Keeper_portrait_look}: the [x] of a drip counts from the
    centre, its [length] down from the top edge, and its [width] is a radius.
    [flameSize] and [hornLength] are ratios to the reference candle, 1.0.
    The hue of the disc behind the candle is not answered, since the disc is
    not the candle. *)
