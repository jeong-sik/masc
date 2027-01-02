let () =
  let rec options instance directories = function
    | ["confirm-previous-boot";"--instance";instance_id;"--slot";directory;
       "--pid";raw;"--started";started;"--boot-id";previous_boot]
      when Option.is_none instance && directories=[] ->
        (match int_of_string_opt raw with
         | Some pid when Int.to_string pid=raw ->
             Native_addon_lease.confirm_previous_boot ~directory
               ~expected:{instance_id;pid;started} ~previous_boot
         | Some _ | None -> Error (Native_addon_lease.Invalid_claim "expected a decimal owner PID"))
    | "--instance"::value::rest when Option.is_none instance -> options (Some value) directories rest
    | "--slot"::directory::rest -> options instance (directory::directories) rest
    | "--"::command::arguments ->
        (match instance with
         | Some instance_id -> Native_addon_lease.exec ~instance_id ~directories ~command ~arguments
         | None -> Error (Native_addon_lease.Invalid_claim "--instance is required"))
    | _ -> Error (Native_addon_lease.Invalid_claim
        "usage: masc-native-addon-launcher --instance ID --slot PRIVATE_DIR [--slot PRIVATE_DIR] -- COMMAND [ARG ...]\n\
         or: masc-native-addon-launcher confirm-previous-boot --instance ID --slot PRIVATE_DIR --pid PID --started TOKEN --boot-id UUID") in
  match options None [] (List.tl (Array.to_list Sys.argv)) with
  | Ok () -> ()
  | Error error -> prerr_endline (Native_addon_lease.error_to_string error);exit 1
