(** Effect shell for {!Env_config_snapshot_core}.

    Each collector owns exactly one environment or applied-runtime read. The
    resulting observation is handed to the pure projection core. *)

type t =
  { spec : Env_config_snapshot_core.spec
  ; collect : unit -> Env_config_snapshot_core.observation
  }

type observed =
  { spec : Env_config_snapshot_core.spec
  ; observation : Env_config_snapshot_core.observation
  }

let entry
      ?(getenv = Sys.getenv_opt)
      ?(sensitive = false)
      ~default
      env_name
      description
  =
  { spec = Env_config_snapshot_core.make_spec ~sensitive ~default env_name description
  ; collect =
      (fun () ->
        (* A name the runtime file alone feeds is answered from the file: the
           shell that started the server does not change what the server runs,
           so it must not be shown as if it did. *)
        if Config_boot_overrides.is_file_owned env_name
        then Env_config_snapshot_core.Runtime_file (Config_boot_overrides.get_opt env_name)
        else
          match getenv env_name with
          (* A value the process wrote itself (the listener's bound address)
             is not the shell's, so it is not shown as one. *)
          | Some value when Config_boot_overrides.written_by_this_process env_name value ->
            Env_config_snapshot_core.Applied_value
              { value; source = Env_config_snapshot_core.Default }
          | raw_env -> Env_config_snapshot_core.Raw_environment raw_env)
  }
;;

let effective_entry ?(sensitive = false) ~default ~read env_name description =
  { spec = Env_config_snapshot_core.make_spec ~sensitive ~default env_name description
  ; collect =
      (fun () ->
        let value, source = read () in
        Env_config_snapshot_core.Applied_value { value; source })
  }
;;

(* [t] and [observed] both carry a [spec], and [observed] is declared second,
   so an unannotated [collector.spec] resolves against [observed] and the next
   field access has nowhere to go. The annotation names which record this is. *)
let collect (collector : t) : observed =
  { spec = collector.spec; observation = collector.collect () }

let project observed =
  Env_config_snapshot_core.to_json observed.spec observed.observation

let to_json collector = collector |> collect |> project

let category name collectors =
  let observed = List.map collect collectors in
  name, `List (List.map project observed)
