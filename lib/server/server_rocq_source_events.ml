module Native = Native_file_change
module Plan = Server_rocq_source_plan

type error = Native of Native.error | Filesystem of Unix.error

module Worker = Server_verification_watch.Make (struct
  type t = error
  let native error = Native error
  let describe = function
    | Native error -> Native.error_to_string error
    | Filesystem error -> "Rocq source inventory: " ^ Unix.error_message error
end)
include Worker

let start ~sw ~mono_clock ~report =
  let all = [ `Verification_specs ] in
  let filesystem error = Filesystem error in
  let scan () = Result.map_error filesystem (Plan.scan ()) in
  let inspect plan changed =
    let files, directories = List.partition (fun (target : Native.target) ->
      target.kind = Native.File) changed in
    let topics = if List.is_empty files then [] else all in
    match directories with
    | [] -> Ok (topics, false)
    | _ :: _ ->
      Systhread_host.run ~label:__FUNCTION__ (fun () -> Plan.drift plan directories)
      |> Result.map_error filesystem
      |> Result.map (fun drift -> topics, drift)
  in
  Worker.start ~sw ~mono_clock ~report ~all ~scan ~equal:Plan.equal
    ~targets:Plan.targets ~inspect
;;
