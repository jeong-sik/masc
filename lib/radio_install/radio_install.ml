module Options = Radio_install_options
module Plan = Radio_install_plan
module Programs = Radio_install_programs
module Link = Radio_install_link
module Publish = Radio_install_publish
module Release = Radio_install_release
module Retention = Radio_install_retention
module Table = Radio_station.Table

open Result.Syntax

let upgrade ~root ~random (request : Options.upgrade) =
  let home = request.location in
  let declaration = Release.declaration home in
  let* () = Release.recover home ~dry_run:request.dry_run in
  let* installed = Publish.installed_text declaration in
  match installed with
  | None -> Ok "No radio is installed."
  | Some installed ->
    let* source = Otoml_strings.parse installed in
    let* doc = Table.table declaration source in
    let* enabled = Table.flag ~default:true doc "enabled" in
    if not enabled then Ok "The installed radio is turned off, so it stays as it is."
    else
      let* previous = Plan.previous ~declaration ~installed ~releases:(Release.releases home) in
      let* options = Options.for_upgrade request ~installed:previous.command in
      let run options = Release.run ~root ~random ~options ~previous:(Some previous) in
      let* plan = run options in
      if request.dry_run then Ok (Release.summary plan)
      else if not (Release.changed plan) then Release.finish_unchanged ~location:home ~previous plan
      else
        let* result = run { options with mode = Publish (Release.publish_id plan) } in
        Release.published_message result

let execute ~root ~random args =
  let upgrading, args = match args with "upgrade" :: rest -> true, rest | _ -> false, args in
  let* command = Options.parse ~upgrade:upgrading args in
  match command with
  | Help -> Ok ()
  | Print_preset ->
    let+ text = Plan.read (Filename.concat root "config/patch-templates/preset-broadcast-station/patch.toml") in
    print_string text
  | Upgrade request ->
    let+ message = upgrade ~root ~random request in
    print_endline message
  | Manual options ->
    let* () = Release.recover options.location ~dry_run:(options.mode = Options.Dry_run) in
    let+ result = Release.run ~root ~random ~options ~previous:None in
    print_endline (Release.summary result)

let run env args =
  match args with
  | [ "--publication"; package ] when package <> "" ->
    let stamp = Sys.getenv_opt "MASC_RADIO_SOURCE" in
    Radio_install_source.readings ~package ~stamp |> Yojson.Safe.to_string |> print_endline;
    Ok ()
  | "--checkout" :: root :: rest when root <> "" ->
    let root = Unix.realpath root in
    let random length =
      Eio.Buf_read.take length (Eio.Buf_read.of_flow ~max_size:length (Eio.Stdenv.secure_random env)) in
    execute ~root ~random rest
  | _ -> Error "usage: masc-addon-worker radio-install (--checkout REPO [upgrade] [options] | --publication DIR)"

let main env args =
  ignore (Unix.umask 0o077);
  Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  let error reason = prerr_endline reason; 2 in
  match run env args with
  | Ok () -> 0
  | Error message -> error message
  | exception Unix.Unix_error (reason, fn, path) ->
    error (Printf.sprintf "%s %s: %s" fn path (Unix.error_message reason))
  | exception Sys_error message -> error message
  | exception End_of_file -> error "Incomplete input to the radio installer"
