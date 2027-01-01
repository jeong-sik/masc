open Cmdliner

module Keeper_microvm_backend = Masc.Keeper_microvm_backend
module Keeper_sandbox_runtime = Masc.Keeper_sandbox_runtime
module Keeper_sandbox_image_catalog = Masc.Keeper_sandbox_image_catalog
module Keeper_sandbox_image_resolver = Masc.Keeper_sandbox_image_resolver

(* Build one sandbox recipe into one image store, under a tag that names that
   build. (#38699) The tag is never moved
   to new content, so a tag already in the store refuses the build instead of
   being rebuilt in place. *)

let sandbox_image_report_build ~cli ~tag status =
  match status with
  | Unix.WEXITED 0 ->
    Printf.printf "built %s into %s's image store\n" tag cli;
    Cmd.Exit.ok
  | Unix.WEXITED code ->
    Printf.eprintf "sandbox-image: %s build exited %d\n" cli code;
    Cmd.Exit.some_error
  | Unix.WSIGNALED n | Unix.WSTOPPED n ->
    Printf.eprintf "sandbox-image: %s build stopped by signal %d\n" cli n;
    Cmd.Exit.some_error

(* A runtime that takes a directory rather than stdin, or a recipe whose
   COPY lines need files: the recipe and its listed inputs are written to a
   directory of their own, and nothing else goes in it. *)
let sandbox_image_build_in_a_directory_exit ~command ~nameserver ~tag ~labels ~recipe =
  match command with
  | [] ->
    prerr_endline "sandbox-image: no image build command resolved";
    Cmd.Exit.some_error
  | cli :: _ ->
    match Runtime_process_folder.create ~purpose:"sandbox-image" with
    | exception Sys_error reason ->
      prerr_endline ("sandbox-image: " ^ reason);
      Cmd.Exit.some_error
    | context ->
    let cleanup () =
      try Fs_compat.remove_tree context
      with Unix.Unix_error _ | Sys_error _ -> ()
    in
    Fun.protect ~finally:cleanup (fun () ->
        match Keeper_sandbox_image_version.write_context ~dir:context recipe with
        | Error error ->
          prerr_endline
            ("sandbox-image: " ^ Keeper_sandbox_image_version.load_error_to_string error);
          Cmd.Exit.some_error
        | Ok dockerfile ->
          let argv =
            command
            @ Keeper_sandbox_image.context_directory_build_argv ~labels ~nameserver
                ~tag ~dockerfile ~context ()
          in
          let pid =
            Unix.create_process cli (Array.of_list argv) Unix.stdin Unix.stdout
              Unix.stderr
          in
          sandbox_image_report_build ~cli ~tag (Masc_cli_setup.wait_for_child pid))

(* A recipe with no inputs, to a runtime that reads the Dockerfile on stdin
   against a [-] context. *)
let sandbox_image_build_on_stdin_exit ~command ~tag ~labels ~dockerfile =
  match command with
  | [] ->
    prerr_endline "sandbox-image: no image build command resolved";
    Cmd.Exit.some_error
  | bin :: _ ->
    let argv = command @ Keeper_sandbox_image.build_argv ~labels ~tag () in
    (* The runtime exiting first would otherwise kill this process mid-write, and
       the exit status we want to report is the runtime's own. *)
    let previous_sigpipe = Sys.signal Sys.sigpipe Sys.Signal_ignore in
    Fun.protect
      ~finally:(fun () -> Sys.set_signal Sys.sigpipe previous_sigpipe)
      (fun () ->
    let read_fd, write_fd = Unix.pipe () in
    let read_open = ref true in
    let write_open = ref true in
    let close_fd_if flag fd =
      if !flag then (
        flag := false;
        try Unix.close fd with Unix.Unix_error _ -> ())
    in
    let pid =
      Fun.protect
        ~finally:(fun () -> close_fd_if read_open read_fd)
        (fun () ->
           try
             Unix.set_close_on_exec write_fd;
             Unix.create_process bin (Array.of_list argv) read_fd Unix.stdout Unix.stderr
           with exn ->
             close_fd_if write_open write_fd;
             raise exn)
    in
    let oc =
      write_open := false;
      Unix.out_channel_of_descr write_fd
    in
    (try
       output_string oc dockerfile;
       close_out oc
     with Sys_error _ ->
       (* Writing the recipe or closing the pipe failed. This command reports
          the runtime's own exit status, read below, and nothing about this
          failure. [close_out_noerr] swallows what its flush and close raise. *)
       close_out_noerr oc);
    sandbox_image_report_build ~cli:bin ~tag (Masc_cli_setup.wait_for_child pid))

type sandbox_image_presence =
  | Tag_present
  | Tag_absent
  | Store_unanswered of string

(* [<command> image inspect <tag>]: docker, nerdctl and Apple's container all
   exit 0 when the store holds the tag and 1 when it does not. Docker also
   exits 1 when its daemon is down, so a daemon that stops between this probe
   and the build is the one window this cannot close; the build then fails on
   the same dead daemon. Any other status, or a command that is not there,
   is an answer this does not read as absence. A promote asks msb the same
   way and records a tag only on exit 0, so an msb status this does not
   know refuses the promote rather than passing it. *)
let sandbox_image_tag_presence ~command ~tag =
  match command with
  | [] -> Store_unanswered "no image command resolved"
  | bin :: _ ->
    let devnull = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
    Fun.protect
      ~finally:(fun () -> Unix.close devnull)
      (fun () ->
         let argv = command @ [ "image"; "inspect"; tag ] in
         match Unix.create_process bin (Array.of_list argv) Unix.stdin devnull devnull with
         | exception Unix.Unix_error (error, _, _) ->
           Store_unanswered (Printf.sprintf "%s: %s" bin (Unix.error_message error))
         | pid ->
           (match Masc_cli_setup.wait_for_child pid with
            | Unix.WEXITED 0 -> Tag_present
            | Unix.WEXITED 1 -> Tag_absent
            | Unix.WEXITED code ->
              Store_unanswered (Printf.sprintf "%s image inspect exited %d" bin code)
            | Unix.WSIGNALED n | Unix.WSTOPPED n ->
              Store_unanswered
                (Printf.sprintf "%s image inspect stopped by signal %d" bin n)))

(* The CLI that answers for the image store --runtime names: Docker's
   configured argv when it is omitted, otherwise the microVM runtime's own.
   Each has [image inspect], msb included, so every store can be asked
   whether it holds a tag, including the one masc cannot build into. *)
let sandbox_image_store_command = function
  | None -> Keeper_sandbox_runtime.docker_command_argv ()
  | Some backend -> [ Keeper_microvm_backend.cli_name backend ]

type sandbox_image_builder =
  { build_command : string list
  ; reads_stdin : bool
  ; nameserver : unit -> (Ipaddr.t option, string) result
  }

(* Apple builds in a VM of its own. Given no nameserver, that VM asks the
   gateway of its network, which does not answer on every Mac, and the recipe
   can download nothing. It gets the one the workspace's Keepers boot with,
   which [settings] applies first. The other runtimes resolve names where their
   own builder runs. *)
let sandbox_image_build_nameserver ~settings backend () =
  match (backend : Keeper_microvm_backend.t) with
  | Nerdctl_kata | Microsandbox | Firecracker -> Ok None
  | Apple_container ->
    let open Result.Syntax in
    let* () = settings () in
    Result.map Option.some (Env_config_sandbox.Runtime.microvm_dns ())

(* Which store to build into. Docker stays the default because that is where
   [sandbox_profile = "docker"] keepers look and where this command has always
   put it. A microVM keeper looks somewhere else entirely -- each runtime
   keeps its images apart from Docker's -- so the image its gate wants can
   only be made by naming that runtime here. *)
let sandbox_image_builder ~name ~settings runtime =
  let build_command = sandbox_image_store_command runtime in
  match runtime with
  | None -> Ok { build_command; reads_stdin = true; nameserver = (fun () -> Ok None) }
  | Some backend ->
    let nameserver = sandbox_image_build_nameserver ~settings backend in
    let cli = Keeper_microvm_backend.cli_name backend in
    (match Keeper_microvm_backend.recipe_delivery backend with
     | Keeper_microvm_backend.On_stdin ->
       Ok { build_command; reads_stdin = true; nameserver }
     | Keeper_microvm_backend.In_a_context_directory ->
       Ok { build_command; reads_stdin = false; nameserver }
     | Keeper_microvm_backend.Imports_kernel_rootfs ->
       Error ("sandbox-image: " ^ Keeper_sandbox_image_resolver.firecracker_import_instructions ~name)
     | Keeper_microvm_backend.Builds_no_images ->
       Error
         (Printf.sprintf
            "sandbox-image: %s builds no images -- it has pull, load and save \
             and no build. Next: build the image elsewhere, save it as an OCI \
             archive, `%s load` it, and record its tag with `masc sandbox-image \
             promote <name> <tag> --runtime %s`."
            cli cli (Keeper_microvm_backend.to_string backend)))

(* Only [base] travels inside the binary. Every other recipe names repository
   files in its inputs, so it is read from a checkout. *)
let sandbox_image_recipe ~recipe_name ~source =
  match source with
  | Some source ->
    Result.map_error
      (fun error ->
         "sandbox-image: " ^ Keeper_sandbox_image_version.load_error_to_string error)
      (Keeper_sandbox_image_version.load ~source ~name:recipe_name)
  | None ->
    let carried = Keeper_sandbox_image_version.base_embedded in
    if String.equal recipe_name carried.Keeper_sandbox_image_version.name then Ok carried
    else
      Error
        (Printf.sprintf
           "sandbox-image: the %s recipe is read from a checkout; pass --source \
            <checkout>. This binary carries only the %s recipe."
           recipe_name carried.Keeper_sandbox_image_version.name)

let sandbox_image_build ~builder ~recipe ~tag ~labels =
  match recipe.Keeper_sandbox_image_version.inputs, builder.reads_stdin with
  | [], true ->
    sandbox_image_build_on_stdin_exit ~command:builder.build_command ~tag ~labels
      ~dockerfile:recipe.Keeper_sandbox_image_version.dockerfile
  | [], false | _ :: _, _ ->
    (match builder.nameserver () with
     | Error detail ->
       prerr_endline ("sandbox-image: " ^ detail);
       Cmd.Exit.some_error
     | Ok nameserver ->
       sandbox_image_build_in_a_directory_exit ~command:builder.build_command
         ~nameserver ~tag ~labels ~recipe)

let sandbox_image_cmd_exit print_only tag runtime recipe_name source base_path =
  let open Result.Syntax in
  let run =
    if print_only
    then (
      let* recipe = sandbox_image_recipe ~recipe_name ~source in
      print_string recipe.Keeper_sandbox_image_version.dockerfile;
      Ok Cmd.Exit.ok)
    else
      let* runtime = runtime in
      let settings () = Masc_cli_workspace.apply_settings base_path in
      let* builder = sandbox_image_builder ~name:recipe_name ~settings runtime in
      let* recipe = sandbox_image_recipe ~recipe_name ~source in
      let built_at = Unix.gettimeofday () in
      let tag =
        match tag with
        | Some tag -> tag
        | None -> Keeper_sandbox_image_version.tag ~built_at recipe
      in
      match sandbox_image_tag_presence ~command:builder.build_command ~tag with
      | Store_unanswered detail ->
        Error
          (Printf.sprintf
             "sandbox-image: could not ask the image store whether %s is there \
              (%s), so nothing was built."
             tag detail)
      | Tag_present ->
        Error
          (Printf.sprintf
             "sandbox-image: %s is already in the image store. A tag names one \
              build and is not rebuilt in place. The same recipe built in a \
              later minute gets a new tag; to replace this one, remove the \
              image first."
             tag)
      | Tag_absent ->
        let labels = Keeper_sandbox_image_version.labels ~built_at recipe in
        let code = sandbox_image_build ~builder ~recipe ~tag ~labels in
        (* A Keeper's sandbox_image is a catalog name, never a tag, so the
           next step for a build is the promote that makes it what that name
           starts from. *)
        if code = Cmd.Exit.ok
        then
          Printf.printf "Make it what %s starts from: masc sandbox-image promote %s %s%s\n"
            recipe.Keeper_sandbox_image_version.name
            recipe.Keeper_sandbox_image_version.name tag
            (match runtime with
             | None -> ""
             | Some backend -> " --runtime " ^ Keeper_microvm_backend.to_string backend);
        Ok code
  in
  match run with
  | Ok code -> code
  | Error message ->
    prerr_endline message;
    Cmd.Exit.some_error

(* Which image store --runtime names: Docker's when it is omitted, otherwise
   the named microVM runtime's own. *)
let sandbox_image_store = function
  | None -> Keeper_sandbox_image_catalog.Docker_daemon
  | Some backend -> Keeper_sandbox_image_catalog.Microvm backend

(* Load this host's catalog in [config_root] (or the shipped one it starts
   from), apply one change, and write it back. *)
let sandbox_image_change_catalog ~config_root change =
  let open Result.Syntax in
  let* shipped =
    match Embedded_config.read Keeper_sandbox_image_catalog.shipped_file_name with
    | Some shipped -> Ok shipped
    | None ->
      Error "sandbox-image: missing embedded config/sandbox-images.toml"
  in
  let* catalog, expected =
    Result.map_error
      (fun error -> "sandbox-image: " ^ Keeper_sandbox_image_catalog.load_error_to_string error)
      (Keeper_sandbox_image_catalog.load_for_change ~config_root ~shipped)
  in
  let* next = change catalog in
  Result.map_error
    (fun error -> "sandbox-image: " ^ Keeper_sandbox_image_catalog.save_error_to_string error)
    (Keeper_sandbox_image_catalog.save ~config_root ~expected next)
  |> Result.map (fun () -> Filename.concat config_root Keeper_sandbox_image_catalog.file_name)

let sandbox_image_exit_of = function
  | Ok message ->
    print_endline message;
    Cmd.Exit.ok
  | Error message ->
    prerr_endline message;
    Cmd.Exit.some_error

(* A Firecracker tag identifies a kernel and a root filesystem. Consult the
   same typed response at setup, promotion and boot. *)
let require_firecracker_image ~name ~reference =
  Masc.Keeper_sandbox_microvm.image_present_for Keeper_microvm_backend.Firecracker
    ~name:(Some name) ~image:reference
    ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())

(* The catalog records a tag and nothing read from the store, so the store is
   asked before the file is written: a tag it does not hold, or a store that
   does not answer, is refused and nothing is saved. The catalog judges the
   name and reference first, so an unknown name is reported as that.
   [command] is the store's own CLI, which msb has even though masc cannot
   build into it. The store stays free to drop the image after the answer;
   the start gate asks again before a Keeper runs. *)
let sandbox_image_promote ~config_root ~command ~store ~name ~reference =
  let open Result.Syntax in
  let store_name = Keeper_sandbox_image_catalog.store_to_string store in
  let store_holds_reference () =
    match sandbox_image_tag_presence ~command ~tag:reference with
    | Tag_present -> Ok ()
    | Tag_absent ->
      Error
        (Printf.sprintf
           "sandbox-image: the %s image store did not report %s (`image inspect` \
            exited 1, which is also how a stopped store answers), so nothing \
            was promoted. Check that the store is running and holds the tag; \
            build or load it there first."
           store_name reference)
    | Store_unanswered detail ->
      Error
        (Printf.sprintf
           "sandbox-image: could not ask the %s image store whether %s is there \
            (%s), so nothing was promoted."
           store_name reference detail)
  in
  let* path =
    sandbox_image_change_catalog ~config_root (fun catalog ->
      let* next =
        Keeper_sandbox_image_catalog.promote catalog ~name ~store ~reference
        |> Result.map_error (fun error ->
             "sandbox-image: " ^ Keeper_sandbox_image_catalog.change_error_to_string error)
      in
      let* () =
        match store with
        | Keeper_sandbox_image_catalog.Microvm Keeper_microvm_backend.Firecracker ->
          require_firecracker_image ~name ~reference
        | Keeper_sandbox_image_catalog.Docker_daemon
        | Keeper_sandbox_image_catalog.Microvm
            (Keeper_microvm_backend.Apple_container | Microsandbox | Nerdctl_kata) ->
          store_holds_reference ()
      in
      Ok next)
  in
  Ok (Printf.sprintf "%s on %s is now %s, recorded in %s." name store_name reference path)

(* [masc sandbox-image promote] writes where a server of [base_path] reads.
   Setup does not come here; it names the root it initialized
   ([sandbox_image_ensure_exit]). *)
let sandbox_image_promote_exit base_path runtime name reference =
  let open Result.Syntax in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  sandbox_image_exit_of
    (let* () =
       if Keeper_sandbox_image_catalog.is_reference reference then Ok ()
       else
         Error
           (Printf.sprintf
              "sandbox-image: %S is not repository:tag (a tag after the last ':'; \
               not a digest reference, not starting with '-')"
              reference)
     in
     let* runtime = runtime in
     sandbox_image_promote ~config_root ~command:(sandbox_image_store_command runtime)
       ~store:(sandbox_image_store runtime) ~name ~reference)

(* Setup checks the base image in the workspace it initialized. A recipe
   store may build its first one. Firecracker requires an explicit import
   and promotion. A missing promoted image is always reported. *)
let sandbox_image_ensure_exit ~config_root ~settings runtime =
  let open Result.Syntax in
  let recipe = Keeper_sandbox_image_version.base_embedded in
  let name = recipe.Keeper_sandbox_image_version.name in
  let store = sandbox_image_store runtime in
  let store_name = Keeper_sandbox_image_catalog.store_to_string store in
  let ready reference =
    Ok (Printf.sprintf "%s on %s is %s; left as it is." name store_name reference)
  in
  let prepare_recipe () =
     let* builder = sandbox_image_builder ~name ~settings runtime in
     let build_and_promote () =
       let built_at = Unix.gettimeofday () in
       let tag = Keeper_sandbox_image_version.tag ~built_at recipe in
       let* () =
         match sandbox_image_tag_presence ~command:builder.build_command ~tag with
         (* The same recipe in the same minute: an earlier setup built it and
            did not get to promote it. *)
         | Tag_present -> Ok ()
         | Tag_absent ->
           let labels = Keeper_sandbox_image_version.labels ~built_at recipe in
           if sandbox_image_build ~builder ~recipe ~tag ~labels = Cmd.Exit.ok then Ok ()
           else Error (Printf.sprintf "sandbox-image: building %s failed, so nothing was promoted." tag)
         | Store_unanswered detail ->
           Error
             (Printf.sprintf
                "sandbox-image: could not ask the image store whether %s is there (%s), \
                 so nothing was built."
                tag detail)
       in
       sandbox_image_promote ~config_root ~command:builder.build_command ~store ~name
         ~reference:tag
     in
     match Keeper_sandbox_image_resolver.resolve ~config_root ~store (Some name) with
     | Ok pinned ->
       let reference = pinned.Keeper_sandbox_image_catalog.reference in
       (match sandbox_image_tag_presence ~command:builder.build_command ~tag:reference with
        | Tag_present -> ready reference
        | Tag_absent ->
          let runtime_flag =
            match runtime with
            | None -> ""
            | Some backend -> " --runtime " ^ Keeper_microvm_backend.to_string backend
          in
          Error
            (Printf.sprintf
               "sandbox-image: the catalog names %s for %s on %s and the image store \
                does not have it. Build %s again with `masc sandbox-image%s` and \
                promote the tag it prints, or promote an earlier tag the store \
                still has: `masc sandbox-image promote %s <tag>%s`."
               reference name store_name name runtime_flag name runtime_flag)
        | Store_unanswered detail ->
          Error
            (Printf.sprintf
               "sandbox-image: could not ask the image store whether %s is there (%s)."
               reference detail))
     | Error (Keeper_sandbox_image_resolver.Unresolved
                (Keeper_sandbox_image_catalog.Not_built_on_host _)) -> build_and_promote ()
     | Error
         (( Keeper_sandbox_image_resolver.Not_declared
          | Keeper_sandbox_image_resolver.Unresolved
              (Keeper_sandbox_image_catalog.Unknown_image _)
          | Keeper_sandbox_image_resolver.No_image_store _
          | Keeper_sandbox_image_resolver.Catalog_unreadable _ )
          as error) ->
       Error ("sandbox-image: " ^ Keeper_sandbox_image_resolver.error_to_string error)
  in
  sandbox_image_exit_of
    (match runtime with
     | Some Keeper_microvm_backend.Firecracker ->
       let* pinned =
         Keeper_sandbox_image_resolver.resolve ~config_root ~store (Some name)
         |> Result.map_error Keeper_sandbox_image_resolver.error_to_string
       in
       let reference = pinned.Keeper_sandbox_image_catalog.reference in
       let* () = require_firecracker_image ~name ~reference in
       ready reference
     | None | Some (Keeper_microvm_backend.Apple_container | Microsandbox | Nerdctl_kata) ->
       prepare_recipe ())

let sandbox_image_cmd =
  (* The terms are made here, after the caller's [base_path] term exists:
     Cmdliner lists completion candidates in the order their infos were
     created, and this keeps each command's order as it was when these lived
     in the same file as [base_path]. *)
  let sandbox_image_runtime_term =
    let runtime =
      let doc =
        "microVM runtime whose image store to use (one of "
        ^ String.concat ", " Keeper_microvm_backend.valid_strings
        ^ "). Omit for Docker's store, which is where sandbox_profile = \"docker\" \
           Keepers look. Each runtime keeps its images apart from Docker's, so a \
           microVM Keeper cannot see one built without this."
      in
      Arg.(value & opt (some string) None & info [ "runtime" ] ~docv:"RUNTIME" ~doc)
    in
    Term.(
      const (fun named ->
          match named with
          | None -> Ok None
          | Some name ->
            (match Keeper_microvm_backend.of_string name with
             | Some backend -> Ok (Some backend)
             | None ->
               Error
                 (Printf.sprintf
                    "sandbox-image: --runtime %S names no microVM runtime. One \
                     of: %s."
                    name
                    (String.concat ", " Keeper_microvm_backend.valid_strings))))
      $ runtime)
  in
  let sandbox_image_name_arg =
    let doc = "Image name from the catalog (config/sandbox-images.toml), such as base or ocaml." in
    Arg.(required & pos 0 (some string) None & info [] ~docv:"NAME" ~doc)
  in
  let sandbox_image_promote_cmd =
    let doc = "Make a built image the current build of a catalog name on this host." in
    let man =
      [ `S Manpage.s_description
      ; `P
          "Asks the image store --runtime names whether it holds REFERENCE, and \
           records REFERENCE as the build NAME starts from on that store. A \
           reference the store does not hold is refused. The name has to be in \
           the catalog already."
      ; `P
          "To go back, promote an earlier tag the store still has. `masc \
           sandbox-image` refuses a tag its store already holds, so a tag it \
           built names that build until the image is removed or retagged \
           outside masc; the catalog cannot tell when that happens."
      ; `P
          "On Docker, apple_container and nerdctl_kata, `masc sandbox-image` \
           builds the tag to promote. msb has no build command: load a build \
           into its store with `msb load`, then promote that tag with --runtime \
           microsandbox."
      ; `P
          "For Firecracker, import the guest kernel and root filesystem together \
           with `masc-firecracker image import REFERENCE --kernel KERNEL --rootfs ROOTFS`. \
           Then promote REFERENCE with --runtime firecracker."
      ]
    in
    let reference =
      let doc =
        "Tag held by this store. Firecracker uses the reference given to \
         `masc-firecracker image import`, microsandbox the tag loaded with `msb load`."
      in
      Arg.(required & pos 1 (some string) None & info [] ~docv:"REFERENCE" ~doc)
    in
    Cmd.v (Cmd.info "promote" ~doc ~man)
      Term.(
        const sandbox_image_promote_exit $ Masc_cli_workspace.base_path $ sandbox_image_runtime_term
        $ sandbox_image_name_arg $ reference)
  in
  let doc = "Build a Keeper sandbox image under a tag that names that one build." in
  let man =
    [ `S Manpage.s_description
    ; `P
        "A Keeper on sandbox_profile = \"docker\" runs each turn inside an \
         image, and the image MASC develops itself in carries OCaml and this \
         project's opam dependencies -- the wrong toolchain for anything else, \
         and buildable only from a source checkout."
    ; `P
        "This builds the other one: bash, ripgrep and git on a Debian base, \
         which is what a turn needs to read, search and edit a repository. The \
         recipe is embedded in this binary and goes straight to the runtime's \
         build command, so no source checkout or prepublished MASC image is \
         needed. The initial Debian base image pull and package downloads \
         require network access."
    ; `P
        "It carries gh and python3 because MASC itself asks the guest for \
         them: it mounts a GitHub CLI config there, and its own \
         repository-checkout probe runs python3. A Keeper that has to build a \
         project needs that project's toolchain instead, named in its TOML \
         with sandbox_image; the container is read-only, so a turn cannot \
         install what is missing."
    ; `P
        "Without --tag the image is tagged \
         masc-sandbox-<recipe>:<UTC build minute>-<input hash>, where the hash \
         covers the Dockerfile and every file its inputs list. A tag already in \
         the store is refused, with or without --tag: a tag names one build \
         and is never moved to new content. Recipes other than base live under \
         sandbox-images/ in a checkout and are read with --source."
    ; `P
        "With --runtime apple_container the build runs in a VM of its own, which \
         resolves names through microvm_dns under [sandbox] in the runtime.toml \
         of the workspace --base-path leads to. Without one it uses this host's \
         first resolver. The other stores do not read the workspace."
    ]
  in
  let print_only =
    let doc = "Write the Dockerfile to stdout instead of building it." in
    Arg.(value & flag & info [ "print" ] ~doc)
  in
  let tag =
    let doc =
      "Image tag to build. The default names the build: \
       masc-sandbox-<recipe>:<UTC minute>-<input hash>."
    in
    Arg.(value & opt (some string) None & info [ "tag" ] ~docv:"TAG" ~doc)
  in
  let recipe_name =
    let doc =
      "Recipe under sandbox-images/ to build. The default, "
      ^ Keeper_sandbox_image_version.(base_embedded.name)
      ^ ", is carried in this binary; any other needs --source."
    in
    Arg.(
      value
      & opt string Keeper_sandbox_image_version.(base_embedded.name)
      & info [ "recipe" ] ~docv:"NAME" ~doc)
  in
  let source =
    let doc = "Checkout to read the recipe and its inputs from." in
    Arg.(value & opt (some dir) None & info [ "source" ] ~docv:"DIR" ~doc)
  in
  Cmd.group
    ~default:
      Term.(
        const sandbox_image_cmd_exit $ print_only $ tag $ sandbox_image_runtime_term
        $ recipe_name $ source $ Masc_cli_workspace.requested_base_path)
    (Cmd.info "sandbox-image" ~doc ~man)
    [ sandbox_image_promote_cmd ]
