(* The [typesafeai] table of the loaded runtime.toml, for readers outside
   {!Runtime}: {!Runtime.set_loaded} publishes it, and before any load it is
   the table of the runtime.toml this build carries. One [Atomic.t] so a
   reader never sees a torn refresh. It is its own module, not a field readers
   take from [Runtime], because the readers ([Typesafeai_config], and through
   it the keeper gates) sit below [Runtime] in the dependency order. *)

let published : Runtime_schema.typesafeai option Atomic.t = Atomic.make None

(* The build's table is read on each call until a load publishes one: the
   parsed file is kept by {!Shipped_runtime_toml}, and the table is a few
   keys. *)
let current () =
  match Atomic.get published with
  | Some policy -> policy
  | None ->
    (match Runtime_toml.shipped_typesafeai () with
     | Ok policy -> policy
     | Error errors ->
       raise
         (Env_config_core.Config_error
            (String.concat
               "; "
               (List.map
                  (fun (refusal : Runtime_toml.parse_error) ->
                     refusal.path ^ ": " ^ refusal.message)
                  errors))))
;;

let publish (policy : Runtime_schema.typesafeai) = Atomic.set published (Some policy)
