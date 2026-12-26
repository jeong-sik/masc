(** Create a group without editing an existing group or moving a Keeper. *)
type creation = {
  id : string;
  name : string;
  description : string;
  instructions : string;
  goals : string list;
}

type outcome = Created | Refused of string

val path : string
val encode : creation -> Yojson.Safe.t
val decode : expected_id:string -> Yojson.Safe.t -> (outcome, string) result
(** A validation refusal is a server answer. A missing confirmation, a
    different group, or GraphQL errors leave the write unconfirmed. *)
