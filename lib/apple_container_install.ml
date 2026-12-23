type release = {version:string; url:string; digest:string; size:int}
type verified_artifact = {release:release; path:string}
type error = Unsupported_host | Invalid_release | Download_failed | Invalid_file
  | Digest_mismatch | Signature_rejected | Publisher_mismatch | Installer_failed
type runner = string list -> (string, unit) result
type terminal_runner = string list -> (unit, unit) result
open Result.Syntax
let expected_publisher = "Developer ID Installer: Apple Inc. - Containerization (UPBK2H6LZM)"
(* Publisher identity observed from Apple's official 1.4.1 signed package:
   GitHub asset digest c0d2716afefbb194c93fae662e9cae7cc186bcbcf746816608ec673dd648a6a4,
   pkgutil validated the chain and spctl accepted its notarization (2026-09-10).
   This is an explicit trust anchor; a publisher change requires review. *)
let metadata_url = "https://api.github.com/repos/apple/container/releases/latest"
let string fields name = match List.assoc_opt name fields with Some (`String value) -> Some value | _ -> None
let valid_version value =
  match String.split_on_char '.' value with
  | [major;minor;patch] -> List.for_all (fun part -> part <> "" && String.for_all (function '0'..'9' -> true | _ -> false) part) [major;minor;patch]
  | _ -> false
let release_of_json = function
  | `Assoc fields ->
    (match string fields "tag_name", List.assoc_opt "assets" fields with
     | Some version, Some (`List assets) when valid_version version ->
       let name = "container-" ^ version ^ "-installer-signed.pkg" in
       let matching = List.filter_map (function
         | `Assoc fields when string fields "name" = Some name -> Some fields | _ -> None) assets in
       (match matching with
        | [asset] ->
          let url = "https://github.com/apple/container/releases/download/" ^ version ^ "/" ^ name in
          (match string asset "browser_download_url", string asset "digest", List.assoc_opt "size" asset with
           | Some actual_url, Some digest, Some (`Int size)
             when actual_url = url && size > 0 && String.starts_with ~prefix:"sha256:" digest ->
             let digest = String.sub digest 7 (String.length digest - 7) in
             if String.length digest = 64 && String.for_all (function '0'..'9'|'a'..'f' -> true | _ -> false) digest
             then Ok {version;url;digest;size} else Error Invalid_release
           | _ -> Error Invalid_release)
        | _ -> Error Invalid_release)
     | _ -> Error Invalid_release)
  | _ -> Error Invalid_release
let verify_digest ~path ~sha256 ~size =
  Installer_file.verify ~path ~sha256 ~size
  |> Result.map_error (function
       | Installer_file.Unreadable -> Invalid_file
       | Installer_file.Other_bytes -> Digest_mismatch)
let verify_file ~run ~sha256 ~size ~path =
  let* () = verify_digest ~path ~sha256 ~size in
  (* Absolute system tools are intentional: a PATH shim must not attest its own
     package. Locale is fixed because pkgutil exposes certificate text, not JSON. *)
  let* signature = run ["/usr/bin/env";"LC_ALL=C";"/usr/sbin/pkgutil";"--check-signature";path]
    |> Result.map_error (fun () -> Signature_rejected) in
  let leaves = String.split_on_char '\n' signature |> List.map String.trim
    |> List.filter_map (fun line -> if String.starts_with ~prefix:"1. " line
      then Some (String.sub line 3 (String.length line - 3)) else None) in
  if leaves <> [expected_publisher] then Error Publisher_mismatch else
  let* _ = run ["/usr/sbin/spctl";"--assess";"--type";"install";path]
    |> Result.map_error (fun () -> Signature_rejected) in
  Ok ()
let verify ~run ~release ~path =
  let* () = verify_file ~run ~sha256:release.digest ~size:release.size ~path in
  Ok {release;path}
let acquire ~host ~run =
  match host with
  | Sandbox_readiness.Macos {major} when major >= 26 ->
    let* metadata = run ["/usr/bin/curl";"--fail";"--silent";"--show-error";"--proto";"=https";metadata_url]
      |> Result.map_error (fun () -> Download_failed) in
    let* release = (try release_of_json (Yojson.Safe.from_string metadata)
      with Yojson.Json_error _ -> Error Invalid_release) in
    (try
      let path, channel = Filename.open_temp_file ~perms:0o600 "masc-apple-container-" ".pkg" in
      close_out channel;
      let keep = ref false in
      Fun.protect ~finally:(fun () -> if not !keep then (try Sys.remove path with Sys_error _ -> ()))
        (fun () ->
          let* _ = run ["/usr/bin/curl";"--fail";"--silent";"--show-error";
            "--location";"--proto";"=https";"--proto-redir";"=https";"--max-filesize";string_of_int release.size;"--output";path;release.url]
            |> Result.map_error (fun () -> Download_failed) in
          let* artifact = verify ~run ~release ~path in
          keep := true;
          Ok artifact)
     with Sys_error _ | Unix.Unix_error _ -> Error Invalid_file)
  | Sandbox_readiness.Unsupported | Sandbox_readiness.Linux _ | Macos _ -> Error Unsupported_host
let install ~executable_path ~run ~elevate artifact =
  let* verified = verify ~run ~release:artifact.release ~path:artifact.path in
  try
    let executable_path = Unix.realpath executable_path in
    elevate ["/usr/bin/sudo";executable_path;"sandbox-install-apple-verified";
      "--source";verified.path;"--sha256";verified.release.digest;
      "--size";string_of_int verified.release.size]
    |> Result.map_error (fun () -> Installer_failed)
  with Unix.Unix_error _ -> Error Installer_failed
let install_staged ~temp_dir ~run ~source ~sha256 ~size =
  if size <= 0 || String.length sha256 <> 64
    || not (String.for_all (function '0'..'9'|'a'..'f' -> true | _ -> false) sha256)
  then Error Invalid_release
  else try
    let path, output = Filename.open_temp_file ~temp_dir ~perms:0o600
      "masc-root-apple-container-" ".pkg" in
    Fun.protect ~finally:(fun () -> close_out_noerr output;
      try Sys.remove path with Sys_error _ -> ()) (fun () ->
      Installer_file.copy ~source output ~size;
      close_out output;
      let* () = verify_file ~run ~sha256 ~size ~path in
      run ["/usr/sbin/installer";"-pkg";path;"-target";"/"]
      |> Result.map (fun _ -> ()) |> Result.map_error (fun () -> Installer_failed))
  with Sys_error _ | Unix.Unix_error _ -> Error Invalid_file
let install_privileged ~run ~source ~sha256 ~size =
  match Installer_file.root_staging_directory () with
  | None -> Error Installer_failed
  | Some temp_dir -> install_staged ~temp_dir ~run ~source ~sha256 ~size
module For_testing = struct
  let install_staged = install_staged
end
let remove artifact = try Sys.remove artifact.path with Sys_error _ -> ()
let to_json artifact = `Assoc ["schema",`String "masc.verified_prerequisite.v1";
  "backend",`String "apple_container";"version",`String artifact.release.version;
  "source_url",`String artifact.release.url;"sha256",`String artifact.release.digest;
  "publisher",`String expected_publisher;"platform_signature",`String "accepted";
  "status",`String "verified_download";"installation",`String "not_attested";
  "sandbox_readiness",`String "not_checked"]
let error_message = function
  | Unsupported_host -> "Apple Container requires Apple Silicon and macOS 26 or newer."
  | Invalid_release -> "Apple's release metadata did not identify one signed package with an official SHA-256 digest."
  | Download_failed -> "The official package download failed. Check connectivity and retry."
  | Invalid_file -> "The private installer file could not be read safely. Download it again."
  | Digest_mismatch -> "The installer differs from its official release digest or size. It was not installed."
  | Signature_rejected -> "macOS rejected the installer's signature or notarization. It was not installed."
  | Publisher_mismatch -> "The installer is not signed by the expected Apple Container publisher. It was not installed."
  | Installer_failed -> "The system installer did not complete. Review its output, then retry or choose another sandbox."
