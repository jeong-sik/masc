module Fs = Fs_compat

open Result.Syntax

type file = {
  path : string;
  parent : (int * int) option;
  was : Fs.owned_regular_file_range option;
}

type pair = { declaration : file; patch : file }
type decision = Original | Restore of string option | Published

let hash bytes = Digestif.SHA256.(to_hex (digest_string bytes))
let encode = Yojson.Safe.to_string
let optional f = function None -> `Null | Some v -> f v
let string s = `String s

(* Keep private records outside the directories scanned for TOML files.
   JSON may escape each byte of a control character as six ASCII bytes.
   Only the previous patch is stored verbatim. All other fields are bounded. *)
let limit = (6 * Radio_station.Config.most_bytes) + 2048

let path ~declaration =
  let config = Filename.dirname (Filename.dirname declaration) in
  Filename.concat config (".radio-publish-" ^ hash (Filename.basename declaration) ^ ".pending")

let target file =
  `List [ `String file.path; optional (fun (dev, ino) -> `List [ `Int dev; `Int ino ]) file.parent ]

let scope pair = hash (encode (`List [ target pair.declaration; target pair.patch ]))

let identity device inode permissions modified_at contents =
  let time = Int64.to_string (Int64.bits_of_float modified_at) in
  hash (encode (`List [ `Int device; `Int inode; `Int permissions; `String time; `String (hash contents) ]))

let observed (file : Fs.owned_regular_file_range) =
  let s = file.snapshot in
  identity s.device s.inode s.permissions s.modified_at file.content

let contents (file : Fs.owned_regular_file_range) = file.content

let record ~scope ~previous_declaration ~next_declaration ~previous_patch ~next_patch =
  let payload = `Assoc [
    "scope", `String scope;
    "previous_declaration", optional string previous_declaration;
    "next_declaration", `String next_declaration;
    "previous_patch", optional string previous_patch;
    "next_patch", `String next_patch ] in
  encode (`Assoc [ "version", `Int 1; "sha256", `String (hash (encode payload)); "publication", payload ])

let prepare pair ~(staged : Unix.stats) ~next_patch ~next_declaration =
  record ~scope:(scope pair)
    ~previous_declaration:(Option.map observed pair.declaration.was)
    ~next_declaration:(hash next_declaration)
    ~previous_patch:(Option.map contents pair.patch.was)
    ~next_patch:(identity staged.st_dev staged.st_ino (staged.st_perm land 0o7777) staged.st_mtime next_patch)

let invalid = "Invalid radio publication record. Both files and the record were kept."

let option = function
  | `Null -> Ok None
  | `String text -> Ok (Some text)
  | _ -> Error invalid

let decide pair bytes =
  let* json = Addon_records.Json.of_string bytes |> Result.map_error (fun _ -> invalid) in
  match json with
  | `Assoc [ "version", `Int 1; "sha256", `String checksum; "publication",
      (`Assoc [ "scope", `String bound; "previous_declaration", before;
                "next_declaration", `String after; "previous_patch", old;
                "next_patch", `String prepared ] as payload) ]
    when String.equal (hash (encode payload)) checksum && String.equal (scope pair) bound ->
    let* prior = option before in
    let* previous = option old in
    let patch_is_ours = Option.map observed pair.patch.was = Some prepared in
    let conflict = Error "The declaration or patch changed after publication started. \
                          The edit and recovery record were kept." in
    if Option.fold ~none:false ~some:(fun s -> String.length s > Radio_station.Config.most_bytes) previous
    then Error invalid
    else if Option.map observed pair.declaration.was = prior then
      if Option.map contents pair.patch.was = previous then Ok Original
      else if patch_is_ours then Ok (Restore previous)
      else conflict
    else if Option.map (fun f -> hash (contents f)) pair.declaration.was = Some after && patch_is_ours
    then Ok Published
    else conflict
  | _ -> Error invalid
