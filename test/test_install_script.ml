open Alcotest

let string_contains haystack needle =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen > hlen then false
  else
    let found = ref false in
    for i = 0 to hlen - nlen do
      if not !found && String.sub haystack i nlen = needle then found := true
    done;
    !found
;;

let read_file path =
  let ic = open_in path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      In_channel.input_all ic)
;;

let write_file path content =
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () ->
      output_string oc content)
;;

let rec find_source_root_from dir hops rel =
  if hops > 8 then None
  else if Sys.file_exists (Filename.concat dir rel) then Some dir
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then None
    else find_source_root_from parent (hops + 1) rel
;;

let source_root () =
  let anchor = "scripts/install.sh" in
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root
    when String.trim root <> "" && Sys.file_exists (Filename.concat root anchor) ->
    root
  | _ ->
    (match find_source_root_from (Sys.getcwd ()) 0 anchor with
     | Some root -> root
     | None -> fail "could not locate repo source root")
;;

let project_version () =
  let raw = read_file (Filename.concat (source_root ()) "dune-project") in
  let prefix = "(version " in
  raw
  |> String.split_on_char '\n'
  |> List.find_map (fun line ->
    let line = String.trim line in
    let prefix_len = String.length prefix in
    if String.length line > prefix_len
       && String.sub line 0 prefix_len = prefix
       && line.[String.length line - 1] = ')'
    then
      Some
        (String.sub line prefix_len (String.length line - prefix_len - 1))
    else None)
  |> function
  | Some version -> version
  | None -> fail "could not parse dune-project version"
;;

let release_tag () =
  let version = project_version () in
  if String.length version > 0 && version.[0] = 'v' then version else "v" ^ version
;;

let real_masc_binary () =
  match Sys.getenv_opt "MASC_INSTALL_TEST_MASC" with
  | Some path when String.trim path <> "" ->
    if Sys.file_exists path then path
    else failf "MASC_INSTALL_TEST_MASC does not exist: %s" path
  | _ ->
    let root = source_root () in
    let candidates =
      [ Filename.concat root "_build/default/bin/main_eio.exe"
      ; Filename.concat (Sys.getcwd ()) "_build/default/bin/main_eio.exe"
      ]
    in
    (match List.find_opt Sys.file_exists candidates with
     | Some path -> path
     | None ->
       fail
         "main_eio executable not found. Build dependency ../bin/main_eio.exe or set MASC_INSTALL_TEST_MASC.")
;;

let unlink_if_exists path =
  try Unix.unlink path with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let assert_contains label text needle =
  check bool label true (string_contains text needle)
;;

let assert_not_contains label text needle =
  check bool label false (string_contains text needle)
;;

(* Alcotest renders the label on failure, so keep it short and attach only the
   last lines of the installer output — enough to name the failing stage without
   blowing up the summary block the 600s timeout can truncate. *)
let expect_install_exit0 ~label:(label : string) (output : string)
    (status : Unix.process_status) : unit =
  let exit0 = status = Unix.WEXITED 0 in
  if exit0 then check bool label true exit0
  else begin
    (* Alcotest truncates labels around 40 chars, so the installer tail goes to
       stderr instead: the CI job log keeps it right above the failure line. *)
    let tail =
      output |> String.split_on_char '\n'
      |> List.filter (fun l -> l <> "")
      |> List.rev |> List.filteri (fun i _ -> i < 8) |> List.rev
      |> String.concat "\n"
    in
    Printf.eprintf "[installer tail] %s\n%s\n%!" label tail;
    check bool label false exit0
  end
;;

(* Mirror install.sh's detect_asset so the staged release names the asset the
   script will request for this platform. *)
let platform_release_asset () =
  let uname flag =
    let ic = Unix.open_process_in ("uname " ^ flag) in
    let line = try String.trim (input_line ic) with End_of_file -> "" in
    ignore (Unix.close_process_in ic);
    line
  in
  match uname "-s", uname "-m" with
  | "Darwin", "arm64" -> "masc-macos-arm64"
  | "Linux", "x86_64" -> "masc-linux-x64"
  | "Linux", ("aarch64" | "arm64") -> "masc-linux-arm64"
  | os, arch -> failf "unsupported test platform for release asset: %s/%s" os arch
;;

(* Stage a file:// release mirror under [base_path] so install paths that
   download (e.g. the --force refresh) exercise the real curl+install flow
   hermetically instead of depending on a published GitHub release for the
   HEAD version — the forced-wizard tests broke on exactly that 404 when
   dune-project moved past the latest published release. The mirror includes
   actual checksums, including the mandatory macOS Python bootstrap digest. *)
let stage_release_mirror base_path =
  let dir = Filename.concat base_path (Filename.concat ".release" (release_tag ())) in
  ignore (Sys.command ("mkdir -p " ^ Filename.quote dir));
  let asset = Filename.concat dir (platform_release_asset ()) in
  unlink_if_exists asset;
  Unix.symlink (Unix.realpath (real_masc_binary ())) asset;
  let suffix =
    let name = platform_release_asset () in
    String.sub name 5 (String.length name - 5)
  in
  (* The terminal UI is a companion the installer refuses to skip, so the mirror
     has to carry it or every download path fails on a missing asset. The
     symlink target only has to be an executable file; nothing here runs it. *)
  let tui = Filename.concat dir ("masc-tui-" ^ suffix) in
  unlink_if_exists tui;
  Unix.symlink (Unix.realpath (real_masc_binary ())) tui;
  let helper =
    Filename.concat
      dir
      ("masc-deployment-preflight-helper-" ^ suffix)
  in
  unlink_if_exists helper;
  Unix.symlink (Unix.realpath (real_masc_binary ())) helper;
  let gate =
    Filename.concat
      dir
      ("masc-check-runtime-deployment-preflight-" ^ suffix)
  in
  unlink_if_exists gate;
  Unix.symlink
    (Unix.realpath
       (Filename.concat (source_root ()) "scripts/check-runtime-deployment-preflight.sh"))
    gate;
  (* The installer stages the SSH bootstrap companion unconditionally, and the
     server allowlist accepts exactly this asset name. It is a separate release
     asset from the guest shim above: the shim keeps its per-arch runtime name
     while this companion shares the platform suffix of the other mirrors. *)
  let ssh_bootstrap = Filename.concat dir ("masc-exec-ssh-bootstrap-" ^ suffix) in
  unlink_if_exists ssh_bootstrap;
  Unix.symlink (Unix.realpath (real_masc_binary ())) ssh_bootstrap;
  let addon_launcher = Filename.concat dir ("masc-native-addon-launcher-" ^ suffix) in
  unlink_if_exists addon_launcher;
  Unix.symlink (Unix.realpath (real_masc_binary ())) addon_launcher;
  let browser_addon_worker = Filename.concat dir ("masc-browser-addon-worker-" ^ suffix) in
  unlink_if_exists browser_addon_worker;
  Unix.symlink (Unix.realpath (real_masc_binary ())) browser_addon_worker;
  let addon_worker = Filename.concat dir ("masc-addon-worker-" ^ suffix) in
  unlink_if_exists addon_worker;
  Unix.symlink (Unix.realpath (real_masc_binary ())) addon_worker;
  let result_filter = Filename.concat dir ("masc-result-filter-" ^ suffix) in
  unlink_if_exists result_filter;
  Unix.symlink (Unix.realpath (real_masc_binary ())) result_filter;
  let browser = Filename.concat dir ("masc-browser-" ^ suffix) in
  unlink_if_exists browser;
  Unix.symlink (Unix.realpath (real_masc_binary ())) browser;
  (* The installer places but does not execute the guest shim. As with the
     companion fixtures, reuse the test binary bytes and retain the production
     asset name so missing-shim failures cannot hide wizard behavior. *)
  let shim_arch =
    match suffix with
    | "linux-x64" -> "amd64"
    | "linux-arm64" | "macos-arm64" -> "arm64"
    | other -> failf "unsupported guest shim fixture platform: %s" other
  in
  let shim = Filename.concat dir ("masc-exec-shim-linux-" ^ shim_arch) in
  unlink_if_exists shim;
  Unix.symlink (Unix.realpath (real_masc_binary ())) shim;
  let bundle_helper =
    Filename.concat (source_root ()) "scripts/release-dashboard-bundle.py"
  in
  write_file
    (Filename.concat dir ("masc-release-dashboard-bundle-" ^ suffix ^ ".py"))
    (read_file bundle_helper);
  (* Existing-workspace preflight downloads this release helper even when the
     model wizard is disabled. Stage its actual source bytes before computing
     SHA256SUMS, just as release assembly and install-smoke do. *)
  write_file
    (Filename.concat dir "install-runtime-setup.py")
    (read_file (Filename.concat (source_root ()) "scripts/install-runtime-setup.py"));
  (* These are test-owned bundle bytes, never a product dashboard build. The
     packaging tool still pairs them with the actual tested binary digest. *)
  let dashboard = Filename.concat dir "fixture-dashboard" in
  ignore (Sys.command ("mkdir -p " ^ Filename.quote dashboard));
  write_file (Filename.concat dashboard "index.html") "<html>installer fixture</html>";
  write_file (Filename.concat dashboard ".build-stamp") "2026-09-07T00:00:00Z\n";
  let commit_channel =
    Unix.open_process_in (Filename.quote asset ^ " build-commit")
  in
  let commit = String.trim (In_channel.input_all commit_channel) in
  (match Unix.close_process_in commit_channel with
   | Unix.WEXITED 0 -> ()
   | _ -> fail "release fixture binary must report embedded commit");
  let runtime_args =
    match suffix with
    | "macos-arm64" | "linux-arm64" | "linux-x64" ->
      let runtime_root = Filename.concat dir "fixture-runtime" in
      let runtime_archive = Filename.concat dir ("masc-runtime-" ^ suffix ^ ".tar.gz") in
      (* This forwards to the test host's interpreter. It exercises the verified
         bootstrap/install contract, not native Python or dylib portability. *)
      let script =
        {|import hashlib, io, json, os, pathlib, shlex, sys, tarfile
root, archive, binary, commit, platform = sys.argv[1:]
root = pathlib.Path(root)
root.mkdir(exist_ok=True)
probe = root / 'masc'
if probe.is_symlink() or probe.exists():
    probe.unlink()
probe.symlink_to(pathlib.Path(binary).resolve())
python = '#!/bin/sh\nexec ' + shlex.quote(os.path.realpath(sys.executable)) + ' "$@"\n'
files = {'python/bin/python3': (python.encode(), 0o755),
         'licenses/fixture.txt': (b'Test-only interpreter forwarding fixture.\n', 0o644),
         'runtime-provenance.json': (json.dumps({'source_commit': commit, 'platform': platform}).encode(), 0o644)}
with tarfile.open(archive, 'w:gz') as output:
    for name, (data, mode) in sorted(files.items()):
        info = tarfile.TarInfo(name)
        info.size, info.mode = len(data), mode
        output.addfile(info, io.BytesIO(data))
|}
      in
      let command =
        String.concat " "
          (List.map Filename.quote
             [ "python3"; "-c"; script; runtime_root; runtime_archive; asset; commit; suffix ])
      in
      check int "release fixture packages regular runtime members" 0 (Sys.command command);
      [ "--runtime-archive"; runtime_archive; "--runtime-root"; runtime_root ]
    | _ -> []
  in
  let companion_args =
    List.concat_map
      (fun (name, path) -> [ "--companion"; name; path ])
      [ "masc-tui", tui
      ; "masc-deployment-preflight-helper", helper
      ; "masc-check-runtime-deployment-preflight", gate
      ; "masc-exec-ssh-bootstrap", ssh_bootstrap
      ; "masc-native-addon-launcher", addon_launcher
      ; "masc-browser-addon-worker", browser_addon_worker
      ; "masc-addon-worker", addon_worker
      ; "masc-result-filter", result_filter
      ; "masc-browser", browser ]
  in
  let package_command =
    String.concat " "
      (List.map Filename.quote
         ([ "python3"; bundle_helper; "package"; "--binary"; asset
         ; "--binary-asset"; platform_release_asset (); "--assets"; dashboard
         ; "--source-commit"; commit; "--archive"
         ; Filename.concat dir ("masc-dashboard-" ^ suffix ^ ".tar.gz") ]
          @ companion_args @ runtime_args))
  in
  check int "release fixture packages matching dashboard" 0 (Sys.command package_command);
  let checksum_script =
    {|import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
lines = [hashlib.sha256(path.read_bytes()).hexdigest() + '  ' + path.name
         for path in sorted(root.iterdir()) if path.is_file() and path.name != 'SHA256SUMS']
(root / 'SHA256SUMS').write_text('\n'.join(lines) + '\n')
|}
  in
  let checksum_command =
    String.concat " "
      (List.map Filename.quote [ "python3"; "-c"; checksum_script; dir ])
  in
  check int "release fixture publishes artifact checksums" 0 (Sys.command checksum_command);
  "file://" ^ Filename.concat base_path ".release"
;;

let masc_dashboard_archive () =
  let name = platform_release_asset () in
  let suffix = String.sub name 5 (String.length name - 5) in
  "masc-dashboard-" ^ suffix ^ ".tar.gz"
;;
let install_real_masc_binary prefix mirror_dir =
  (* The installer's no-force path only accepts a dest that points into the
     release identity the mirrored bundle actually installs: the receipt
     digest directory that release-dashboard-bundle.py creates under
     $PREFIX/.masc-releases. Plant exactly that layout by running the same
     bundle helper install step the installer runs, then pointing dest at
     the installed identity. A hand-made 64-'0' slot never matches because
     the digest is computed from the staged receipt bytes. *)
  ignore (Sys.command ("mkdir -p " ^ Filename.quote prefix));
  let canonical_prefix = Unix.realpath prefix in
  (* The mirror stages the dashboard tarball under <base>/.release/<tag>/
     next to the binary asset; the helper --archive wants that exact path. *)
  let archive =
    Filename.concat
      (Filename.concat mirror_dir (release_tag ()))
      (masc_dashboard_archive ())
  in
  let suffix =
    let name = platform_release_asset () in
    String.sub name 5 (String.length name - 5)
  in
  (* The receipt inside the staged archive records exactly the companion set
     the mirror packaged (stage_release_mirror): the installer passes those
     same names to the helper, so the fixture must too or the helper rejects
     the install with "provided companions differ from receipt". Reuse the
     mirror's own asset files so the digests match as well. *)
  let mirror_tag_dir = Filename.concat mirror_dir (release_tag ()) in
  let companion_spec =
    [ "masc-tui", "masc-tui-" ^ suffix
    ; "masc-deployment-preflight-helper",
      "masc-deployment-preflight-helper-" ^ suffix
    ; "masc-check-runtime-deployment-preflight",
      "masc-check-runtime-deployment-preflight-" ^ suffix
    ; "masc-exec-ssh-bootstrap", "masc-exec-ssh-bootstrap-" ^ suffix
    ; "masc-native-addon-launcher", "masc-native-addon-launcher-" ^ suffix
    ; "masc-browser-addon-worker", "masc-browser-addon-worker-" ^ suffix
    ; "masc-addon-worker", "masc-addon-worker-" ^ suffix
    ; "masc-result-filter", "masc-result-filter-" ^ suffix
    ; "masc-browser", "masc-browser-" ^ suffix ]
    |> List.map (fun (name, asset) -> (name, Filename.concat mirror_tag_dir asset))
  in
  let companion_args =
    List.concat_map
      (fun (name, path) -> [ "--companion"; name; path ])
      companion_spec
  in
  let runtime_archive = Filename.concat mirror_tag_dir ("masc-runtime-" ^ suffix ^ ".tar.gz") in
  let runtime_args =
    if Sys.file_exists runtime_archive then
      [ "--runtime-archive"; runtime_archive ]
    else []
  in
  let bundle_helper =
    Filename.concat (source_root ()) "scripts/release-dashboard-bundle.py"
  in
  let install_command =
    String.concat " "
      (List.map Filename.quote
         ([ "python3"; bundle_helper; "install"; "--binary"; real_masc_binary ()
          ; "--archive"; archive; "--prefix"; canonical_prefix
          ; "--binary-asset"; platform_release_asset () ]
            @ companion_args @ runtime_args ))
  in
  let commit_command =
    String.concat " "
      (List.map Filename.quote
         [ "python3"; bundle_helper; "commit"; "--prefix"; canonical_prefix ])
  in
  (* install leaves the transaction journal behind on purpose; commit is what
     publishes it, and a second installer run would otherwise refuse to start
     with "unfinished install transaction". *)
  check int "fixture installs the managed release identity" 0
    (Sys.command install_command);
  check int "fixture commits the install transaction" 0
    (Sys.command commit_command)
;;


let release_identity_cache =
  (* Packaging the mirror and running the bundle-helper install + commit costs
     seconds per case, and the suite runs dozens of cases, which pushes the
     targeted run past its 600s budget. The staged release and the installed
     identity are byte-identical for every case, so build them once in a
     suite-wide cache and copy the tree per case; upgrade scenarios keep their
     own identity via existing_version, which rewrites dest afterwards. *)
  let cache = lazy (
    (* Per-process cache dir: a fixed global path would reuse a stale identity
       across builds and races when suites run concurrently. *)
    let base =
      Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "masc-install-identity-%d" (Unix.getpid ()))
    in
    ignore (Sys.command ("rm -rf " ^ Filename.quote base));
    at_exit (fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote base)));
    ignore (Sys.command ("mkdir -p " ^ Filename.quote base));
    ignore (stage_release_mirror base);
    install_real_masc_binary
      (Filename.concat base ".local")
      (Filename.concat base ".release");
    base)
  in
  fun () -> Lazy.force cache
;;

let run_install_status ?(extra_env = "") ?(seed_config = false) ?existing_version args base_path =
  let root = source_root () in
  let script = Filename.concat root "scripts/install.sh" in
  let prefix = Filename.concat base_path ".local" in
  let cache = release_identity_cache () in
  (* The cache already holds a packaged mirror (tarballs, checksums, receipt).
     Copying it wholesale removes the per-case python packaging cost that
     pushed the suite past its 601s deadline. *)
  (* The bundle helper's verify_tree compares each installed dashboard
     file's mtime against the receipt (release-dashboard-bundle.py), so the
     copy must preserve the identity tree's timestamps: plain cp -R stamps
     every copied file with now() and install.sh then rejects the case tree
     with "installed dashboard digest or build mtime differs". -p also keeps
     the mode the runtime-file checks in the receipt expect. *)
  check int "fixture copies the cached release mirror" 0
    (Sys.command (Printf.sprintf "cp -R -p %s %s"
       (Filename.quote (Filename.concat cache ".release"))
       (Filename.quote base_path)));
  let release_base_url = "file://" ^ Filename.concat base_path ".release" in
  let cached_releases =
    Filename.concat (Filename.concat cache ".local") ".masc-releases"
  in
  if not (Sys.file_exists cached_releases) then
    Alcotest.failf
      "release identity cache incomplete: %s does not exist (the cache's \
       bundle-helper install failed; see the 'fixture installs/commits the \
       managed release identity' assertions in the first failing case)"
      cached_releases;
  check int "fixture copies the installed release identities" 0
    (Sys.command (Printf.sprintf "mkdir -p %s && cp -R -p %s %s"
       (Filename.quote prefix)
       (Filename.quote cached_releases)
       (Filename.quote prefix)));
  (* install.sh reads one symlink level and compares it against
     <canonical prefix>/.masc-releases/<digest>/masc, so the copied
     identity tree needs a case-local pointer: recreate it here. *)
  let identity_dir =
    let releases = Filename.concat prefix ".masc-releases" in
    if not (Sys.file_exists releases) then
      Alcotest.failf
        "cached release identities missing: %s does not exist (the \
         suite-wide cache failed to publish .masc-releases; check the \
         'fixture installs/commits the managed release identity' \
         assertions above)"
        releases;
    let entries = Array.to_list (Sys.readdir releases) in
    match entries with
    | [ digest ] -> Filename.concat releases digest
    | _ ->
        Alcotest.failf "expected exactly one cached release identity, got %d"
          (List.length entries)
  in
  check int "fixture links the case-local release pointer" 0
    (Sys.command (Printf.sprintf "ln -sfn %s %s"
       (Filename.quote (Filename.concat identity_dir "masc"))
       (Filename.quote (Filename.concat prefix "masc"))));
  let canonical_prefix = Unix.realpath prefix in
  let expected_link = Filename.concat canonical_prefix
      (Filename.concat ".masc-releases"
         (Filename.concat (Filename.basename identity_dir) "masc")) in
  let actual_link =
    try Unix.readlink (Filename.concat prefix "masc")
    with _ -> "<missing pointer>"
  in
  check string "fixture pointer matches install.sh readlink contract"
    expected_link actual_link;
  Option.iter (fun version ->
    let installed = Filename.concat prefix "masc" in
    unlink_if_exists installed;
    write_file installed
      (Printf.sprintf "#!/bin/sh\nif [ \"$1\" = --version ]; then printf '%%s\\n' %s; else exec %s \"$@\"; fi\n"
         (Filename.quote version) (Filename.quote (Unix.realpath (real_masc_binary ()))));
    Unix.chmod installed 0o755) existing_version;
  let quoted_args = String.concat " " (List.map Filename.quote args) in
  let cmd =
    Printf.sprintf
      "%s%sMASC_RELEASE_BASE_URL=%s MASC_PREFIX=%s MASC_VERSION=%s bash %s --allow-unverified %s --base-path %s %s 2>&1"
      extra_env
      (if String.equal extra_env "" then "" else " ")
      (Filename.quote release_base_url)
      (Filename.quote prefix)
      (Filename.quote (release_tag ()))
      (Filename.quote script)
      (if seed_config then "" else "--no-seed")
      (Filename.quote base_path)
      quoted_args
  in
  let ic = Unix.open_process_in cmd in
  let closed = ref false in
  Fun.protect
    ~finally:(fun () -> if not !closed then ignore (Unix.close_process_in ic))
    (fun () ->
       let output = In_channel.input_all ic in
       closed := true;
       let status = Unix.close_process_in ic in
       output, status)
;;

let run_install args base_path =
  let output, status = run_install_status args base_path in
  match status with
  | Unix.WEXITED 0 -> output
  | _ ->
    Alcotest.fail
      (Printf.sprintf
         "install.sh exited with non-zero status: %s\ninstaller output:\n%s"
         (String.concat " " (List.map Filename.quote args))
         output)
;;

let test_config_seed_skips_each_existing_file_without_force () =
  let base_path = Filename.temp_dir "masc-install-skills-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let config = Filename.concat base_path ".masc/config" in
    let init = String.concat " "
        (List.map Filename.quote [ real_masc_binary (); "init"; "--base-path"; base_path ]) in
    check int "existing config prepared" 0 (Sys.command (init ^ " >/dev/null"));
    Fs_compat.remove_tree (Filename.concat base_path ".masc/skills");
    let runtime = Filename.concat config "runtime.toml" in
    let edited = read_file runtime ^ "\n# operator config survives\n" in
    write_file runtime edited;
    let omitted = Filename.concat config "prompts/keeper.md" in
    Sys.remove omitted;
    let output, status = run_install_status ~seed_config:true [ "--no-wizard"; "--no-guest-shim" ] base_path in
    expect_install_exit0 ~label:"upgrade keeps config" output status;
    let body = Filename.concat base_path ".masc/skills/browser-lanes/SKILL.md" in
    check bool "upgrade installs builtin Skill" true (Sys.file_exists body);
    check bool "upgrade installs reference" true
      (Sys.file_exists (Filename.concat (Filename.dirname body) "references/advanced.md"));
    check string "runtime bytes preserved" edited (read_file runtime);
    check bool "omitted prompt stays absent" false (Sys.file_exists omitted);
    write_file body "operator's browser skill";
    let output, status = run_install_status ~seed_config:true ["--no-wizard"; "--no-guest-shim"] base_path in
    expect_install_exit0 ~label:"reinstall keeps config" output status;
    check string "reinstall preserves Skill edit" "operator's browser skill" (read_file body))
;;

(* What follows [instructions =] in a keeper TOML, with the TOML string
   delimiters and surrounding whitespace taken off. Empty means the key is
   there but says nothing, which the loader treats the same as absent. *)
let instructions_body toml =
  let key = "instructions" in
  let rec find i =
    if i + String.length key > String.length toml then None
    else if String.sub toml i (String.length key) = key then Some (i + String.length key)
    else find (i + 1)
  in
  match find 0 with
  | None -> None
  | Some after_key ->
    let rest = String.sub toml after_key (String.length toml - after_key) in
    let rest = String.trim rest in
    let rest =
      if String.length rest > 0 && rest.[0] = '=' then
        String.trim (String.sub rest 1 (String.length rest - 1))
      else rest
    in
    let strip prefix s =
      let n = String.length prefix in
      if String.length s >= n && String.sub s 0 n = prefix then
        String.sub s n (String.length s - n)
      else s
    in
    Some (String.trim (strip "\"" (strip "\"\"\"" rest)))
;;

(* Every preset keeper TOML has to carry its own prompt.

   The classic preset kept its prompts in keepers/<name>/AGENT.md until #29593
   removed the only reader of that file. The TOMLs then had no
   keeper.instructions, which lib/keeper/keeper_types_profile.ml rejects at
   load, so `quickstart.sh --team classic` seeded four Keepers that could not
   start -- and nothing noticed, because no test read a preset TOML.

   The manifest check rides along: that list is what install.sh --team fetches,
   so a name in it with no file behind it is a broken install. *)
let test_presets_carry_their_own_instructions () =
  let root = source_root () in
  let presets_dir = Filename.concat root "presets" in
  let presets =
    Sys.readdir presets_dir
    |> Array.to_list
    |> List.filter (fun name -> Sys.is_directory (Filename.concat presets_dir name))
    |> List.sort String.compare
  in
  if presets = [] then failf "no presets found under %s" presets_dir;
  List.iter
    (fun preset ->
      let preset_dir = Filename.concat presets_dir preset in
      let manifest_path = Filename.concat preset_dir "manifest.txt" in
      if not (Sys.file_exists manifest_path) then
        failf "preset %s has no manifest.txt" preset;
      let entries =
        read_file manifest_path
        |> String.split_on_char '\n'
        |> List.map String.trim
        |> List.filter (fun line -> line <> "")
      in
      if entries = [] then failf "preset %s ships an empty manifest" preset;
      let keeper_tomls = ref 0 in
      List.iter
        (fun rel ->
          let path = Filename.concat preset_dir rel in
          if not (Sys.file_exists path) then
            failf "preset %s manifest lists a missing file: %s" preset rel;
          if Filename.check_suffix rel ".toml" then begin
            incr keeper_tomls;
            match instructions_body (read_file path) with
            | None -> failf "preset %s/%s sets no keeper.instructions" preset rel
            | Some "" -> failf "preset %s/%s has an empty keeper.instructions" preset rel
            | Some _ -> ()
          end)
        entries;
      if !keeper_tomls = 0 then failf "preset %s ships no keeper TOML" preset)
    presets
;;

let test_force_refreshes_same_version_existing_binary () =
  let tmpdir = Filename.temp_file "masc-install-force-refresh-" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote tmpdir)))
    (fun () ->
       let output = run_install [ "--dry-run"; "--force"; "--no-wizard" ] tmpdir in
       assert_contains
         "force refreshes same-version binary"
         output
         "overwriting because --force is set";
       assert_contains
         "force reaches download path"
         output
         "[dry-run] would download to";
       assert_not_contains "force does not skip binary download" output "skipping download")
;;

let test_existing_release_upgrade_preserves_workspace () =
  (* Two distinct rounds, both explicit about what they prove:
     - dry-run: the plan refuses to touch an unrelated existing binary and
       leaves the operator's runtime.toml byte-identical;
     - force: the real replacement runs and still preserves the operator's
       marker appended to runtime.toml. *)
  List.iter (fun force ->
    let dir = Filename.temp_file "masc-install-upgrade-" "" in
    Sys.remove dir;
    Unix.mkdir dir 0o700;
    Fun.protect
      ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote dir)))
      (fun () ->
        let init = String.concat " " (List.map Filename.quote
          [ real_masc_binary (); "init"; "--base-path"; dir ]) in
        check int "existing workspace initialized" 0 (Sys.command (init ^ " >/dev/null"));
        let marker = Filename.concat dir ".masc/config/runtime.toml" in
        let original = read_file marker ^ "\n# operator-owned config\n" in
        write_file marker original;
        if force then begin
          let output, status = run_install_status ~seed_config:true ~existing_version:"0.34.0"
            [ "--no-wizard"; "--force" ] dir in
          check bool "forced replacement over an unrelated binary succeeds" true (status = Unix.WEXITED 0);
          assert_contains "verified replacement completed" output "installed verified binary/dashboard";
          assert_contains "replacement is explicit" output "overwriting because --force is set";
          check string "operator runtime configuration preserved" original
            (read_file marker)
        end else begin
          let output, status = run_install_status ~seed_config:true ~existing_version:"0.34.0"
            [ "--no-wizard"; "--dry-run" ] dir in
          check bool "dry-run does not replace an unrelated binary" true (status <> Unix.WEXITED 0);
          assert_contains "dry-run refusal names the pointer rule" output
            "is not a managed release pointer; pass --force to replace it";
          check string "dry-run leaves operator runtime configuration untouched" original
            (read_file marker)
        end))
    [ false; true ]
;;

let test_unrelated_existing_binary_requires_force () =
  (* Post-#46314 an existing ~/.local/masc that is not a managed release
     pointer is never replaced without an explicit --force, and its bytes are
     never executed to establish identity. *)
  List.iter (fun force ->
    let dir = Filename.temp_file "masc-install-unrelated-" "" in
    Sys.remove dir;
    Unix.mkdir dir 0o700;
    Fun.protect
      ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote dir)))
      (fun () ->
         let output, status = run_install_status ~existing_version:"0.34.0"
           ([ "--dry-run"; "--no-wizard" ] @ (if force then [ "--force" ] else [])) dir in
         if force then begin
           check bool "forced install over unrelated binary succeeds" true (status = Unix.WEXITED 0);
           assert_contains "force path is explicit" output "overwriting because --force is set"
         end else begin
           check bool "unrelated binary is refused without force" true (status <> Unix.WEXITED 0);
           assert_contains "refusal names the pointer rule" output
             "is not a managed release pointer; pass --force to replace it"
         end))
    [ false; true ]
;;

let test_downgrade_and_unknown_version_require_force () =
  List.iter (fun version ->
    let dir = Filename.temp_dir "masc-install-version-refusal-" "" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
      let output, status = run_install_status ~existing_version:version
        [ "--dry-run"; "--no-wizard" ] dir in
      check bool "unrecognized version or downgrade is refused" true
        (status <> Unix.WEXITED 0);
      assert_contains "explicit overwrite instruction" output "pass --force to replace it"))
    [ "999.0.0"; "development-build" ]
;;

(* The whole road of --provider: the installer, the binary it placed, the setup
   program inside it and the settings. The key is made up, so no model is asked. *)
let test_provider_connects_the_service_whose_key_is_here () =
  let base_path = Filename.temp_dir "masc-install-provider-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let key = "not-a-real-key-of-a-test" in
    let extra_env =
      Printf.sprintf
        "HOME=%s MASC_INSTALL_NO_PING=1 DEEPSEEK_API_KEY=%s"
        (Filename.quote base_path)
        key
    in
    let output, status =
      run_install_status
        ~extra_env
        ~seed_config:true
        [ "--provider"; "deepseek"; "--no-guest-shim" ]
        base_path
    in
    expect_install_exit0 ~label:"--provider connects" output status;
    let settings = read_file (Filename.concat base_path ".masc/config/runtime.toml") in
    assert_not_contains "the settings hold no key" settings key;
    let toml = Otoml.Parser.from_string settings in
    let order = Otoml.find toml Otoml.get_string [ "runtime"; "default" ] in
    let steps =
      Otoml.find toml (Otoml.get_array Fun.id) [ "runtime"; "orders"; order; "steps" ]
    in
    check
      (list string)
      "Keepers call that service alone"
      [ "deepseek" ]
      (List.map (fun step -> Otoml.find step Otoml.get_string [ "service" ]) steps))
;;

let test_missing_provider_flag_value_errors () =
  let tmpdir = Filename.temp_file "masc-install-wizard-" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote tmpdir)))
    (fun () ->
      let output, status = run_install_status [ "--provider" ] tmpdir in
      check bool "missing provider value exits nonzero" true (status <> Unix.WEXITED 0);
      assert_contains "missing provider value message" output "--provider requires a value")
;;

let test_invalid_sandbox_profile_rejected () =
  let tmpdir = Filename.temp_file "masc-install-sandbox-" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote tmpdir)))
    (fun () ->
      let output, status = run_install_status [ "--sandbox"; "bogus" ] tmpdir in
      check bool "invalid sandbox exits nonzero" true (status <> Unix.WEXITED 0);
      assert_contains
        "invalid sandbox names the three real profiles"
        output
        "--sandbox must be docker, microvm, or remote_ssh")
;;

let test_local_sandbox_profile_rejected () =
  let tmpdir = Filename.temp_file "masc-install-sandbox-" "" in
  Sys.remove tmpdir;
  Unix.mkdir tmpdir 0o700;
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote tmpdir)))
    (fun () ->
      (* "local" is not a loadable sandbox_profile, so seeding it would break the
         keeper; the flag rejects it rather than write a keeper that fails to load. *)
      let output, status = run_install_status [ "--sandbox"; "local" ] tmpdir in
      check bool "local sandbox exits nonzero" true (status <> Unix.WEXITED 0);
      assert_contains
        "local sandbox is called out as not loadable"
        output
        "not a loadable profile")
;;

let () =
  run "install_script"
    [ ( "config_seed"
      , [ test_case "an upgrade keeps config and installs missing builtin Skills" `Quick test_config_seed_skips_each_existing_file_without_force
        ; test_case "--force refreshes same-version existing binary" `Quick test_force_refreshes_same_version_existing_binary
        ] )
    ; ( "options"
      , [ test_case "dry-run preserves and force replaces an older unrelated install" `Quick test_existing_release_upgrade_preserves_workspace
        ; test_case "downgrades and unrecognized versions need force" `Quick test_downgrade_and_unknown_version_require_force
        ; test_case "unrelated existing binary is only replaced with force" `Quick test_unrelated_existing_binary_requires_force
        ; test_case "--provider requires a value" `Quick test_missing_provider_flag_value_errors
        ; test_case "--provider connects the service whose key is here" `Quick test_provider_connects_the_service_whose_key_is_here
        ; test_case "invalid --sandbox is rejected" `Quick test_invalid_sandbox_profile_rejected
        ; test_case "--sandbox local is rejected" `Quick test_local_sandbox_profile_rejected
        ] )
    ; ( "team"
      , [ test_case "presets carry their own instructions" `Quick test_presets_carry_their_own_instructions
        ] )
    ]
;;
