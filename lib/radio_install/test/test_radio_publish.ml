module Publish = Radio_install.Publish

open Result.Syntax

let ( / ) = Filename.concat
let ok = function Ok value -> value | Error why -> Alcotest.fail why
let refused = function Error _ -> () | Ok _ -> Alcotest.fail "Unexpected publication or permission"
let bytes path = In_channel.with_open_bin path In_channel.input_all
let put path body =
  Out_channel.with_open_bin path (fun out -> output_string out body);
  Unix.chmod path 0o600

let exists path =
  match Unix.lstat path with
  | _ -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false

let absent path = Alcotest.(check bool) (path ^ " absent") false (exists path)
let same_file path expected = Alcotest.(check string) path expected (bytes path)
let inode path = (Unix.lstat path).st_ino

type files = {
  workspace : string;
  config : string;
  declaration : string;
  patch : string;
  releases : string;
  public : string;
}

let workspace test () =
  let workspace = Unix.realpath (Filename.temp_dir "radio-pub-" "") in
  let config = workspace / "config" and packages = workspace / "packages" in
  let files = {
    workspace; config; declaration = config / "lane-addons" / "radio.toml";
    patch = config / "patches" / "radio.toml"; releases = packages / ".radio.published";
    public = packages / "radio" } in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree workspace) (fun () -> test files)

type plan = {
  package : string;
  manifest : string;
  next_declaration : string;
  next_patch : string option;
  routes : Yojson.Safe.t;
}

let quote text = Yojson.Safe.to_string (`String text)
let plan files revision =
  let package = String.make 64 revision in
  let manifest = files.releases / package / "lane.toml" in
  let next_declaration = Printf.sprintf
    "id = \"radio\"\nrun_id = \"radio\"\noperator_authority = true\nmanifest_path = %s\n[binding]\nsources = []\n"
    (quote manifest) in
  let next_patch = Some (Printf.sprintf
    "[patch]\nname = \"방송국 %c\"\nenabled = true\noperator_authority = true\n" revision) in
  { package; manifest; next_declaration; next_patch; routes = `List [] }

let recover files ~dry_run =
  Publish.recover ~declaration:files.declaration ~patch:files.patch ~dry_run

let submit ?(dry_run = false) ?publish ?upgrade_from ?(prepare = fun () -> Ok ()) ?(retire = true)
    ?observe files next =
  let* () = recover files ~dry_run in
  let* old_declaration = Publish.installed_text files.declaration in
  let* old_patch = Publish.installed_text files.patch in
  Publish.with_publication_lock ~config_dir:files.config ~dry_run (fun () ->
    let stage () =
      let* () = Publish.stage_publication ~workspace:files.workspace ~installation:"radio"
        ~releases:files.releases ~declaration:files.declaration in
      let* _ = Publish.ensure_safe_subdir ~parent:files.releases ~name:next.package in
      if not (exists next.manifest) then put next.manifest "command = [\"station\"]\n";
      prepare () in
    let publish_pair = match observe with
      | None -> Publish.publish_pair
      | Some observe -> Publish.For_testing.publish_pair ~observe in
    let* receipt = publish_pair ~declaration:files.declaration ~patch:files.patch
      ~old_declaration ~old_patch ~next_declaration:next.next_declaration ~next_patch:next.next_patch
      ~dry_run ~publish ~upgrade_from ~review_routes:next.routes ~prepare:stage in
    let+ () = if dry_run || not retire then Ok () else Publish.retire_branch_staging ~public:files.public in
    receipt)

let preview files next = (ok (submit ~dry_run:true files next)).publish_id
let install files = ignore (ok (submit files (plan files 'a')))

let test_publish files =
  let initial = plan files 'a' in
  let id = preview files initial in
  absent files.config;
  absent files.releases;
  let first = ok (submit ~publish:id files initial) in
  Alcotest.(check bool) "first publication" true first.changed;
  Alcotest.(check (option string)) "active package" (Some initial.manifest)
    (ok (Publish.active_manifest_path files.declaration));
  List.iter (fun path ->
    Alcotest.(check int) "private file" 0o600 (Unix.lstat path).st_perm) [ files.patch; files.declaration ];
  let declaration = inode files.declaration and patch = inode files.patch in
  let same = ok (submit files initial) in
  Alcotest.(check bool) "unchanged" false same.changed;
  Alcotest.(check int) "unchanged declaration" declaration (inode files.declaration);
  Alcotest.(check int) "unchanged patch" patch (inode files.patch);
  let next = plan files 'b' in
  let reviewed = { next with routes = `List [ `Assoc [ "patch", `String "judge" ] ] } in
  let publish = preview files reviewed in
  refused (submit files reviewed);
  refused (submit ~publish files next);
  absent next.manifest;
  same_file files.declaration initial.next_declaration;
  ignore (ok (submit ~publish files reviewed));
  same_file files.declaration reviewed.next_declaration;
  Alcotest.(check (option string)) "new patch" reviewed.next_patch (ok (Publish.installed_text files.patch));
  refused (submit ~publish files reviewed);
  Alcotest.(check bool) "old package still readable" true (exists initial.manifest)

let test_stale files =
  install files;
  let old = bytes files.declaration and next = plan files 'b' in
  let stale = preview files next in
  let edited = bytes files.patch ^ "# Keep my wiring.\n" in
  put files.patch edited;
  refused (submit ~publish:stale files next);
  same_file files.patch edited;
  let winner = plan files 'c' in
  let publish = preview files next in
  ignore (ok (submit ~publish:(preview files winner) files winner));
  refused (submit ~publish files next);
  refused (submit ~upgrade_from:old ~publish:(preview files next) files next);
  same_file files.declaration winner.next_declaration;
  absent next.manifest

let test_edit_during_preparation files =
  install files;
  let original = bytes files.declaration and cables = bytes files.patch in
  let next = plan files 'b' in
  let edit path contents =
    let publish = preview files next in
    refused (submit ~publish ~prepare:(fun () -> put path contents; Ok ()) files next) in
  let wiring = cables ^ "# A reader takes this call elsewhere.\n" in
  edit files.patch wiring;
  same_file files.declaration original;
  same_file files.patch wiring;
  let disabled = "enabled = false\n" ^ original in
  edit files.declaration disabled;
  same_file files.patch wiring;
  same_file files.declaration disabled;
  refused (submit ~publish:(preview files next) files next);
  same_file files.declaration disabled;
  put files.declaration original;
  put files.patch "[patch]\nenabled = false\n";
  refused (submit ~publish:(preview files next) files next);
  same_file files.patch "[patch]\nenabled = false\n";
  same_file files.declaration original

let test_same_bytes_another_file files =
  install files;
  let prior = bytes files.patch and next = plan files 'b' in
  let replacement = files.workspace / "editor.toml" in
  put replacement prior;
  let editor = inode replacement in
  let prepare () = Unix.rename replacement files.patch; Ok () in
  refused (submit ~publish:(preview files next) ~prepare files next);
  Alcotest.(check int) "the editor owns the replacement" editor (inode files.patch);
  same_file files.declaration (plan files 'a').next_declaration

let test_operator_choices files =
  install files;
  let prior = bytes files.declaration in
  Unix.unlink files.patch;
  let next = { (plan files 'b') with next_patch = None } in
  ignore (ok (submit ~upgrade_from:prior ~publish:(preview files next) files next));
  absent files.patch;
  let edited = next.next_declaration ^ "\n[binding.private]\nkeep = true\n" in
  put files.declaration edited;
  let proposed = plan files 'c' in
  refused (submit ~publish:(preview files proposed) files proposed);
  same_file files.declaration edited;
  absent files.patch;
  absent proposed.manifest

let test_rollback files =
  (* Staging a declaration in a missing directory fails even for the owner.
     The patch directory exists, so its rename has already taken place. *)
  let declaration = files.config / "missing" / "radio.toml" in
  let store = Publish.layout ~workspace:files.workspace ~installation:"radio" ~declaration in
  let broken = { files with declaration; releases = store.releases } in
  let next = plan broken 'b' in
  refused (submit broken next);
  Alcotest.(check bool) "package prepared before first activation failed" true (exists next.manifest);
  absent broken.declaration;
  absent files.patch;
  install files;
  let next = plan broken 'c' in
  let declaration = bytes files.declaration and original = bytes files.patch in
  let old = Unix.openfile files.patch [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
  Fun.protect ~finally:(fun () -> Unix.close old) (fun () ->
    refused (submit ~publish:(preview broken next) broken next);
    Alcotest.(check bool) "replacement package prepared" true (exists next.manifest);
    (* Holding the initial file open prevents the filesystem recycling its
       inode. This proves we exercised restoration after a real rename. *)
    Alcotest.(check bool) "the former patch was replaced" true ((Unix.fstat old).st_ino <> inode files.patch);
    same_file files.patch original;
    same_file files.declaration declaration;
    absent broken.declaration)

(* Only the forked publisher holds the lock or an in-memory copy of the
   transaction. Kill it at the synced boundary, without running finalizers. *)
let interrupt files next point =
  let publish = preview files next in
  match Unix.fork () with
  | 0 ->
    let observe at = if at = point then Unix.kill (Unix.getpid ()) Sys.sigkill in
    (try
       match submit ~publish ~observe files next with
       | Ok _ -> Unix._exit 90
       | Error why -> Printf.eprintf "Publisher refused before interruption: %s\n%!" why; Unix._exit 91
     with exn -> Printf.eprintf "Publisher raised: %s\n%!" (Printexc.to_string exn); Unix._exit 92)
  | pid ->
    (match snd (Unix.waitpid [] pid) with
     | Unix.WSIGNALED signal -> Alcotest.(check int) "killed at the requested boundary" Sys.sigkill signal
     | Unix.WEXITED code -> Alcotest.failf "Publisher exited before interruption (exit %d)" code
     | Unix.WSTOPPED signal -> Alcotest.failf "Publisher stopped unexpectedly (signal %d)" signal);
    refused (Publish.require_settled ~declaration:files.declaration);
    refused (submit ~dry_run:true files next);
    refused (Publish.require_settled ~declaration:files.declaration);
    publish

let test_first_interruption files =
  let next = plan files 'a' in
  let publish = interrupt files next `Patch in
  absent files.declaration;
  same_file files.patch (Option.get next.next_patch);
  let prepare () = absent files.patch; absent files.declaration; Ok () in
  ignore (ok (submit ~prepare ~publish files next));
  same_file files.declaration next.next_declaration;
  same_file files.patch (Option.get next.next_patch);
  ok (Publish.require_settled ~declaration:files.declaration)

let test_retry files =
  install files;
  let original = bytes files.declaration and next = plan files 'b' in
  (* Quoting the original patch makes the private record larger than
     one public configuration file. Preserve the complete source text. *)
  let prior = bytes files.patch ^ "# " ^ String.make (270 * 1024) '"' ^ "\n" in
  put files.patch prior;
  let publish = interrupt files next `Patch in
  same_file files.declaration original;
  same_file files.patch (Option.get next.next_patch);
  let prepare () = same_file files.declaration original; same_file files.patch prior; Ok () in
  let receipt = ok (submit ~prepare ~publish files next) in
  Alcotest.(check string) "same approved ID" publish receipt.publish_id;
  same_file files.declaration next.next_declaration;
  same_file files.patch (Option.get next.next_patch);
  ok (Publish.require_settled ~declaration:files.declaration)

let test_edges files =
  install files;
  let next = plan files 'b' in
  let identities () = inode files.declaration, inode files.patch in
  let keep expected =
    ok (recover files ~dry_run:false);
    ok (recover files ~dry_run:false);
    ok (Publish.require_settled ~declaration:files.declaration);
    Alcotest.(check (pair int int)) "no replacement" expected (identities ()) in
  let old = identities () in
  ignore (interrupt files next `Prepared);
  keep old;
  let stale = interrupt files next `Declaration in
  same_file files.declaration next.next_declaration;
  same_file files.patch (Option.get next.next_patch);
  let current = identities () in
  keep current;
  refused (submit ~publish:stale files next);
  Alcotest.(check (pair int int)) "committed state survives" current (identities ())

let test_edit_after_interruption files =
  install files;
  let next = plan files 'b' in
  let publish = interrupt files next `Patch in
  let editor = files.workspace / "editor.toml" in
  put editor (bytes files.patch);
  let id = inode editor in
  Unix.rename editor files.patch;
  refused (submit ~publish files next);
  Alcotest.(check int) "identical editor replacement kept" id (inode files.patch);
  let edited = bytes files.patch ^ "# A new cable.\n" in
  put files.patch edited;
  refused (recover files ~dry_run:false);
  same_file files.patch edited;
  same_file files.declaration (plan files 'a').next_declaration;
  refused (Publish.require_settled ~declaration:files.declaration)

let test_changed_declaration files =
  install files;
  let next = plan files 'b' in
  let publish = interrupt files next `Patch in
  let disabled = "enabled = false\n" ^ bytes files.declaration in
  put files.declaration disabled;
  refused (submit ~publish files next);
  same_file files.patch (Option.get next.next_patch);
  same_file files.declaration disabled;
  refused (Publish.require_settled ~declaration:files.declaration)

let test_damaged_record files =
  install files;
  let next = plan files 'b' in
  let publish = interrupt files next `Patch in
  let record = match Array.to_list (Sys.readdir files.config)
      |> List.map (Filename.concat files.config)
      |> List.filter (fun p -> (Unix.lstat p).st_kind = Unix.S_REG) with
    | [path] -> path
    | _ -> Alcotest.fail "Expected one private recovery record" in
  Alcotest.(check int) "owner only" 0o600 (Unix.lstat record).st_perm;
  let saved = bytes record in
  put record "{}";
  refused (submit ~publish files next);
  same_file record "{}";
  let outside = files.workspace / "outside" in
  put outside saved;
  Unix.unlink record;
  Unix.symlink outside record;
  refused (submit ~publish files next);
  same_file outside saved;
  same_file files.patch (Option.get next.next_patch);
  same_file files.declaration (plan files 'a').next_declaration

let test_declaration_sync files =
  install files;
  let next = plan files 'b' and directory = Filename.dirname files.declaration in
  let publish = preview files next in
  (* Search and write suffice to rename the declaration. Opening its parent
     for fsync also needs read permission. A privileged runner may have it
     regardless of the mode. In either case the new pair must stay visible. *)
  let prepare () = Unix.chmod directory 0o300; Ok () in
  Fun.protect ~finally:(fun () -> Unix.chmod directory 0o700) (fun () ->
    let outcome = submit ~prepare ~publish files next in
    let can_open = match Unix.openfile directory [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
      | fd -> Unix.close fd; true
      | exception Unix.Unix_error ((Unix.EACCES | Unix.EPERM), _, _) -> false in
    Alcotest.(check bool) "report inability to sync" can_open (Result.is_ok outcome);
    same_file files.declaration next.next_declaration;
    Alcotest.(check (option string)) "kept the new patch" next.next_patch (ok (Publish.installed_text files.patch)))

let test_clock files =
  install files;
  let manifest = (plan files 'a').manifest and address = files.workspace / "air=one" in
  let separate = ["--station-socket"; address] and attached = ["--station-socket=" ^ address] in
  let command args =
    put manifest ("command = [" ^ String.concat ", " (List.map quote ("station" :: args)) ^ "]\n") in
  let keep ?station_socket ?(embedded_clock = false) () =
    Publish.keep_clock_owner ~declaration:files.declaration ~station_socket ~embedded_clock in
  let move () = keep ~station_socket:(files.workspace / "other") () in
  let station = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Fun.protect ~finally:(fun () -> Unix.close station) (fun () ->
    Unix.bind station (Unix.ADDR_UNIX address);
    Unix.listen station 4;
    List.iter (fun args ->
        command args;
        refused (keep ());
        ok (keep ~station_socket:address ());
        refused (move ())) [separate; attached]);
  Unix.unlink address;
  ok (move ());
  List.iter (fun args ->
      command args;
      refused (keep ());
      refused (keep ~station_socket:address ()))
    [separate @ attached; attached @ separate; ["--station-socket=relative"]; ["--station-socket"]];
  command ["--station-socket-backup=" ^ address];
  ok (keep ());
  Unix.unlink manifest;
  refused (keep ());
  ok (keep ~station_socket:address ());
  ok (keep ~embedded_clock:true ())

let test_lock files =
  let can_lock () =
    let fd = Unix.openfile files.config [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Fs_compat.try_lock_stage_fd_for_testing fd) in
  let prepare () =
    Alcotest.(check bool) "another open description cannot acquire the lock" false (can_lock ());
    Error "preparation failed" in
  refused (submit ~prepare files (plan files 'a'));
  Alcotest.(check bool) "released on failure" true (can_lock ());
  absent files.declaration;
  absent files.patch;
  install files;
  Alcotest.(check bool) "released on success" true (can_lock ())

let test_private_paths files =
  install files;
  let initial = bytes files.declaration and outside = files.workspace / "outside" in
  Unix.mkdir outside 0o700;
  let linked = files.workspace / "linked" in
  Unix.symlink outside linked;
  refused (Publish.ensure_safe_subdir ~parent:files.workspace ~name:"linked");
  refused (Publish.ensure_safe_subdir ~parent:linked ~name:"station");
  absent (outside / "station");
  Unix.chmod files.declaration 0o622;
  refused (Publish.active_manifest_path files.declaration);
  Unix.chmod files.declaration 0o600;
  let target = outside / "radio.toml" in
  Unix.rename files.declaration target;
  Unix.symlink target files.declaration;
  refused (Publish.installed_text files.declaration);
  refused (submit files (plan files 'b'));
  same_file target initial;
  Unix.unlink files.declaration;
  put files.declaration "manifest_path = 7\n";
  refused (Publish.active_manifest_path files.declaration);
  put files.declaration "manifest_path = \"pkg/lane.toml\"\n";
  Alcotest.(check (option string)) "relative to the declaration"
    (Some (Filename.dirname files.declaration / "pkg" / "lane.toml"))
    (ok (Publish.active_manifest_path files.declaration))

let test_adoption files =
  let packages = Filename.dirname files.public in
  Unix.mkdir packages 0o700;
  Unix.mkdir files.public 0o700;
  let prior = files.public / "lane.toml" in
  put prior "id = \"prior\"\n";
  let held = inode prior and original = Unix.realpath prior in
  let initial = plan files 'a' in
  refused (submit ~prepare:(fun () -> Error "signing key unavailable") files initial);
  Alcotest.(check string) "a failed first publication keeps the path" original (Unix.realpath prior);
  absent files.declaration;
  absent files.patch;
  let archive = packages / ".radio.previous" in
  Unix.symlink (Filename.basename archive) archive;
  refused (submit files initial);
  absent files.declaration;
  Unix.unlink archive;
  ignore (ok (submit ~retire:false files initial));
  let active = inode files.declaration in
  Unix.symlink ("./" ^ Filename.basename archive) archive;
  refused (submit files initial);
  Unix.unlink archive;
  Unix.symlink (Filename.basename archive) archive;
  ignore (ok (submit files initial));
  Alcotest.(check int) "no new activation during recovery" active (inode files.declaration);
  Alcotest.(check int) "old manifest still reachable" held (inode prior);
  Alcotest.(check int) "old directory archived" held (inode (archive / "lane.toml"));
  Alcotest.(check string) "public link" (Filename.basename archive) (Unix.readlink files.public)

let () =
  let case name test = Alcotest.test_case name `Quick (workspace test) in
  Alcotest.run "radio publication" [
    "publication", [
      case "immutable packages and route-bound previews" test_publish;
      case "another publication or patch edit wins" test_stale;
      case "edits during preparation and disabled installations" test_edit_during_preparation;
      case "identical bytes with a new owner inode" test_same_bytes_another_file;
      case "absent patch and customized binding" test_operator_choices;
      case "failed activation removes or restores only the patch just written" test_rollback;
      case "a visible declaration keeps its patch after sync trouble" test_declaration_sync ];
    "interruption", [
      case "first activation withdraws its own patch before retry" test_first_interruption;
      case "the original publication ID works after patch replacement" test_retry;
      case "stopping before and after the two renames is idempotent" test_edges;
      case "a later patch edit wins even with the same bytes" test_edit_after_interruption;
      case "a later declaration edit prevents recovery" test_changed_declaration;
      case "a damaged record or symlink blocks recovery" test_damaged_record ];
    "workspace", [
      case "separate clock ownership" test_clock;
      case "exclusive directory lock" test_lock;
      case "private files and directories" test_private_paths;
      case "first failure and interrupted directory adoption" test_adoption ] ]
