let loopback_dev_mutation_origins_env = Env_config_runtime.Transport.dev_mutation_origins_env

type raw = { loopback_dev_mutation_origins : string }

type resolve_error =
  | Malformed_origin of
      { name : string
      ; raw : string
      }

(* [t] holds what [raw] parsed to. Its field is named apart from [raw]'s on
   purpose: while both records described the same settings under the same
   names, every field access resolved against whichever type was defined
   last, and read as a type error at some unrelated line. [t] is abstract in
   the interface, so this name stays internal and the accessor below keeps
   the public vocabulary. *)
type t = { allowlisted_dev_origins : Server_request_authority.serialized_origin list }

let read_env () : raw =
  { loopback_dev_mutation_origins = Env_config_runtime.Transport.dev_mutation_origins () }
;;

let resolve raw =
  Http_origin.parse_csv raw.loopback_dev_mutation_origins
  |> Result.map (fun allowlisted_dev_origins -> { allowlisted_dev_origins })
  |> Result.map_error (fun (`Malformed raw) ->
    Malformed_origin { name = loopback_dev_mutation_origins_env; raw })
;;

let fail_closed = { allowlisted_dev_origins = [] }
let loopback_dev_mutation_origins config = config.allowlisted_dev_origins

let equal left right =
  List.equal
    Server_request_authority.serialized_origin_equal
    left.allowlisted_dev_origins
    right.allowlisted_dev_origins
;;

let resolve_error_to_string = function
  | Malformed_origin { name; raw } ->
    Printf.sprintf
      "malformed %s (%s in runtime.toml) entry %S (expected serialized HTTP(S) \
       origin)"
      name
      Env_config_runtime.Transport.dev_mutation_origins_toml_key
      raw
;;
