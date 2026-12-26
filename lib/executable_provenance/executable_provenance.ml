(* See [executable_provenance.mli]. *)

open Argument_shape

type directory =
  { path : string
  ; device : int
  ; inode : int
  }

type executable =
  { sha256 : string
  ; device : int
  ; inode : int
  }

type package_manager =
  | Pnpm
  | Corepack

let package_manager_to_string = function
  | Pnpm -> "pnpm"
  | Corepack -> "corepack"
;;

type asset =
  { relative_path : string
  ; size : int
  ; sha256 : string
  }

type dashboard_build =
  { source_commit : string
  ; head_tree : string
  ; index_tree : string
  ; input_sha256 : string
  ; input_file_count : int
  ; input_matches_head : bool
  ; lock_sha256 : string
  ; environment_profile_sha256 : string
  ; environment_path_identity_sha256 : string
  ; environment_path_executable_sha256 : string
  ; environment_path_executable_count : int
  ; node_version : string
  ; node_platform : string
  ; node_arch : string
  ; package_manager : package_manager
  ; pnpm_version : string
  ; vite_version : string
  ; installed_graph_metadata_sha256 : string
  ; installed_graph_metadata_count : int
  }

type dashboard =
  { snapshot : directory
  ; tree_sha256 : string
  ; files : asset list
  ; build : dashboard_build
  }

type t =
  { binary_commit : string
  ; build_input_fingerprint : string
  ; source_root : directory
  ; dashboard : dashboard option
  ; executable : executable
  }

let sidecar_schema = "masc.run-local-executable-identity.v2"
let dashboard_schema = "masc.run-local-dashboard-assets.v1"
let receipt_schema = "masc.run-local-dashboard-build.v1"
let dashboard_build_mode = "production"
let dashboard_build_producer =
  "scripts/build-dashboard-if-needed.sh --prepare-exact + --build-exact"
;;

(* ------------------------------------------------------------------ *)
(* Values *)

let only expected =
  checked
    (fun found ->
       if String.equal found expected then Ok () else Error ("must be " ^ expected))
    any_text
;;

(* Device and inode numbers can be larger than the whole numbers of
   JavaScript, which [Argument_shape.count] stops at. *)
let natural = whole ~least:0 ~most:max_int

let only_number expected =
  checked
    (fun found ->
       if Int.equal found expected then Ok ()
       else Error (Printf.sprintf "must be %d" expected))
    natural
;;

let that_is what holds shape =
  checked (fun found -> if holds found then Ok found else Error ("must be " ^ what)) shape
;;

let sha256 = that_is "a lowercase SHA-256" String_util.is_lowercase_sha256_hex any_text

let git_tree =
  that_is "a Git tree"
    (fun found ->
       String.length found = 40
       && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) found)
    any_text
;;

let is_absolute path = not (Filename.is_relative path)
let absolute_path = that_is "an absolute path" is_absolute text

let search_path =
  that_is "different absolute paths with a colon between them"
    (fun found ->
       let paths = String.split_on_char ':' found in
       List.for_all is_absolute paths
       && List.compare_lengths paths (List.sort_uniq String.compare paths) = 0)
    text
;;

let is_asset_path path =
  Filename.is_relative path
  && String.for_all (function '\\' | '\000' -> false | _ -> true) path
  && String.split_on_char '/' path
     |> List.for_all (function "" | "." | ".." -> false | _ -> true)
;;

(* ------------------------------------------------------------------ *)
(* Objects. A shape names each field once, and refuses any other. *)

let directory ~path ~device ~inode =
  let+ path = need path absolute_path
  and+ device = need device natural
  and+ inode = need inode natural in
  ({ path; device; inode } : directory)
;;

let source_root =
  directory ~path:"source_root" ~device:"source_root_device" ~inode:"source_root_inode"
;;

let asset =
  closed
    (let+ relative_path = need "path" (that_is "a path below the assets" is_asset_path any_text)
     and+ size = need "size" natural
     and+ sha256 = need "sha256" sha256 in
     { relative_path; size; sha256 })
;;

type receipt =
  { built_from : directory
  ; output_tree_sha256 : string
  ; output_file_count : int
  ; described : dashboard_build
  }

let receipt =
  closed
    (let+ () = need "schema" (only receipt_schema)
     and+ () = need "producer" (only dashboard_build_producer)
     and+ () = need "build_mode" (only dashboard_build_mode)
     and+ built_from = source_root
     and+ source_commit = need "source_commit" text
     and+ head_tree = need "head_tree" git_tree
     and+ index_tree = need "index_tree" git_tree
     and+ input_sha256 = need "input_sha256" sha256
     and+ input_file_count = need "input_file_count" natural
     and+ input_matches_head = need "input_matches_head" flag
     and+ lock_sha256 = need "lock_sha256" sha256
     and+ _ = need "environment_path" search_path
     and+ environment_profile_sha256 = need "environment_profile_sha256" sha256
     and+ environment_path_identity_sha256 = need "environment_path_identity_sha256" sha256
     and+ environment_path_executable_sha256 =
       need "environment_path_executable_sha256" sha256
     and+ environment_path_executable_count =
       need "environment_path_executable_count" (whole ~least:1 ~most:max_int)
     and+ _ = need "node_executable" absolute_path
     and+ _ = need "node_executable_sha256" sha256
     and+ node_version = need "node_version" text
     and+ node_platform = need "node_platform" text
     and+ node_arch = need "node_arch" text
     and+ package_manager =
       need "package_manager_kind"
         (one_of (List.map (fun kind -> package_manager_to_string kind, kind) [ Pnpm; Corepack ]))
     and+ _ = need "package_manager_executable" absolute_path
     and+ _ = need "package_manager_executable_sha256" sha256
     and+ pnpm_version = need "pnpm_version" text
     and+ vite_version = need "vite_version" text
     and+ installed_graph_metadata_sha256 = need "installed_graph_metadata_sha256" sha256
     and+ installed_graph_metadata_count = need "installed_graph_metadata_count" natural
     and+ output_tree_sha256 = need "output_tree_sha256" sha256
     and+ output_file_count = need "output_file_count" natural in
     { built_from
     ; output_tree_sha256
     ; output_file_count
     ; described =
         { source_commit
         ; head_tree
         ; index_tree
         ; input_sha256
         ; input_file_count
         ; input_matches_head
         ; lock_sha256
         ; environment_profile_sha256
         ; environment_path_identity_sha256
         ; environment_path_executable_sha256
         ; environment_path_executable_count
         ; node_version
         ; node_platform
         ; node_arch
         ; package_manager
         ; pnpm_version
         ; vite_version
         ; installed_graph_metadata_sha256
         ; installed_graph_metadata_count
         }
     })
;;

let tree_sha256_of files =
  `List
    (List.map
       (fun { relative_path; size; sha256 } ->
          `Assoc
            [ "path", `String relative_path; "sha256", `String sha256; "size", `Int size ])
       files)
  |> Yojson.Safe.to_string
  |> Agent_core_sha256.hex
;;

let rec in_order_once = function
  | first :: (second :: _ as rest) ->
    String.compare first.relative_path second.relative_path < 0 && in_order_once rest
  | [ _ ] | [] -> true
;;

(* The first rule that does not hold refuses the value. *)
let agrees rules value =
  match List.find_opt (fun (holds, _) -> not holds) rules with
  | None -> Ok value
  | Some (_, refusal) -> Error refusal
;;

(* What a dashboard says of the rest of the sidecar, which reads it. *)
type claims =
  { assets_root : string
  ; receipt_source : directory
  }

let available =
  closed
    (that
       (fun (file_count, receipt, claims, dashboard) ->
          let { tree_sha256; files; build = _; snapshot = _ } = dashboard in
          agrees
            [ in_order_once files, "files must be in the order of their paths, each path once"
            ; ( List.exists (fun file -> String.equal file.relative_path "index.html") files
              , "files must hold index.html" )
            ; Int.equal file_count (List.length files), "file_count must be the number of files"
            ; ( String.equal tree_sha256 (tree_sha256_of files)
              , "tree_sha256 must be the digest of files" )
            ; ( String.equal receipt.output_tree_sha256 tree_sha256
                && Int.equal receipt.output_file_count file_count
              , "build_receipt must name these files as its output" )
            ]
            (Some (claims, dashboard)))
       (let+ () = need "state" (only "available")
        and+ () = need "schema" (only dashboard_schema)
        and+ assets_root = need "source_root" absolute_path
        and+ snapshot =
          directory ~path:"snapshot_root" ~device:"snapshot_device" ~inode:"snapshot_inode"
        and+ tree_sha256 = need "tree_sha256" sha256
        and+ file_count = need "file_count" natural
        and+ files = need "files" (many asset)
        and+ receipt = need "build_receipt" receipt in
        ( file_count
        , receipt
        , { assets_root; receipt_source = receipt.built_from }
        , { snapshot; tree_sha256; files; build = receipt.described } )))
;;

let unavailable =
  closed
    (let+ () = need "state" (only "unavailable")
     and+ () = need "reason" (only "build_receipt_missing") in
     None)
;;

let sidecar ~binary_commit ~(executable : executable) dashboard =
  closed
    (that
       (fun (dashboard, sidecar) ->
          match dashboard with
          | None -> Ok sidecar
          | Some ({ assets_root; receipt_source }, dashboard) ->
            agrees
              [ ( String.equal assets_root
                    (Filename.concat sidecar.source_root.path "assets/dashboard")
                , "dashboard_assets must be the assets of source_root" )
              ; ( receipt_source = sidecar.source_root
                , "dashboard_assets must be built from source_root" )
              ; ( String.equal dashboard.build.source_commit binary_commit
                , "dashboard_assets must be built from binary_commit" )
              ]
              { sidecar with dashboard = Some dashboard })
       (let+ () = need "schema" (only sidecar_schema)
        and+ () = need "binary_commit" (only binary_commit)
        and+ build_input_fingerprint = need "build_input_fingerprint" sha256
        and+ source_root = source_root
        and+ dashboard = need "dashboard_assets" dashboard
        and+ () = need "executable_sha256" (only executable.sha256)
        and+ () = need "executable_device" (only_number executable.device)
        and+ () = need "executable_inode" (only_number executable.inode) in
        ( dashboard
        , { binary_commit; build_input_fingerprint; source_root; dashboard = None; executable } )))
;;

let parse ~binary_commit ~executable raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> Error ("executable provenance is not JSON: " ^ detail)
  | json ->
    let member = Json_decode_fields.member in
    let dashboard =
      match member "state" (member "dashboard_assets" json) with
      | `String "unavailable" -> unavailable
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
        available
    in
    read (sidecar ~binary_commit ~executable dashboard) "executable provenance" json
;;
