(** Runtime parameter wire codecs. *)

val runtime_params_path : string

val runtime_param_set_path : string

val runtime_param_clear_path : string

type runtime_param_item = {
  key : string;
  current : Yojson.Safe.t;
  default : Yojson.Safe.t;
  has_override : bool;
  description : string option;
  value_type : string option;
  choices : string list;
}

type runtime_params_snapshot = {
  parameters : runtime_param_item list;
}

val encode_runtime_param_set :
  param_key:string -> value:Yojson.Safe.t -> Yojson.Safe.t

val encode_runtime_param_clear : param_key:string -> Yojson.Safe.t

val decode_runtime_params :
  Yojson.Safe.t -> (runtime_params_snapshot, string) result
