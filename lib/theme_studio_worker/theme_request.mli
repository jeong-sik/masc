(** The only question this worker can ask the host. Its system text and
    variation stay fixed for the lifetime of a pending request. *)
type package = {
  revision : string;
  max_reply_bytes : int;
  bases : Theme_palette.bases;
  system : string;
}

val load : unit -> (package, string) result
val brief : string Argument_shape.t
val request_id : string -> string
val digest : string -> string
val output_name : string
val exact : id:string -> system:string -> brief:string -> variation:int -> Yojson.Safe.t

type rejection =
  | Invalid_palette
  | Duplicate_id
  | Duplicate_palette
  | Host_refused
  | Invalid_result

val reason : rejection -> string
val of_reason : string -> (rejection, string) result
val answer : Theme_palette.bases -> Yojson.Safe.t -> (Theme_palette.t, rejection) result
(** A malformed or refused result ends this request without publishing.
    No provider diagnostic, slot or other model output leaves this boundary. *)
