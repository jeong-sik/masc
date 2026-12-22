(** An ephemeral capability for a Gateway interaction. Keep this value in
    the socket-owned fiber only. It has no printer, serializer or token
    accessor. Only a token-free submission may cross into Keeper code. *)
type t
val receive :
  ?parent_of_channel:(string -> string option) ->
  application_id:string -> bot_user_id:string -> Yojson.Safe.t -> t option

val parent_channel_id : t -> string option
(** The Gateway thread parent at the sequence of the interaction, even if
    the ordered callback has not yet updated the shared registry. *)
val initial_body : t -> Yojson.Safe.t

type acknowledged =
  | Complete
  | Deferred of Discord_question.submission
  | Unconfirmed

val acknowledge : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t -> acknowledged
val notify : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t -> text:string -> bool

module For_testing : sig
  val acknowledge :
    send:(Yojson.Safe.t -> (int * string, string) result) -> t -> acknowledged
  (** Exercise the initial response with a local transport. Only the callback
      body crosses the test boundary, never its URL or interaction token. *)
end
