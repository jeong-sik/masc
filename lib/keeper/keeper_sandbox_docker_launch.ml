type t =
  { image : string
  ; resource_args : string list
  }

let resolve ~image =
  let module Limits = Env_config_sandbox.Hardening in
  let nofile = Limits.nofile_limit () in
  { image
  ; resource_args =
      [ "--ulimit"; Printf.sprintf "nofile=%d:%d" nofile nofile
      ; "--tmpfs"; Limits.tmpfs_mount ()
      ; "--pids-limit"; string_of_int (Limits.pids_limit ())
      ; "--memory"; Limits.memory ()
      ]
  }
;;

(* NUL separates arguments because it cannot occur inside one. *)
let configuration_key { image; resource_args } =
  Agent_core_sha256.hex (String.concat "\000" (image :: resource_args))
;;

let managed_label t = "masc.mcp.launch=" ^ configuration_key t
