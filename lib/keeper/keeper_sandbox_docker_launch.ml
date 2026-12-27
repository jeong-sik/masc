type t =
  { image : string
  ; resource_args : string list
  }

let resolve ~image ~limits =
  let effective = Keeper_docker_limits.resolve limits in
  let nofile = effective.max_open_files in
  { image
  ; resource_args =
      [ "--ulimit"; Printf.sprintf "nofile=%d:%d" nofile nofile
      ; "--tmpfs"; Printf.sprintf "/tmp:rw,nosuid,nodev,noexec,size=%s" effective.tmpfs_size_arg
      ; "--pids-limit"; string_of_int effective.max_pids
      ; "--memory"; effective.memory_arg
      ]
  }
;;

(* NUL separates arguments because it cannot occur inside one. *)
let configuration_key { image; resource_args } =
  Agent_core_sha256.hex (String.concat "\000" (image :: resource_args))
;;

let managed_label t = "masc.mcp.launch=" ^ configuration_key t
