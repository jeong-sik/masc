(** Paint the figure for an authorized, committed Candle gift. [item] is
    the exact item received, or [None] for the giver looking through the
    window. Only the name and the receipt determine the drawing. *)
val render :
  keeper:string -> item:Keeper_portrait_item.t option -> (string, string) result
