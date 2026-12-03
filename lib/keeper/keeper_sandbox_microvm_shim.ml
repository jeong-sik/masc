module Backend = Keeper_microvm_backend
open Keeper_sandbox_microvm_base

(** The keeper's root on the work volume: [<work root>/<keeper>], the
    directory the shim jails every request under. *)
let keeper_work_root ~keeper_name =
  Filename.concat work_volume_guest_root (Playground_paths.sanitize_keeper_name keeper_name)
;;

(** Where the guest finds [masc-exec-shim]: the host's shim directory, mounted
    read-only. The guest root is read-only and [/etc] is the image's, so the
    config is mounted too, from a directory of its own
    ({!shim_config_guest_dir}), and the transport names it through
    [MASC_EXEC_SHIM_CONFIG]. *)
let shim_guest_dir = "/opt/masc-exec-shim"
let shim_binary_name = "masc-exec-shim"
let shim_config_name = "masc-exec-shim.conf"
let shim_sidecar_name = "masc-exec-shim.sha256"

(* The installer places the release's shim and, beside it, the
   sha256 the release's SHA256SUMS gave for that asset. The boot reads the
   pair: a binary that does not match its own sidecar is refused by name,
   because a shim the release did not ship is the 2026-09-05 outage waiting
   to recur. No sidecar means a hand-built shim; it runs, and the boot log
   says it was not verified. *)
type shim_provenance =
  | Shim_verified of { sha256 : string }
  | Shim_unverified

(* #52968, RFC host-and-shim-share-one-build-identity. The guest's agent is
   the mounted binary, not the image's, so the source every guest booted with
   it was built from is fixed by these bytes. Every shim carries its
   {!Source_identity} declaration as a literal; reading it needs no Linux to
   run the binary on. *)
type shim_inspection =
  { provenance : shim_provenance
  ; source : Source_identity.scan
  }

(* Integrity follows current bytes, not metadata that an in-place writer
   can preserve. The boot edge offloads this read and hash to its executor. *)
let read_binary path =
  match In_channel.with_open_bin path In_channel.input_all with
  | contents -> Ok contents
  | exception Sys_error detail -> Error detail
;;

let sidecar_provenance ~sidecar ~binary contents =
  if not (Sys.file_exists sidecar)
  then Ok Shim_unverified
  else
    match In_channel.with_open_bin sidecar In_channel.input_all with
    | exception Sys_error detail ->
      Error (Printf.sprintf "microvm_shim_sidecar_unreadable: %s: %s" sidecar detail)
    | content ->
      let want =
        match String.split_on_char ' ' (String.trim content) with
        | first :: _ -> String.trim first
        | [] -> ""
      in
      if not (String_util.is_lowercase_sha256_hex want)
      then
        Error
          (Printf.sprintf
             "microvm_shim_sidecar_invalid: %s does not begin with a lowercase sha256 hex digest"
             sidecar)
      else
        let got = Agent_core_sha256.(digest_string contents |> to_hex) in
        if String.equal got want
        then Ok (Shim_verified { sha256 = got })
        else
          Error
            (Printf.sprintf
               "microvm_shim_hash_mismatch: %s is %s but %s says %s; reinstall both with scripts/install.sh, or remove the sidecar to run a hand-built shim unverified"
               binary got sidecar want)
;;

let inspect_shim ~dir =
  let binary = Filename.concat dir shim_binary_name in
  let sidecar = Filename.concat dir shim_sidecar_name in
  match read_binary binary with
  | Error detail -> Error (Printf.sprintf "microvm_shim_unreadable: %s: %s" binary detail)
  | Ok contents ->
    Result.map
      (fun provenance -> { provenance; source = Source_identity.scan contents })
      (sidecar_provenance ~sidecar ~binary contents)
;;

let shim_guest_path = Filename.concat shim_guest_dir shim_binary_name

(* RFC guest-shim-config-follows-its-image D4. Every guest mounts its own
   image's config directory here, so the path is the same in every guest and
   an endpoint names it without knowing the guest's image. The shim directory
   above is mounted whole into every guest, so the configs live outside it:
   inside, a guest would see every image's. *)
let shim_config_guest_dir = "/opt/masc-exec-shim-config"
let shim_config_guest_path = Filename.concat shim_config_guest_dir shim_config_name

let shim_config_host_dir ~base_path ~image =
  Filename.concat (Config_dir_resolver.microvm_shim_config_dir ~base_path) image
;;

let shim_mount_args ~host_dir ~config_host_dir =
  [ "--volume"; host_dir ^ ":" ^ shim_guest_dir ^ ":ro"
  ; "--volume"; config_host_dir ^ ":" ^ shim_config_guest_dir ^ ":ro"
  ]
;;

(** Roots the guest's Effect box opens beside the request root (RFC
    effect-mode-stays-inside-the-keeper-root, D6). The build volume takes
    what a build writes on an Apple guest: a Keeper's [_build] is a link into
    it ([Keeper_microvm_build_plan.build_link_target], a module of this
    library that stays private), so a boxed build fails at its first write
    without the grant. The other backends mount no build volume and keep
    [_build] as a directory of the work volume; there the entry is not on the
    host, and the shim gives it no rule. The toolchain root is read and run,
    never written. Neither lies in the work volume, so neither opens another
    Keeper's root; the shim refuses a declared root that covers the jail
    root. *)
let shim_write_roots = [ Keeper_microvm_build_plan.build_volume_guest_root ]
;;

(** The config the host writes for the guest's shim: the jail root is the
    work volume, [path] and [read_roots] are the image's (its shipped catalog
    entry, {!Keeper_sandbox_image_catalog.layout}), and the env allowlist
    names the config env the endpoint injects with every request
    ({!Keeper_sandbox_runtime.config_env_names}) -- the shim drops any
    request env it was not told to accept, and the guest is given the
    config mount, so it must be told the names that point at it.
    [write_roots] is {!shim_write_roots}. The shim checks every [path] entry
    against the read and write roots and the system's read roots, so the
    toolchain [path] names has to lie in one of them. An image whose
    toolchain is all under the system roots has no read root, and then there
    is no [read_roots] line: the shim refuses an empty value, as it refuses
    every list that names nothing. No
    [scratch_root] line: the boot mounts the
    guest's in-memory filesystem at the shim's own default
    ({!Backend.scratch_guest_root} is that constant), and a shim one release
    behind refuses a key it does not know, which would fail every request on
    the guest. That holds for [read_roots] and [write_roots] too: a guest
    runs only the shim built from this server's own source
    ({!Keeper_microvm_shim_readiness.verify}), so it reads the keys this
    source reads. *)
let shim_env_allowlist =
  Keeper_sandbox_runtime.config_env_names
  @ [ Keeper_github_identity.git_config_global_env_name ]
;;

(* One line for a list that names something, none for one that names
   nothing. *)
let roots_line key roots =
  match roots with
  | [] -> []
  | _ -> [ key ^ "=" ^ String.concat ":" roots ]
;;

let shim_config_content (layout : Keeper_sandbox_image_catalog.layout) =
  String.concat "\n"
    ( [ "remote_root=" ^ work_volume_guest_root
      ; "path=" ^ String.concat ":" layout.path
      ; "env_allowlist=" ^ String.concat "," shim_env_allowlist
      ]
    @ roots_line "read_roots" layout.read_roots
    @ roots_line "write_roots" shim_write_roots
    @ [ "" ] )
;;

(** What the guest endpoint declares to the remote runner. No caller env
    crosses into a guest today (typed guest dispatch refuses env), so the
    allowlist is empty; the session ceiling mirrors the OpenSSH default, and
    the connect budget covers a [container exec] that has to wait on a
    guest still settling after boot. *)
let remote_env_allowlist : string list = []
let remote_connect_timeout_sec = 10
let remote_max_concurrent_sessions = 8
