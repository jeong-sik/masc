(** An ephemeral capability for a Gateway interaction. Keep this value in
    the socket-owned fiber only. It has no printer, serializer or token
    accessor. Only a token-free submission may cross into Keeper code. *)
type t
val receive : application_id:string -> bot_user_id:string -> Yojson.Safe.t -> t option
val initial_body : t -> Yojson.Safe.t

type acknowledged =
  | Complete
  | Deferred of Discord_question.submission
  | Unconfirmed

val acknowledge : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t -> acknowledged
val notify : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t -> text:string -> bool
