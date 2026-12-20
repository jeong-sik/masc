(** Concrete clock for the extracted runtime standing decisions. *)

val lt : float -> float -> bool
(** The laws require a strict weak order, including for non-finite inputs. *)

val rate_rest_end :
  rest_sec:(retry_after:float option -> float) ->
  float Runtime_standing_laws.rate_limit -> float
(** Apply the walk's policy to the interval between the stored timestamps.
    The extracted [rate_rest] also bounds this by the provider's deadline. *)
