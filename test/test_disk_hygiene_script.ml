open Alcotest

let source_root () =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when String.trim root <> "" -> root
  | _ -> Sys.getcwd ()

let read_file path =
  In_channel.with_open_bin path In_channel.input_all

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let rec mkdir_p path =
  if path = "" || path = "." || path = "/" then
    ()
  else if Sys.file_exists path then
    ()
  else begin
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755
  end

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end else
      Sys.remove path

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let run_process ~env ~cwd prog argv =
  (* The reset must see only the fixture's home and cache settings. *)
  let env = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
  let out = Filename.temp_file "disk-hygiene-out" ".txt" in
  let err = Filename.temp_file "disk-hygiene-err" ".txt" in
  let out_fd = Unix.openfile out [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  let err_fd = Unix.openfile err [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  let original_cwd = Sys.getcwd () in
  let pid =
    Fun.protect
      ~finally:(fun () ->
        Sys.chdir original_cwd;
        Unix.close out_fd;
        Unix.close err_fd)
      (fun () ->
        Sys.chdir cwd;
        Unix.create_process_env prog argv env Unix.stdin out_fd
          err_fd)
  in
  let _, status = Unix.waitpid [] pid in
  let code =
    match status with
    | Unix.WEXITED code -> code
    | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> 255
  in
  let stdout = read_file out in
  let stderr = read_file err in
  Sys.remove out;
  Sys.remove err;
  (code, stdout, stderr)

let copy_script ~repo_root rel_path =
  let src = Filename.concat (source_root ()) rel_path in
  let dst = Filename.concat repo_root rel_path in
  mkdir_p (Filename.dirname dst);
  write_file dst (read_file src);
  Unix.chmod dst 0o755

let install_fake_dune ~dir =
  let bin_dir = Filename.concat dir "bin" in
  mkdir_p bin_dir;
  let dune_path = Filename.concat bin_dir "dune" in
  write_file dune_path
    {|#!/bin/sh
set -eu
log_file="${FAKE_DUNE_LOG:?}"
if [ "${1:-}" = "cache" ] && [ "${2:-}" = "size" ]; then
  printf '5.11GB\n'
  exit 0
fi
if [ "${1:-}" = "cache" ] && [ "${2:-}" = "trim" ]; then
  printf '%s\n' "$*" >>"$log_file"
  printf 'Freed 0B (0 files removed)\n'
  exit 0
fi
printf 'unexpected dune invocation: %s\n' "$*" >&2
exit 1
|}
  ;
  Unix.chmod dune_path 0o755;
  bin_dir

let test_disk_hygiene_fix_path () =
  with_temp_dir "disk-hygiene-fix" (fun dir ->
      let repo_dir = Filename.concat dir "repo" in
      let home_dir = Filename.concat dir "home" in
      let dune_log = Filename.concat dir "fake-dune.log" in
      mkdir_p repo_dir;
      mkdir_p home_dir;
      copy_script ~repo_root:repo_dir "scripts/disk-hygiene.sh";
      mkdir_p (Filename.concat repo_dir "_build");
      mkdir_p (Filename.concat repo_dir "_build_extra");
      mkdir_p (Filename.concat repo_dir ".worktrees/alpha");
      let other = Filename.concat repo_dir "operator-notes" in
      write_file other "keep these notes";
      write_file (Filename.concat repo_dir "_build/keep") "main-build";
      write_file (Filename.concat repo_dir "_build_extra/tmp") "extra-build";
      mkdir_p (Filename.concat home_dir ".cache/dune/db/files/v4");
      write_file
        (Filename.concat home_dir ".cache/dune/db/files/v4/blob")
        (String.make (2 * 1024 * 1024) 'a');
      let fake_bin = install_fake_dune ~dir in
      let env =
        [
          ("HOME", home_dir);
          ("PATH", fake_bin ^ ":/usr/bin:/bin");
          ("LC_ALL", "C");
          ("FAKE_DUNE_LOG", dune_log);
          ("MASC_DISK_HYGIENE_DUNE_CACHE_WARN_MB", "1");
          ("MASC_DISK_HYGIENE_DUNE_CACHE_MISMATCH_WARN_MB", "1");
          ("MASC_DISK_HYGIENE_EXTRA_BUILD_WARN_MB", "1");
          ("MASC_DISK_HYGIENE_WORKTREE_WARN_COUNT", "5");
        ]
      in
      let script = Filename.concat repo_dir "scripts/disk-hygiene.sh" in
      let code1, stdout1, stderr1 =
        run_process ~cwd:repo_dir ~env script [| script |]
      in
      check bool "warn-only run returns nonzero" true (code1 <> 0);
      let warned name =
        String.split_on_char '\n' stdout1
        |> List.exists (fun line ->
               match String.split_on_char ' ' line |> List.filter (( <> ) "") with
               | key :: "warn" :: _ -> key = name
               | _ -> false)
      in
      check bool "reports dune cache warning" true (warned "dune_cache");
      check bool "reports build dirs warning" true (warned "build_dirs");
      check bool "stderr empty on report run" true (String.trim stderr1 = "");

      let code2, stdout2, stderr2 =
        run_process ~cwd:repo_dir ~env script
          [|
            script;
            "--fix";
            "--reset-dune-cache";
            "--clean-extra-build-dirs";
          |]
      in
      if code2 <> 0 then
        failf "disk hygiene fix failed (%d)\nstdout:\n%s\nstderr:\n%s"
          code2 stdout2 stderr2;
      check string "unrelated files preserved" "keep these notes" (read_file other);
      check bool "extra build dir removed" false
        (Sys.file_exists (Filename.concat repo_dir "_build_extra"));
      check bool "main _build preserved" true
        (Sys.file_exists (Filename.concat repo_dir "_build"));
      check bool "dune cache reset removed cache dir" false
        (Sys.file_exists (Filename.concat home_dir ".cache/dune"));
      let dune_log_contents = read_file dune_log in
      check bool "trim invoked with default size" true
        (String_util.contains_substring dune_log_contents "cache trim --size=20GB");
      check bool "post-fix summary printed" true
        (String_util.contains_substring stdout2 "Post-fix:");
      check bool "post-fix summary is clean" true
        (String_util.contains_substring stdout2 "summary ok=3 warn=0"))

(* The script is run when the disk is full, so it must not need a file of its
   own. [ulimit -f 0] lets no file take a byte. The list of errors is longer
   than 64 KiB because newer bash keeps a shorter here-string in a pipe. *)
let test_disk_hygiene_trims_without_room_for_a_file () =
  with_temp_dir "disk-hygiene-full" (fun dir ->
      let repo_dir = Filename.concat dir "repo" in
      let cache_dir = Filename.concat dir "cache" in
      mkdir_p cache_dir;
      copy_script ~repo_root:repo_dir "scripts/disk-hygiene.sh";
      let fake_bin = install_fake_dune ~dir in
      let fake_du = Filename.concat fake_bin "du" in
      write_file fake_du
        {|#!/bin/sh
awk 'BEGIN { for (i = 0; i < 3000; i++) print "du: object-" i ": No such file or directory" }' >&2
printf '2048\t%s\n' "$2"
exit 1
|};
      Unix.chmod fake_du 0o755;
      let env =
        [
          ("HOME", dir);
          ("PATH", fake_bin ^ ":/usr/bin:/bin");
          ("LC_ALL", "C");
          ("DUNE_CACHE_DIR", cache_dir);
          ("FAKE_DUNE_LOG", "/dev/null");
        ]
      in
      let script = Filename.concat repo_dir "scripts/disk-hygiene.sh" in
      (* [cat] stands outside the limit: it writes the output file. *)
      let limited = {|(ulimit -f 0; exec "$0" --fix) 2>&1 | cat|} in
      let _, stdout, _ =
        run_process ~cwd:repo_dir ~env "/bin/sh"
          [| "sh"; "-c"; limited; script |]
      in
      if not (String_util.contains_substring stdout "Freed 0B") then
        failf "the cache was not trimmed:\n%s" stdout)

let () =
  run "disk_hygiene_script"
    [
      ( "script",
        [
          test_case "disk hygiene trims cache and cleans extra builds" `Quick
            test_disk_hygiene_fix_path;
          test_case "disk hygiene trims the cache when no file can be written"
            `Quick test_disk_hygiene_trims_without_room_for_a_file;
        ] );
    ]
