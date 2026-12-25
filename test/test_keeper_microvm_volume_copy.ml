(* The copy script, run by the host's shell over two folders. A copy that is not
   the same as the original, and is taken for one, loses a Keeper's work. *)

module Copy = Masc.Keeper_sandbox_microvm_volume_copy

let name = "masc-keeper-ws-0a1b2c3d-copy-1-alice"

let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let read path = In_channel.with_open_bin path In_channel.input_all
let shell command = Alcotest.(check int) command 0 (Sys.command command)

(* The script is for the guest, whose find and stat are GNU's. *)
let has_guest_tools =
  lazy (Sys.command "find --version >/dev/null 2>&1 && stat --version >/dev/null 2>&1" = 0)
;;

type run =
  { code : int
  ; stdout : string
  ; stderr : string
  }

let with_volumes check =
  if not (Lazy.force has_guest_tools) then Alcotest.skip ();
  let root = Filename.temp_dir "masc-volume-copy" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let at = Filename.concat root in
       let source = at "source" and target = at "target" and tools = at "tools" in
       List.iter (fun path -> Unix.mkdir path 0o755) [ source; target; tools ];
       let run () =
         write (at "script") (Copy.copy_script_with ~source ~target ~copy_name:name);
         let code =
           Sys.command
             (Printf.sprintf "PATH=%s:\"$PATH\" /bin/sh %s > %s 2> %s" (Filename.quote tools)
                (Filename.quote (at "script")) (Filename.quote (at "out"))
                (Filename.quote (at "err")))
         in
         { code; stdout = read (at "out"); stderr = read (at "err") }
       in
       check ~source ~target ~tools ~run)
;;

let refused label ~target ~says run =
  Alcotest.(check bool) (label ^ ": the helper fails") true (run.code <> 0);
  Alcotest.(check bool) (label ^ ": it does not say it copied") false
    (Copy.copy_finished ~copy:name ~stdout:run.stdout);
  Alcotest.(check string) (label ^ ": why") says run.stderr;
  Alcotest.(check string) (label ^ ": the copy says it is not finished")
    ("copying " ^ name ^ "\n")
    (read (Filename.concat target ".masc-volume-copy"))
;;

(* Runs the real [cp], then something else. *)
let cp_followed_by ~tools command =
  let path = Filename.concat tools "cp" in
  write path
    (Printf.sprintf "#!/bin/sh\nPATH=${PATH#*:} cp \"$@\" || exit\n%s\n" command);
  Unix.chmod path 0o755
;;

let test_everything_is_copied () =
  with_volumes (fun ~source ~target ~tools:_ ~run ->
    shell
      (Printf.sprintf
         {sh|cd %s && mkdir -p alice/repo/.git alice/empty lost+found && printf hi > alice/a &&
ln alice/a alice/repo/hard && ln alice/a top && ln -s ../nowhere alice/link &&
mkfifo alice/pipe && printf x > "alice/new
line" && printf y > alice/-dash && printf '#!/bin/sh\n' > alice/exec && chmod 750 alice/exec &&
touch -d '2020-01-01 00:00:00.123456789' alice/a && printf '[\n' > .masc-volume-claims.json &&
printf 'copied another\n' > .masc-volume-copy && printf z > lost+found/found|sh}
         (Filename.quote source));
    let result = run () in
    Alcotest.(check string) "nothing went wrong" "" result.stderr;
    Alcotest.(check int) "the helper succeeds" 0 result.code;
    Alcotest.(check bool) "and says so" true
      (Copy.copy_finished ~copy:name ~stdout:result.stdout);
    let copied path = Unix.LargeFile.lstat (Filename.concat target path) in
    Alcotest.(check string) "a file" "y" (read (Filename.concat target "alice/-dash"));
    Alcotest.(check int) "files linked across folders are one file" 3
      (copied "alice/a").Unix.LargeFile.st_nlink;
    Alcotest.(check string) "a link that leads nowhere" "../nowhere"
      (Unix.readlink (Filename.concat target "alice/link"));
    Alcotest.(check int) "a mode" 0o750 (copied "alice/exec").Unix.LargeFile.st_perm;
    Alcotest.(check (float 0.001)) "a time"
      (Unix.LargeFile.lstat (Filename.concat source "alice/a")).Unix.LargeFile.st_mtime
      (copied "alice/a").Unix.LargeFile.st_mtime;
    Alcotest.(check bool) "an empty folder" true
      ((copied "alice/empty").Unix.LargeFile.st_kind = Unix.S_DIR);
    Alcotest.(check (list string)) "masc's own files stay on the original"
      [ ".masc-volume-copy"; "alice"; "top" ]
      (List.sort String.compare (Array.to_list (Sys.readdir target)));
    Alcotest.(check string) "the copy knows its name" ("copied " ^ name ^ "\n")
      (read (Filename.concat target ".masc-volume-copy"));
    let again = run () in
    Alcotest.(check bool) "a volume with files in it is not written over" true (again.code <> 0);
    Alcotest.(check string) "why" "the volume to copy into is not empty\n" again.stderr;
    Alcotest.(check string) "its files are left" "y" (read (Filename.concat target "alice/-dash")))
;;

let test_an_empty_volume_is_copied () =
  with_volumes (fun ~source:_ ~target:_ ~tools:_ ~run ->
    let result = run () in
    Alcotest.(check bool) "nothing to copy is a copy" true
      (result.code = 0 && Copy.copy_finished ~copy:name ~stdout:result.stdout))
;;

let test_an_original_that_changes_is_refused () =
  with_volumes (fun ~source ~target ~tools ~run ->
    write (Filename.concat source "a") "before";
    cp_followed_by ~tools
      (Printf.sprintf "printf more >> %s" (Filename.quote (Filename.concat source "a")));
    refused "changed" ~target ~says:"the original changed while it was copied\n" (run ()))
;;

let test_a_copy_that_differs_is_refused () =
  with_volumes (fun ~source ~target ~tools ~run ->
    let original = Filename.quote (Filename.concat source "a")
    and copy = Filename.quote (Filename.concat target "a") in
    write (Filename.concat source "a") "same";
    (* The same size, mode and time: only the content tells. *)
    cp_followed_by ~tools
      (Printf.sprintf "printf SAME > %s && touch -r %s %s" copy original copy);
    refused "differs" ~target ~says:"the copy differs from the original\n" (run ()))
;;

let test_the_helper_cannot_write_the_original () =
  let argv =
    Copy.apple_volume_copy_argv ~base_path:"/tmp/ws" ~keeper_name:"alice" ~source:"from"
      ~copy:"into" ~image:"image"
  in
  let rec volumes = function
    | "--volume" :: value :: rest -> value :: volumes rest
    | _ :: rest -> volumes rest
    | [] -> []
  in
  Alcotest.(check (list string)) "what is mounted, and how"
    [ "from:/masc-copy-source:ro"; "into:/masc-copy-target" ]
    (volumes argv);
  Alcotest.(check bool) "two workspaces have two helpers" false
    (String.equal
       (Copy.helper_name ~base_path:"/tmp/ws" ~keeper_name:"alice")
       (Copy.helper_name ~base_path:"/tmp/other" ~keeper_name:"alice"))
;;

let () =
  Alcotest.run "keeper_microvm_volume_copy"
    [ ( "script"
      , [ Alcotest.test_case "everything is copied" `Quick test_everything_is_copied
        ; Alcotest.test_case "an empty volume is copied" `Quick test_an_empty_volume_is_copied
        ; Alcotest.test_case "an original that changes is refused" `Quick
            test_an_original_that_changes_is_refused
        ; Alcotest.test_case "a copy that differs is refused" `Quick
            test_a_copy_that_differs_is_refused
        ] )
    ; ( "helper"
      , [ Alcotest.test_case "it cannot write the original" `Quick
            test_the_helper_cannot_write_the_original
        ] )
    ]
;;
