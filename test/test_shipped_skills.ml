(* The first-party Skills under skills/ are embedded in the binary and installed
   into every new workspace, so each one has to be admitted by the same parser a
   Keeper turn uses. These tests read the shipped files, not copies of them. *)

open Alcotest
module Skills = Masc.Keeper_skill_catalog

let skills_root = "../skills"
let skill_path name = Filename.concat (Filename.concat skills_root name) "SKILL.md"

let shipped_packages () =
  Sys.readdir skills_root
  |> Array.to_list
  |> List.filter (fun name -> Sys.file_exists (skill_path name))
  |> List.sort String.compare
;;

let parsed name =
  let document = In_channel.with_open_bin (skill_path name) In_channel.input_all in
  match Skills.parse_skill ~directory:name document with
  | Ok skill -> skill
  | Error error -> fail (name ^ ": " ^ Skills.error_to_string error)
;;

let test_every_shipped_skill_is_admitted () =
  let packages = shipped_packages () in
  check bool "skills/ holds at least one package" true (packages <> []);
  List.iter (fun name -> ignore (parsed name : Skills.skill)) packages
;;

let rec markdown_files dir =
  Sys.readdir dir
  |> Array.to_list
  |> List.sort String.compare
  |> List.concat_map (fun name ->
    let path = Filename.concat dir name in
    if Sys.is_directory path
    then markdown_files path
    else if Filename.check_suffix name ".md"
    then [ path ]
    else [])
;;

(* keeper_skill answers a larger file with a head and tail preview, so the
   middle of the instructions never reaches a Keeper that reads it once. *)
let test_every_shipped_file_fits_one_read () =
  let limit = Common.max_tool_result_wire_bytes in
  let too_long =
    markdown_files skills_root
    |> List.filter_map (fun path ->
      let bytes = (Unix.stat path).Unix.st_size in
      if bytes > limit then Some (Printf.sprintf "%s: %d bytes" path bytes) else None)
  in
  check (list string) (Printf.sprintf "files over %d bytes" limit) [] too_long
;;

let () =
  run
    "shipped skills"
    [ ( "admission"
      , [ test_case
            "every shipped skill is admitted"
            `Quick
            test_every_shipped_skill_is_admitted
        ] )
    ; ( "delivery"
      , [ test_case
            "every shipped file fits one read"
            `Quick
            test_every_shipped_file_fits_one_read
        ] )
    ]
;;
