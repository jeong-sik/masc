type level =
  | Debug
  | Info
  | Warn
  | Error

let level_to_string = function
  | Debug -> "DEBUG"
  | Info -> "INFO"
  | Warn -> "WARN"
  | Error -> "ERROR"
;;

let debug_env_var = "AGENT_CORE_LLM_PROVIDER_DEBUG"
let cascade_diag_env_var = "AGENT_CORE_CASCADE_DIAG"

let debug_enabled () =
  Env_parse.bool_env debug_env_var || Env_parse.bool_env cascade_diag_env_var
;;

let default_sink (lvl : level) ~ctx msg =
  match lvl with
  | Debug when not (debug_enabled ()) -> ()
  | Info | Warn | Error | Debug -> Printf.eprintf
      "[llm_provider] [%s] [%s] %s\n%!"
      (level_to_string lvl)
      ctx
      (Secret_redactor.redact_string msg)
;;

let _sink : (level -> ctx:string -> string -> unit) Atomic.t = Atomic.make default_sink
let set_sink s = Atomic.set _sink s

let with_sink sink f =
  let previous = Atomic.get _sink in
  Atomic.set _sink sink;
  Fun.protect ~finally:(fun () -> Atomic.set _sink previous) f
;;

let delivery_failures = Atomic.make 0
let delivery_failure_count () = Atomic.get delivery_failures

let emit lvl ctx fmt =
  Printf.ksprintf
    (fun msg ->
       try (Atomic.get _sink) lvl ~ctx msg with
       | exn ->
         Reserved_exn.reraise_if_reserved exn;
         (* A failed sink cannot report its own failure. Keep only the
            count and leave stream delivery and retry decisions intact. *)
         Atomic.incr delivery_failures)
    fmt
;;
let debug ctx fmt = emit Debug ctx fmt
let info ctx fmt = emit Info ctx fmt
let warn ctx fmt = emit Warn ctx fmt
let error ctx fmt = emit Error ctx fmt
