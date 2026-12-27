(* Replay the trial on directories. Only the container runtime and image
   metadata are fixtures. The record, decisions, claim and copy scripts
   and the assertions on files are the ones used for the Apple trial. *)
module Marker = Masc.Keeper_sandbox_microvm_volume_claim_scripts
module Copy = Masc.Keeper_sandbox_microvm_volume_copy

type action =
  | List_volumes
  | List_guests
  | Create of string * string
  | Delete of string
  | Inspect of string
  | Usage of string list
  | Claim of string * (marker:string -> string)
  | Copy_to of string * string
  | In_volume of string * string

let mount root name =
  if List.mem name [ ""; "."; ".." ] || Filename.basename name <> name
  then Alcotest.fail "not a trial volume name";
  Filename.concat root name
;;

(* Keep the real --env data as argv. The scripts receive a private temporary
   path in place of a mount path. No guest CLI or shell expansion of values. *)
let rec environment = function
  | "--env" :: binding :: rest -> binding :: environment rest
  | _ :: rest -> environment rest
  | [] -> []
;;

let run root action ~timeout_sec argv =
  let directory = mount root in
  let files name = Filename.concat (directory name) "files" in
  let image name = Filename.concat (directory name) "volume.img" in
  let ok text = Unix.WEXITED 0, text, "" in
  let json value = ok (Yojson.Safe.to_string value) in
  let exec = Process_eio.run_argv_with_status_split ~timeout_sec in
  let shell script = exec (["env"] @ environment argv @ ["/bin/sh"; "-eu"; "-c"; script]) in
  match action with
  | List_guests -> json (`List [])
  | List_volumes ->
    let rows = Array.to_list (Sys.readdir root) |> List.map (fun name -> `Assoc [ "id", `String name ]) in
    json (`List rows)
  | Create (name, size) ->
    Unix.mkdir (directory name) 0o700;
    Unix.mkdir (files name) 0o700;
    Out_channel.with_open_bin (image name) (fun out -> output_string out size);
    ok name
  | Delete name ->
    Fs_compat.remove_tree (directory name);
    ok name
  | Inspect name ->
    let size = In_channel.with_open_bin (image name) In_channel.input_all |> int_of_string in
    let config =
      `Assoc [ "name", `String name; "format", `String "ext4"
             ; "sizeInBytes", `Int size; "source", `String (image name) ]
    in
    json (`List [ `Assoc [ "configuration", config ] ])
  | Usage names ->
    if not (List.exists (fun name -> argv = [ "du"; "-k"; image name ]) names)
    then Alcotest.fail "unexpected usage path";
    exec argv
  | Claim (name, script) ->
    shell (script ~marker:(Filename.concat (files name) Marker.volume_claims_marker_name))
  | Copy_to (source, name) ->
    shell (Copy.copy_script_with ~source:(files source) ~target:(files name) ~copy_name:name)
  | In_volume (name, script) ->
    shell ("cd " ^ Filename.quote (files name) ^ "\n" ^ script)
;;
