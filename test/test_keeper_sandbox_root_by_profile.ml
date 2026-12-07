(** Which directory a keeper can be handed a file in.

    A keeper reads paths relative to its own sandbox root and refuses anything
    outside it: measured on a live workspace, [/tmp] comes back as
    [path_outside_sandbox] and a workspace-relative path is simply not found,
    while a file placed in the root and named bare is read.

    The root is not one place: a Docker keeper's has a [docker] directory in
    the middle of it. Anything writing a file for a keeper to read has to ask
    rather than assume, and this is what it gets back.

    It used to say a local keeper's root is [.masc/playground/<name>/] and
    that a keeper declaring nothing takes it. #32078 removed that arm -- a
    keeper runs under docker, microvm or ssh, or not at all -- so declaring
    "local" now raises and a declaration that names no profile has no root
    to take. Those two cases are gone; the refusal is asserted in their
    place.

    An absent declaration is a different answer: a workspace producer that
    declares nothing owns the playground bundle. The reader takes the
    declaration file from its caller rather than building the path itself,
    because the server's declaration directory follows MASC_CONFIG_DIR
    (#53090). The fixture names a file of its own. *)

open Alcotest

let declaration base name =
  Filename.concat (Filename.concat base "declarations") (name ^ ".toml")

let with_workspace declare f =
  let base = Filename.temp_file "masc-sandbox-root" "" in
  Sys.remove base;
  let rec mkdir_p path =
    if not (Sys.file_exists path) then begin
      mkdir_p (Filename.dirname path);
      Sys.mkdir path 0o755
    end
  in
  mkdir_p (Filename.concat base "declarations");
  List.iter
    (fun (name, contents) ->
      let channel = open_out (declaration base name) in
      Fun.protect
        ~finally:(fun () -> close_out_noerr channel)
        (fun () -> output_string channel contents))
    declare;
  Fun.protect ~finally:(fun () -> ()) (fun () -> f base)
;;

let declaring profile =
  Printf.sprintf "[keeper]\nsandbox_profile = %S\n%s" profile
    (if String.equal profile "remote_ssh" then "" else "sandbox_image = \"base\"\n")
;;

let root base name =
  Keeper_sandbox_config.host_root_abs_of_producer
    ~base_path:base ~agent_name:name ~declaration_path:(declaration base name)
;;

(* The profile puts a directory in the middle, and that directory is the whole
   difference between a file the keeper reads and one it never sees. *)
let test_the_profile_decides_the_root () =
  with_workspace [ ("boxed", declaring "docker") ] (fun base ->
      check string "a Docker keeper's, one level in"
        (Filename.concat base ".masc/playground/docker/boxed/")
        (root base "boxed"))
;;

(* A keeper whose declaration names no profile has no root. Asserted rather
   than left out, because the thing that used to happen here -- falling
   through to a default -- is what wrote files into a directory nothing
   reads. *)
let test_a_declaration_without_a_profile_has_no_root () =
  with_workspace [ ("undeclared", "[keeper]\n") ] (fun base ->
      match root base "undeclared" with
      | answer ->
        failf "a keeper declaring no profile answered with a root: %S" answer
      | exception Keeper_sandbox_config.Invalid_keeper_sandbox_config _ -> ())
;;

let () =
  run
    "keeper_sandbox_root_by_profile"
    [ ( "root"
      , [ test_case "the profile decides the root" `Quick
            test_the_profile_decides_the_root
        ; test_case "a declaration without a profile has no root" `Quick
            test_a_declaration_without_a_profile_has_no_root
        ] )
    ]
;;
